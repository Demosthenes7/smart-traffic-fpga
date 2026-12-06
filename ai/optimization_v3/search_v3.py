"""Capacity/horizon/control search against complete paired queue trajectories."""
import concurrent.futures as cf,json,multiprocessing as mp,random,time
from pathlib import Path
import numpy as np
from event_sim import load_control_traces,run_scenario,predict_sequence
ROOT=Path(__file__).resolve().parent
CASES={};PREDS={};BASE={};V2BASE={};FAMILIES={};BASEPEAK={};DIRS={}

class Policy:
    def __init__(self,p):self.delta,self.a,self.b,self.c,self.d,self.own,self.even,self.odd=p
    def __call__(self,x):
        direction=x.direction;opposite=1-direction
        own=x.prediction_q4[2*self.own+direction]
        other=x.prediction_q4[2*(self.odd if x.phase&1 else self.even)+opposite]
        term=self.a*x.own_queue-self.b*x.opponent_queue+self.c*own-self.d*other
        base=([30,20,20,15] if x.plan==0 else [20,15,20,15])[x.phase]
        return base+self.delta+((term+8)>>4)

def evaluate(task):
    name,p,source,ids=task;policy=Policy(p);areas={};peaks={};direction_areas=[0,0];done=0
    for k in ids:
        m=run_scenario(CASES[k],predictions=PREDS[name,source,k],ai_enabled=True,policy=policy)['metrics']
        areas[k]=m['queue_area'];peaks[k]=m['maxq'];direction_areas[0]+=m['queue_area_ew'];direction_areas[1]+=m['queue_area_ns'];done+=m['departures']
    total=sum(areas.values());base=sum(BASE[k] for k in ids);old=sum(V2BASE[k] for k in ids)
    family={f:sum(areas[k] for k in ids if FAMILIES[k]==f)/sum(BASE[k] for k in ids if FAMILIES[k]==f) for f in sorted(set(FAMILIES[k] for k in ids))}
    harm=sum(max(areas[k]/max(BASE[k],1)-1,0) for k in ids)/len(ids)
    peak=max(peaks.values())/max(BASEPEAK[k] for k in ids)
    score=total/base+.25*max(family.values())+.3*harm+.08*max(peak-1,0)
    return {'model':name,'parameters':list(p),'source':source,'cases':len(ids),'area':total,'legacy_area':base,'v2_area':old,
      'vs_legacy_percent':100*(base-total)/base,'vs_v2_percent':100*(old-total)/old,'score':score,'family_ratios':family,
      'worst_family_ratio':max(family.values()),'mean_positive_case_harm':harm,'maximum_queue':max(peaks.values()),'baseline_maximum_queue':max(BASEPEAK[k] for k in ids),
      'direction_areas':direction_areas,'departures':done,'case_areas':areas,'case_peaks':peaks}

def prepare(split,names,dirs,data_root=None):
    global CASES,PREDS,BASE,V2BASE,FAMILIES,BASEPEAK
    data_root=Path(data_root) if data_root is not None else ROOT/'data'
    CASES=load_control_traces(data_root/f'{split}_traces.txt');PREDS={};BASE={};V2BASE={};BASEPEAK={}
    meta=json.loads((data_root/f'{split}_manifest.json').read_text());FAMILIES={int(d['id']):d['family'] for d in meta['case_details']}
    v2=json.loads((ROOT/'model_v2.json').read_text())
    for k,rows in CASES.items():
        m=run_scenario(rows,ai_enabled=False)['metrics'];BASE[k]=m['queue_area'];BASEPEAK[k]=m['maxq']
        q,r=predict_sequence(rows[:,:2],v2)
        q8=np.tile(q,(1,4));m=run_scenario(rows,predictions=(q8,r),policy=Policy([-8,8,0,16,12,0,0,0]))['metrics'];V2BASE[k]=m['queue_area']
    mean={};current={}
    for k,rows in CASES.items():
        current[k]=np.tile(np.minimum(rows[:,:2]*16,255),(1,4)).astype(np.uint8)
        avg=np.zeros((len(rows),2),dtype=np.uint8)
        sums=np.vstack([np.zeros((1,2),dtype=np.int64),rows[:,:2].cumsum(0)])
        avg[7:]=np.minimum((sums[8:]-sums[:-8])*2,255).astype(np.uint8)
        mean[k]=np.tile(avg,(1,4))
    for name in names:
        z=np.load(dirs[name]/f'forecast_{split}.npz')
        for k in CASES:
            q=z[f'case_{k}'].transpose(0,2,1).reshape(len(CASES[k]),8);r=z[f'ready_{k}']
            PREDS[name,'mlp',k]=(q,r);PREDS[name,'current',k]=(current[k],r);PREDS[name,'mean8',k]=(mean[k],r)
        z.close()
    print(f'PREPARED {split} cases={len(CASES)} legacy={sum(BASE.values())} v2={sum(V2BASE.values())}',flush=True)

