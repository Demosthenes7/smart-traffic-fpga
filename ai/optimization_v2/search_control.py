"""Offline integer policy fitting to paired queue area, not forecast error."""
import concurrent.futures as cf, json, math, multiprocessing as mp, os, random, time
from pathlib import Path
import numpy as np
from traffic_sim import load_control_traces,predict_sequence,run_scenario
ROOT=Path(__file__).resolve().parent
CASES={};PREDS={};BASE={};FAMILY={}

class PressurePolicy:
    def __init__(self,p):self.delta,self.a,self.b,self.c,self.d=p
    def __call__(self,x):
        base=([30,20,20,15] if x.plan==0 else [20,15,20,15])[x.phase]
        term=self.a*x.own_queue-self.b*x.opponent_queue+self.c*x.own_prediction_q4-self.d*x.opponent_prediction_q4
        return base+self.delta+((term+8)>>4)

def evaluate(task):
    name,p,source=task;policy=PressurePolicy(p);areas={};directions=[0,0];departures=0
    for case,rows in CASES.items():
        m=run_scenario(rows,predictions=PREDS[name,source,case],ai_enabled=True,policy=policy)['metrics']
        areas[case]=m['queue_area'];directions[0]+=m['queue_area_ew'];directions[1]+=m['queue_area_ns'];departures+=m['departures']
    total=sum(areas.values());bt=sum(BASE.values());fr=[]
    for family in sorted(set(FAMILY.values())):
        ids=[k for k,v in FAMILY.items() if v==family];fr.append(sum(areas[k] for k in ids)/sum(BASE[k] for k in ids))
    harm=np.mean([max(areas[k]/max(BASE[k],1)-1,0) for k in areas])
    score=total/bt+.15*max(fr)+.1*harm
    return {'model':name,'parameters':list(p),'source':source,'area':total,'baseline_area':bt,'improvement_percent':100*(bt-total)/bt,'family_ratios':fr,'worst_family_ratio':max(fr),'score':float(score),'case_areas':areas,'direction_areas':directions,'departures':departures}

def prepare(split,names):
    global CASES,PREDS,BASE,FAMILY
    CASES=load_control_traces(ROOT/f'data/{split}_traces.txt');PREDS={};BASE={}
    meta=json.loads((ROOT/f'data/{split}_manifest.json').read_text())
    # Families are ordered in blocks with a fixed replica count.
    replicas=meta['replicas_per_main_family'];FAMILY={k:meta['main_families'][k//replicas] for k in CASES}
    for case,rows in CASES.items():BASE[case]=run_scenario(rows,ai_enabled=False)['metrics']['queue_area']
    for name in names:
        model=json.loads((ROOT/'candidates'/name/'model.json').read_text())
        for case,rows in CASES.items():
            q,ready=predict_sequence(rows[:,:2],model);PREDS[name,'mlp',case]=(q,ready)
            PREDS[name,'current',case]=(np.minimum(rows[:,:2]*16,255),ready)
            mean=np.zeros_like(q)
            for t in range(7,len(rows)):mean[t]=np.minimum(rows[t-7:t+1,:2].sum(0)*2,255)
            PREDS[name,'mean8',case]=(mean,ready)
    print(f'PREPARED {split}: cases={len(CASES)} pure_area={sum(BASE.values())}',flush=True)

def pool_map(tasks,workers=24):
    with cf.ProcessPoolExecutor(max_workers=workers,mp_context=mp.get_context('fork')) as pool:
        ans=[]
        for i,row in enumerate(pool.map(evaluate,tasks,chunksize=1)):
            ans.append(row)
            if (i+1)%100==0:print(f'SCORED {i+1}/{len(tasks)} best_queue_improvement={max(r["improvement_percent"] for r in ans):.3f}%',flush=True)
    return ans

def main():
    start=time.time();out=ROOT/'search_results';out.mkdir(exist_ok=True)
    names=['v1','mse_11','mse_29','mse_47','mae_11','mae_29','mae_47']
    rng=random.Random(2026120602)
    values=set()
    # Include readily interpretable queue-pressure and zero-forecast controls.
    for delta in [-8,-5,-2,0]:
        for a,b in [(0,0),(8,8),(16,16),(16,8),(8,16)]:
            for c,d in [(0,0),(4,4),(8,8),(8,4)]:values.add((delta,a,b,c,d))
    while len(values)<256:
        values.add((rng.choice([-10,-8,-6,-5,-4,-2,0,2]),rng.choice([0,4,8,12,16,24,32]),rng.choice([0,4,8,12,16,24,32]),rng.choice([0,1,2,4,6,8,12,16]),rng.choice([0,1,2,4,6,8,12,16])))
    values=sorted(values)
    prepare('train',names)
    train=pool_map([(name,p,'mlp') for name in names for p in values])
    (out/'training_search.json').write_text(json.dumps(train,indent=2))
    # Train shortlist is frozen before validation. Retain diversity per model.
    shortlisted=[]
    for name in names:
        top=sorted((r for r in train if r['model']==name),key=lambda r:r['score'])[:8]
        shortlisted.extend((name,tuple(r['parameters']),'mlp') for r in top)
    prepare('validation',names)
    tasks=[(n,p,s) for n,p,_ in shortlisted for s in ['mlp','current','mean8']]
    validation=pool_map(tasks);(out/'validation_search.json').write_text(json.dumps(validation,indent=2))
    lookup={(r['model'],tuple(r['parameters']),r['source']):r for r in validation}
    finalists=[]
    for n,p,_ in shortlisted:
        r=dict(lookup[n,p,'mlp']);current=lookup[n,p,'current'];mean=lookup[n,p,'mean8']
        r['versus_current_improvement_percent']=100*(current['area']-r['area'])/current['area']
        r['versus_mean8_improvement_percent']=100*(mean['area']-r['area'])/mean['area']
        r['forecast_ablation_wins']=r['area']<current['area'] and r['area']<mean['area']
        r['all_families_improve']=r['worst_family_ratio']<1
        finalists.append(r)
    # Prefer a demonstrable forecast contribution and no family-level regression;
    # then minimize the validation queue objective, without reading final data.
    eligible=[r for r in finalists if r['forecast_ablation_wins'] and r['all_families_improve']]
    if not eligible:eligible=[r for r in finalists if r['forecast_ablation_wins']]
    if not eligible:eligible=finalists
    chosen=min(eligible,key=lambda r:r['score'])
    result={'selected':chosen,'selection_scope':'train and validation only; final holdout never uploaded/read','candidate_count':len(train),'parameters_order':['base_delta','own_queue_q4','other_queue_q4','own_forecast','other_forecast'],'formula':'clip(base+delta+((A*own_queue-B*other_queue+C*predown_q4-D*predother_q4+8)>>4),15,45)','selection_rule':'prefer beating same-policy current and mean8 ablations, prefer every-family improvement, then minimum robust validation objective','validation_finalists':finalists,'seconds':time.time()-start,'workers':24}
    (ROOT/'selection.json').write_text(json.dumps(result,indent=2));print('CONTROL_POLICY_FROZEN '+json.dumps(chosen),flush=True)
if __name__=='__main__':main()
