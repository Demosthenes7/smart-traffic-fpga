"""Final affine model/control selection on predeclared mixed train/validation."""
import json,random,time
from pathlib import Path
import search_v3 as engine
ROOT=Path(__file__).resolve().parent

def main():
    started=time.time();out=ROOT/'public_search_results';out.mkdir(exist_ok=True)
    assert json.loads((ROOT/'public_training/training_results.json').read_text())['complete']
    assert json.loads((ROOT/'mixed_cache/manifest.json').read_text())['complete']
    directories={}
    for prefix,base in [('public',ROOT/'public_training/candidates'),('syn',ROOT/'mixed_cache')]:
        for p in base.glob('*/model.json'):
            if (p.parent/'forecast_train.npz').exists():directories[prefix+'__'+p.parent.name]=p.parent
    names=sorted(directories)
    rng=random.Random(2026120671);parameters={(-8,8,0,16,12,0,2,0),(-8,8,0,16,12,0,0,0)}
    for delta in [-10,-8,-6,-4]:
        for own,even,odd in [(0,2,0),(0,3,1),(1,2,0),(1,3,1)]:
            for a,b,c,d in [(8,0,16,12),(8,4,12,8),(16,8,8,8),(4,8,8,12)]:parameters.add((delta,a,b,c,d,own,even,odd))
    while len(parameters)<192:
        parameters.add((rng.choice([-12,-10,-8,-6,-4,-2,0]),rng.choice([0,4,8,12,16]),rng.choice([0,4,8,12,16]),rng.choice([0,2,4,8,12,16,24]),rng.choice([0,2,4,8,12,16,24]),rng.randrange(4),rng.choice([1,2,3]),rng.choice([0,1,2])))
    engine.prepare('train',names,directories,ROOT/'public_mixed');all_ids=tuple(engine.CASES)
    # Two predeclared examples from each synthetic block and each public
    # eight-hour stratum; this screen is fitting, never held-out testing.
    screen=tuple(k for k in all_ids if k%16<2)
    first=engine.parallel([(n,p,'mlp',screen) for n in names for p in sorted(parameters)])
    (out/'screen_training.json').write_text(json.dumps(first,indent=2))
    tasks=[]
    for name in names:
        tasks.extend((name,tuple(r['parameters']),'mlp',all_ids) for r in sorted((v for v in first if v['model']==name),key=lambda v:v['score'])[:2])
    full=engine.parallel(tasks);(out/'full_training.json').write_text(json.dumps(full,indent=2))
    pairs=[(n,tuple(min((r for r in full if r['model']==n),key=lambda r:r['score'])['parameters'])) for n in names]
    engine.prepare('validation',names,directories,ROOT/'public_mixed');ids=tuple(engine.CASES)
    val=engine.parallel([(n,p,s,ids) for n,p in pairs for s in ['mlp','current','mean8']]);(out/'validation.json').write_text(json.dumps(val,indent=2))
    lookup={(v['model'],tuple(v['parameters']),v['source']):v for v in val};finalists=[]
    for n,p in pairs:
        v=dict(lookup[n,p,'mlp']);cur=lookup[n,p,'current'];avg=lookup[n,p,'mean8']
        v['vs_current_percent']=100*(cur['area']-v['area'])/cur['area'];v['vs_mean8_percent']=100*(avg['area']-v['area'])/avg['area'];v['beats_sources']=v['area']<cur['area'] and v['area']<avg['area'];finalists.append(v)
    eligible=[v for v in finalists if v['vs_v2_percent']>0 and v['beats_sources']]
    if not eligible:eligible=[v for v in finalists if v['vs_v2_percent']>0]
    if not eligible:eligible=finalists
    chosen=min(eligible,key=lambda v:v['score']);p=json.loads((directories[chosen['model']]/'model.json').read_text());n=len(p['w1'][0]);h=len(p['w1'])
    # Use the measured capacity-friendly64-lane implementation for the
    # 128x256 network; the optional128-lane profile really uses87/87 DSP.
    lanes={(16,32):16,(32,64):16,(64,128):32,(128,128):64,(64,256):64,(128,256):64}[n,h]
    cycles=2*((h//lanes)*(n+5)+(h+5))
    result={'selected':chosen,'selected_model_directory':str(directories[chosen['model']]),'architecture':{'inputs':n,'hidden':h,'outputs':4,'lanes':lanes,'horizons':[8,16,32,64],'expected_cycles':cycles,'tb_clocks_per_second':1000 if cycles<980 else 2000},'candidate_count':len(names),'screen_combinations':len(first),'validation_finalists':finalists,'scope':'mixed synthetic+public day1/2 train and day3 validation only; synthetic final/day4/Jinan/Hangzhou never read','seconds':time.time()-started,'parameter_order':['base_delta','own_queue_q4','other_queue_q4','own_forecast','other_forecast','own_head','other_even_head','other_odd_head']}
    (ROOT/'selection_public.json').write_text(json.dumps(result,indent=2));print('PUBLIC_CONTROL_FROZEN '+json.dumps({'selected':chosen,'architecture':result['architecture']}),flush=True)
if __name__=='__main__':main()