def parallel(tasks):
    ans=[]
    with cf.ProcessPoolExecutor(max_workers=32,mp_context=mp.get_context('fork')) as pool:
        for i,r in enumerate(pool.map(evaluate,tasks,chunksize=1)):
            ans.append(r)
            if (i+1)%250==0:print(f'SCORED {i+1}/{len(tasks)} best_legacy_gain={max(v["vs_legacy_percent"] for v in ans):.3f}% best_v2_gain={max(v["vs_v2_percent"] for v in ans):.3f}%',flush=True)
    return ans

def main():
    started=time.time();out=ROOT/'search_results';out.mkdir(exist_ok=True)
    training=json.loads((ROOT/'model_training/training_results.json').read_text());assert training['complete']
    dirs={p.parent.name:p.parent for p in (ROOT/'model_training/candidates').glob('*/model.json') if (p.parent/'forecast_train.npz').exists()}
    names=sorted(dirs);assert len(names)>=48
    rng=random.Random(2026120633);params={(-8,8,0,16,12,0,0,0)}
    for own,even,odd in [(0,2,0),(0,3,1),(1,2,0),(1,3,1),(0,1,0),(2,3,1)]:
        for delta,a,b,c,d in [(-8,8,0,16,12),(-5,8,8,8,8),(-8,16,8,8,8),(-8,8,4,12,8),(-10,4,4,16,12)]:params.add((delta,a,b,c,d,own,even,odd))
    while len(params)<192:
        params.add((rng.choice([-12,-10,-8,-6,-5,-4,-2,0]),rng.choice([0,4,8,12,16,24]),rng.choice([0,4,8,12,16,24]),rng.choice([0,2,4,6,8,12,16,24]),rng.choice([0,2,4,6,8,12,16,24]),rng.randrange(4),rng.choice([1,2,3]),rng.choice([0,1,2])))
    prepare('train',names,dirs);all_ids=tuple(CASES);screen=tuple(k for k in all_ids if k%16<2)
    first=parallel([(n,p,'mlp',screen) for n in names for p in sorted(params)])
    (out/'screen_training.json').write_text(json.dumps(first,indent=2))
    shortlist=[]
    for n in names:
        shortlist.extend((n,tuple(r['parameters']),'mlp',all_ids) for r in sorted((v for v in first if v['model']==n),key=lambda v:v['score'])[:2])
    full=parallel(shortlist);(out/'full_training.json').write_text(json.dumps(full,indent=2))
    # Each model contributes its best full-training policy before validation.
    validation_pairs=[]
    for n in names:
        best=min((v for v in full if v['model']==n),key=lambda v:v['score']);validation_pairs.append((n,tuple(best['parameters'])))
    prepare('validation',names,dirs);ids=tuple(CASES)
    val=parallel([(n,p,s,ids) for n,p in validation_pairs for s in ['mlp','current','mean8']]);(out/'validation.json').write_text(json.dumps(val,indent=2))
    lookup={(v['model'],tuple(v['parameters']),v['source']):v for v in val};finalists=[]
    for n,p in validation_pairs:
        v=dict(lookup[n,p,'mlp']);cur=lookup[n,p,'current'];avg=lookup[n,p,'mean8']
        v['vs_current_percent']=100*(cur['area']-v['area'])/cur['area'];v['vs_mean8_percent']=100*(avg['area']-v['area'])/avg['area']
        v['beats_sources']=v['area']<cur['area'] and v['area']<avg['area'];finalists.append(v)
    # Queue cost, family losses, positive per-case harm and peak size all count.
    eligible=[v for v in finalists if v['vs_v2_percent']>0 and v['beats_sources']]
    if not eligible:eligible=[v for v in finalists if v['vs_v2_percent']>0]
    if not eligible:eligible=finalists
    chosen=min(eligible,key=lambda v:v['score']);model=json.loads((dirs[chosen['model']]/'model.json').read_text())
    inputs=len(model['w1'][0]);hidden=len(model['w1']);lanes={(16,32):16,(32,64):16,(64,128):32,(128,128):64,(64,256):64,(128,256):128}[inputs,hidden]
    cycles=2*((hidden//lanes)*(inputs+5)+(hidden+5))
    result={'selected':chosen,'architecture':{'inputs':inputs,'hidden':hidden,'outputs':4,'lanes':lanes,'horizons':[8,16,32,64],'expected_cycles':cycles,'tb_clocks_per_second':2000},
      'parameter_order':['base_delta','own_queue_q4','other_queue_q4','own_forecast','other_forecast','own_head','other_even_head','other_odd_head'],
      'selected_model_directory':str(dirs[chosen['model']]),'candidates':len(names),'screen_combinations':len(first),'full_training_combinations':len(full),'validation_finalists':finalists,
      'selection_scope':'only new train/validation; final holdout not uploaded or read','workers':32,'seconds':time.time()-started,'score':'area/legacy+.25*worst_family+.3*mean_positive_case_harm+.08*max(peak_ratio-1,0)'}
    (ROOT/'selection.json').write_text(json.dumps(result,indent=2));print('V3_CONTROL_FROZEN '+json.dumps({'selected':chosen,'architecture':result['architecture']}),flush=True)
if __name__=='__main__':main()
