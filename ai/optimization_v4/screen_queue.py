"""Complete validation queue rollouts for V4 candidates and fixed calibrations.

Primary comparison is against BOTH current-flow and MA8 under identical
32-second MPC, high-water guard and 128-sample qualification. No final input.
"""
from __future__ import annotations
import argparse,concurrent.futures as cf,json,multiprocessing as mp,os,sys,time
from pathlib import Path
import numpy as np
ROOT=Path(__file__).resolve().parent
V3=Path(os.environ.get('TRAFFIC_V3_ROOT',str(ROOT.parent/'optimization_v3')))
sys.path.insert(0,str(V3));sys.path.insert(0,str(V3/'mpc_experiment'))
import final_reference_eval as ref
import run_bounded as bounded
CASES={};PREDS={};GROUP={};BASE={}

def run(q,ready,rows):
    c=ref.FrozenController(1)
    for i,row in enumerate(rows):c.step(row,q[i],bool(ready[i]))
    return c.metrics()

def aggregate(metrics):
    result={group:{'queue_area':sum(m['queue_area'] for k,m in metrics.items() if GROUP[k]==group),
      'peak':max(m['maxq'] for k,m in metrics.items() if GROUP[k]==group),
      'departures':sum(m['departures'] for k,m in metrics.items() if GROUP[k]==group)} for group in ['synthetic','public']}
    result['total_area']=sum(m['queue_area'] for m in metrics.values());return result

def evaluate(task):
    name,mul,bias=task;metrics={}
    for case,rows in CASES.items():
        q,ready=PREDS[name,case]
        q=np.clip((q.astype(np.int64)*mul+2)//4+bias,0,255)
        metrics[case]=run(q,ready,rows)
    a=aggregate(metrics);result={'model':name,'multiplier_q2':mul,'post_q4_bias':bias,**a,'case_metrics':metrics}
    ratios=[]
    for group in ['synthetic','public']:
        best=min(BASE[key][group]['queue_area'] for key in ['current','ma8'])
        result[group]['ratio_to_best_simple']=a[group]['queue_area']/best
        for key in ['current','ma8','v3']:
            result[group]['improvement_vs_'+key]=100*(BASE[key][group]['queue_area']-a[group]['queue_area'])/BASE[key][group]['queue_area']
        ratios.append(a[group]['queue_area']/best)
    result['worst_group_ratio']=max(ratios);result['mean_group_ratio']=sum(ratios)/2
    return result

def main():
    global CASES,PREDS,GROUP,BASE
    ap=argparse.ArgumentParser();ap.add_argument('--data',type=Path);ap.add_argument('--training',type=Path,default=ROOT/'training')
    ap.add_argument('--output',type=Path,default=ROOT/'queue_screen');args=ap.parse_args()
    started=time.time();bounded.LIB=bounded.load_kernel(V3/'mpc_experiment/libmpc.so')
    data=V3/'public_mixed'
    if not data.exists():data=V3/'public_data/mixed_v3_data'
    if args.data is not None:data=args.data
    manifest=json.loads((data/'validation_manifest.json').read_text());assert manifest['dataset_role']=='policy_validation'
    CASES=ref.events.load_control_traces(data/'validation_traces.txt')
    GROUP={int(d['id']):'public' if d['family'].startswith('public_') else 'synthetic' for d in manifest['case_details']}
    train=json.loads((args.training/'training_results.json').read_text());assert train['complete']
    directories={c['name']:args.training/'candidates'/c['name'] for c in train['candidates']}
    directories['frozen_v3']=V3/'public_training/candidates/n128_h256_mae_s101'
    for name,directory in directories.items():
        if name=='frozen_v3' and args.data is not None:
            model=json.loads((directory/'model.json').read_text())
            for case,rows in CASES.items():
                q,ready=ref.gpu_sequence_predict(rows[:,:2],model)
                PREDS[name,case]=(ref.flatten_forecast(q),ready)
            continue
        with np.load(directory/'forecast_validation.npz') as cache:
            for case,rows in CASES.items():
                q=cache[f'case_{case}'].transpose(0,2,1).reshape(len(rows),8)
                ready=cache[f'ready_{case}'].copy();ready[:127]=False
                PREDS[name,case]=(q,ready)
    metric_sets={key:{} for key in ['current','ma8','v3']}
    for case,rows in CASES.items():
        current,mean=ref.fake_forecasts(rows[:,:2]);q,r=PREDS['frozen_v3',case]
        for key,p in [('current',ref.flatten_forecast(current)),('ma8',ref.flatten_forecast(mean)),('v3',q)]:
            metric_sets[key][case]=run(p,r,rows)
    BASE={key:aggregate(value) for key,value in metric_sets.items()}
    print('BASELINES '+json.dumps(BASE),flush=True)
    tasks=[(name,mul,bias) for name in directories for mul,bias in [(4,0),(4,1),(5,0),(5,1)]]
    results=[]
    with cf.ProcessPoolExecutor(max_workers=12,mp_context=mp.get_context('fork')) as pool:
        for result in pool.map(evaluate,tasks,chunksize=1):
            results.append(result);print('QUEUE_CANDIDATE '+json.dumps({k:result[k] for k in ['model','multiplier_q2','post_q4_bias','synthetic','public','worst_group_ratio']}),flush=True)
    results.sort(key=lambda r:(r['worst_group_ratio'],r['mean_group_ratio'],r['total_area']))
    out=args.output;out.mkdir(exist_ok=True)
    report={'role':'policy_validation','new_final_read':False,'old_final_read':False,'mpc_horizon':32,'terminal_weight':8,
      'qualification':'current/MA8/V3 operational baseline128; candidates native history with minimum128 (N256 has actual longer cold start)',
      'dataset':str(data),'baselines':BASE,'baseline_case_metrics':metric_sets,'candidate_count':len(results),
      'selection':'worst ratio across synthetic/public vs the better of same-MPC current and MA8, then mean group ratio, then total area',
      'candidates':results,'best':{k:v for k,v in results[0].items() if k!='case_metrics'},'seconds':time.time()-started}
    (out/'validation.json').write_text(json.dumps(report,indent=2)+'\n');print('V4_QUEUE_SCREEN_COMPLETE '+json.dumps(report['best']),flush=True)

if __name__=='__main__':main()
