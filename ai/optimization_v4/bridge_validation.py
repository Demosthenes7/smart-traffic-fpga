"""Cross-check predefined stage winners on both validation populations.

The shared public day3 is reported once in the robust ranking, never counted
as two independent datasets. All comparator controllers retain native128
qualification; N256 candidates pay their actual longer startup.
"""
import concurrent.futures as cf,json,multiprocessing as mp,os,sys,time
from pathlib import Path
import numpy as np
ROOT=Path(__file__).resolve().parent
V3=Path(os.environ.get('TRAFFIC_V3_ROOT',str(ROOT.parent/'optimization_v3')))
sys.path.insert(0,str(V3));sys.path.insert(0,str(V3/'mpc_experiment'));sys.path.insert(0,str(ROOT))
import final_reference_eval as ref
import run_bounded as bounded
import screen_queue as screen
CASES={};PREDS={};SPECS=[];SCOPES={};BASE={}

def evaluate(index):
    spec=SPECS[index];metrics={}
    for key,rows in CASES.items():
        q,r=PREDS[index,key]
        q=np.clip((q.astype(np.int64)*spec['multiplier_q2']+2)//4+spec['post_q4_bias'],0,255)
        metrics[key]=screen.run(q,r,rows)
    groups={}
    for group in ['original_synthetic','expanded_synthetic','public_day3']:
        values={k:m for k,m in metrics.items() if SCOPES[k]==group}
        area=sum(m['queue_area'] for m in values.values())
        groups[group]={'queue_area':area,'peak':max(m['maxq'] for m in values.values()),
          'departures':sum(m['departures'] for m in values.values()),
          'improvement':{name:100*(b[group]-area)/b[group] for name,b in BASE.items()},
          'ratio_to_best_simple':area/min(BASE[n][group] for n in ['current','ma8'])}
    ratios=[groups[g]['ratio_to_best_simple'] for g in groups]
    return {**spec,'groups':groups,'worst_ratio':max(ratios),
      'weighted_ratio':.25*ratios[0]+.25*ratios[1]+.5*ratios[2],'case_metrics':metrics}

def main():
    global CASES,PREDS,SPECS,SCOPES,BASE
    t=time.time();bounded.LIB=bounded.load_kernel(V3/'mpc_experiment/libmpc.so')
    first=json.loads((ROOT/'queue_screen/validation.json').read_text())
    aug=json.loads((ROOT/'queue_screen_augmented/validation.json').read_text())
    winners=[('original',first['best']),('expanded',aug['best'])]
    n256=min((c for c in aug['candidates'] if c['model'].startswith('n256_')),key=lambda c:(c['worst_group_ratio'],c['mean_group_ratio']))
    winners.append(('expanded',n256))
    for stage,c in winners:
        folder=ROOT/('training' if stage=='original' else 'augmented_training')/'candidates'/c['model']
        SPECS.append({'stage':stage,'model':c['model'],'model_path':str(folder/'model.json'),
          'multiplier_q2':c['multiplier_q2'],'post_q4_bias':c['post_q4_bias']})
    data=V3/'public_mixed'
    if not data.exists():data=V3/'public_data/mixed_v3_data'
    # Keep only original synthetic: public day3 is identical in expanded set.
    for kind,directory,report in [('original',data,first),('expanded',ROOT/'augmented_data',aug)]:
        rows=ref.events.load_control_traces(directory/'validation_traces.txt')
        manifest=json.loads((directory/'validation_manifest.json').read_text())
        pub={int(d['id']) for d in manifest['case_details'] if d['family'].startswith('public_')}
        for case,values in rows.items():
            if kind=='original' and case in pub:continue
            key=case+(1000 if kind=='expanded' else 0);CASES[key]=values
            SCOPES[key]='public_day3' if case in pub else kind+'_synthetic'
        for name in ['current','ma8','v3']:
            b=report['baseline_case_metrics'][name]
            BASE.setdefault(name,{})
            for public in ([False] if kind=='original' else [False,True]):
                group='public_day3' if public else kind+'_synthetic'
                BASE[name][group]=sum(m['queue_area'] for case,m in b.items() if (int(case) in pub)==public)
    for index,spec in enumerate(SPECS):
        model=json.loads(Path(spec['model_path']).read_text())
        for key,rows in CASES.items():
            q,r=ref.gpu_sequence_predict(rows[:,:2],model);r[:127]=False
            PREDS[index,key]=(ref.flatten_forecast(q),r)
    with cf.ProcessPoolExecutor(max_workers=3,mp_context=mp.get_context('fork')) as pool:results=list(pool.map(evaluate,range(len(SPECS))))
    results.sort(key=lambda r:(r['worst_ratio'],r['weighted_ratio']))
    out=ROOT/'bridge_validation';out.mkdir(exist_ok=True)
    report={'role':'policy_validation','new_final_read':False,'old_final_read':False,
      'selection':'stage winners plus expandedN256 winner evaluated on original36 synthetic + expanded96 synthetic + single public48',
      'public_counted_once':True,'baselines':BASE,'candidates':results,'best':{k:v for k,v in results[0].items() if k!='case_metrics'},'seconds':time.time()-t}
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    print('BRIDGE_COMPLETE '+json.dumps(report['best']),flush=True)

if __name__=='__main__':main()
