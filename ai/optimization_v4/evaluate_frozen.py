"""Frozen V4 ten-arm reference evaluation; never trains or selects parameters.

Full performance is EVENT-REFERENCE evidence. Actual ModelSim32-column
coverage is independently compared using the identical first eight arms.
"""
from __future__ import annotations
import argparse,csv,json,os,sys,time
from pathlib import Path
import numpy as np
ROOT=Path(__file__).resolve().parent
V3=Path(os.environ.get('TRAFFIC_V3_ROOT',str(ROOT.parent/'optimization_v3')))
sys.path[:0]=[str(V3),str(V3/'mpc_experiment'),str(ROOT/'policy_research')]
import final_reference_eval as ref
import run_bounded as bounded
from model_math import sequence_predict
from forecast_api import CausalForecastPublisher,causal_simple_stream,protocol_self_check
SIDES={0:'legacy_logic',1:'v4_nn_warm8',2:'new_nn_shared128',3:'current_natural1',4:'ma8_natural8',
       5:'frozen_v3_nn_mpc128',6:'current_shared128',7:'ma8_shared128',8:'no_nn_ema_natural8',9:'frozen_v2_nn_affine8'}
TRACE=ref.TRACE_COLUMNS[:-2]+['neural_ready','forecast_source','valid_samples','green_budget','elapsed']

def initialize():
    freeze=json.loads((ROOT/'FINAL_SELECTION.json').read_text(encoding='utf-8-sig'))
    assert freeze['frozen_for_fresh_final'] and freeze['protocol_id']=='EDA_traffic_AI_V4_fresh_holdout_20261206_v1'
    control=freeze['selected_control'];assert control['mpc_horizon']==32 and control['terminal_weight']==8
    assert control['post_neural_weights_q2']==[4,0,0] and control['ma8_warmup_valid_samples']==8
    assert freeze['architecture']['inputs']==128 and freeze['architecture']['hidden']==256
    new=json.loads((ROOT/freeze['selected_model']).read_text());old=json.loads((V3/'public_training/candidates/n128_h256_mae_s101/model.json').read_text())
    v2=json.loads((V3/'model_v2.json').read_text());audit=ref.initialize_kernel()
    return freeze,new,old,v2,audit

def no_nn_forecast(flows,current,mean,ready):
    # Exact mature-feedback baseline, trained/frozen before final admission.
    # Only past current/MA8 issues are scored; no numeric NN values enter.
    n=len(flows);experts=np.stack([current.reshape(n,4,2),current.reshape(n,4,2),mean.reshape(n,4,2)],1).astype(np.uint8)
    prefix=np.vstack([np.zeros((1,2),dtype=np.int64),np.cumsum(flows,axis=0,dtype=np.int64)])
    state=np.zeros((3,4,2),dtype=np.int64);result=[];run=0
    for t in range(n):
        if not ready[t]:state[:]=0;run=0
        else:
            run+=1
            for h,H in enumerate([8,16,32,64]):
                origin=t-H
                if origin<0 or not ready[origin] or run<=H:continue
                truth=prefix[t+1]-prefix[origin+1]
                loss=np.abs(16*truth[None,:]-H*experts[origin,:,h,:].astype(np.int64))*16//H
                state[:,h,:]+=(loss-state[:,h,:])//32
        which=int(state[:,:3,:].sum((1,2)).argmin())
        result.append(experts[t,which].reshape(8))
    return np.array(result,dtype=np.int64),ready

def streams(rows,new,old,v2,arms,device):
    nq,nr=ref.gpu_sequence_predict(rows[:,:2],new,device=device)
    oq,orr=ref.gpu_sequence_predict(rows[:,:2],old,device=device)
    nq=ref.flatten_forecast(nq);oq=ref.flatten_forecast(oq)
    cur,cr=causal_simple_stream(rows[:,:2],'current');ma,mr=causal_simple_stream(rows[:,:2],'ma8')
    cur=np.array(cur,dtype=np.int64);ma=np.array(ma,dtype=np.int64);cr=np.array(cr);mr=np.array(mr)
    pub=CausalForecastPublisher();warm=[];wr=[];sources=[];counts=[]
    for i,(ew,ns) in enumerate(rows[:,:2]):
        out=pub.step(ew,ns,nq[i],bool(nr[i]));warm.append(out['forecast_q4']);wr.append(out['control_ready'])
        sources.append(3 if out['source']<0 else out['source']);counts.append(out['valid_samples'])
    zero=np.zeros((len(rows),8),dtype=np.int64);invalid=np.zeros(len(rows),dtype=np.bool_)
    all_streams=[(zero,invalid),(np.array(warm),np.array(wr)),(nq,nr),(cur,cr),(ma,mr),(oq,orr),(cur,nr),(ma,nr)]
    if arms>8:all_streams.append(no_nn_forecast(rows[:,:2],cur,ma,mr))
    if arms>9:
        vq,vr=sequence_predict(rows[:,:2],v2);all_streams.append((ref.flatten_forecast(np.repeat(vq,4,axis=2)),vr))
    return all_streams,{'new_ready':nr,'old_ready':orr,'count':counts,'source':sources}

def evaluate_case(case,rows,packets,extra,writer):
    arms=len(packets)
    controllers=[ref.FrozenController(0 if s==0 else (4 if s==9 else 1)) for s in range(arms)]
    monitors=[ref.SafetyMonitor() for _ in range(arms)]
    planners=[{'adaptive_budget':15 if 1<=s<=8 else 0,'budget_ready':0,'budget_phase':0} for s in range(arms)]
    raw_mpc=bounded.MPCPolicy(32,8)
    for i,row in enumerate(rows):
        for side,c in enumerate(controllers):
            q,ready=packets[side];state=c.step(row,q[i],bool(ready[i]),return_state=True)
            monitors[side].observe(c,state)
            if 1<=side<=8:
                planners[side]['budget_ready']=0
                if ready[i] and c.stage==ref.events.GREEN and c.phase<4 and c.level==ref.events.NORMAL:
                    ctx=ref.events.BudgetContext(c.plan,c.phase,c.saved_adapt,tuple(c.saved_queue),tuple(c.saved_flow),tuple(q[i]),True,c.elapsed,c.mode)
                    planners[side]={'adaptive_budget':int(raw_mpc(ctx)),'budget_ready':1,'budget_phase':c.phase}
            if writer is not None:
                neural=bool(extra['old_ready'][i]) if side==5 else (bool(extra['new_ready'][i]) if side in (1,2,6,7) else False)
                source=extra['source'][i] if side==1 else (3 if side==0 else (1 if side in (3,6) else (2 if side in (4,7) else 0)))
                count=0 if side==0 else extra['count'][i]
                if side==9:count=min(8,count)
                state.update(scenario=case,side=side,forecast_ew_all=ref.pack_forecast(q[i],0),forecast_ns_all=ref.pack_forecast(q[i],1),
                  own_head=-1,opponent_head=-1,neural_ready=int(neural),forecast_source=source,valid_samples=count,
                  green_budget=c.budget,elapsed=c.elapsed,**planners[side])
                writer.writerow(state)
    return [{'scenario':case,'side':s,**c.metrics(),'safety_checks':monitors[s].checks,'safety_errors':0} for s,c in enumerate(controllers)]

def dataset(input_path,manifest_path,prefix,models,arms,device,role):
    start=time.time();cases=ref.events.load_control_traces(input_path)
    manifest=json.loads(manifest_path.read_text(encoding='utf-8-sig')) if manifest_path else None
    if manifest:
        assert manifest['dataset_role'] in ('fresh_final_holdout','fresh_public_final_holdout','final_holdout','frozen_external_public_test')
        details={int(d['id']):d for d in manifest['case_details']};assert set(details)==set(cases)
        for case,rows in cases.items():
            assert len(rows)==manifest['seconds_per_case']
            assert rows[:,:2].sum(0).tolist()==[details[case]['arrivals_ew'],details[case]['arrivals_ns']]
    prefix.parent.mkdir(parents=True,exist_ok=True)
    metric=prefix.with_name(prefix.name+'_metrics.csv');trace=prefix.with_name(prefix.name+'_trace.csv')
    with metric.open('w',newline='') as mf,trace.open('w',newline='') as tf:
        mw=csv.DictWriter(mf,fieldnames=ref.METRIC_COLUMNS);mw.writeheader();tw=csv.DictWriter(tf,fieldnames=TRACE);tw.writeheader()
        for case,rows in cases.items():
            packets,extra=streams(rows,*models,arms,device);metrics=evaluate_case(case,rows,packets,extra,tw)
            mw.writerows(metrics);mf.flush();tf.flush()
            print('FROZEN_REFERENCE_CASE '+json.dumps({'dataset':prefix.name,'case':case,'areas':[m['queue_area'] for m in metrics]}),flush=True)
    result={'evidence_kind':'event_model_reference','actual_full_rtl_run':False,'role':role,'input':str(input_path),
      'manifest':str(manifest_path) if manifest_path else None,'case_count':len(cases),'logical_seconds_per_arm':sum(map(len,cases.values())),
      'arms':{k:SIDES[k] for k in range(arms)},'trace_rows':sum(map(len,cases.values()))*arms,'metric_rows':len(cases)*arms,
      'trace':str(trace),'metrics':str(metric),'seconds':time.time()-start,'model_or_control_tuned':False}
    prefix.with_name(prefix.name+'_metadata.json').write_text(json.dumps(result,indent=2)+'\n');return result

def main():
    ap=argparse.ArgumentParser();ap.add_argument('--scope',choices=['fresh','regression','precheck','all'],default='fresh')
    ap.add_argument('--input',type=Path);ap.add_argument('--output',type=Path,default=ROOT/'results/final_reference')
    ap.add_argument('--arms',type=int,choices=[8,10],default=10);ap.add_argument('--device',default='cuda');args=ap.parse_args()
    frozen,new,old,v2,kernel=initialize();arithmetic=ref.arithmetic_audit(new,args.device);protocol=protocol_self_check()
    specs=[]
    if args.scope in ('fresh','all'):
        specs += [('fresh_synthetic',ROOT/'final_inputs/fresh_synthetic.txt',ROOT/'final_inputs/fresh_synthetic_manifest.json','fresh_independent_final'),
                  ('fresh_public',ROOT/'final_inputs/fresh_public.txt',ROOT/'final_inputs/fresh_public_manifest.json','fresh_independent_final')]
    if args.scope in ('regression','all'):
        specs += [('seen_v3_synthetic',V3/'final_inputs/synthetic.txt',V3/'final_inputs/synthetic_manifest.json','seen_regression_not_independent'),
                  ('seen_v3_public',V3/'final_inputs/public.txt',V3/'final_inputs/public_manifest.json','seen_regression_not_independent')]
    if args.scope=='precheck':
        assert args.input;specs=[('precheck',args.input,None,'explicit_integration_input_not_final_performance')]
    portable={'fresh_synthetic':(ROOT/'quarantine/fresh_synthetic_data/fresh_final_traces.txt',ROOT/'quarantine/fresh_synthetic_data/fresh_final_manifest.json'),
      'fresh_public':(ROOT/'quarantine/fresh_public_data/fresh_public_traces.txt',ROOT/'quarantine/fresh_public_data/fresh_public_manifest.json'),
      'seen_v3_synthetic':(V3/'data/final_holdout_traces.txt',V3/'data/final_holdout_manifest.json'),
      'seen_v3_public':(V3/'public_data/external_test_traces.txt',V3/'public_data/external_test_manifest.json')}
    specs=[(n,i,m,r) if i.exists() else (n,*portable[n],r) for n,i,m,r in specs]
    reports=[dataset(i,m,args.output/n,(new,old,v2),args.arms,args.device,r) for n,i,m,r in specs]
    args.output.mkdir(parents=True,exist_ok=True)
    (args.output/'evaluation_run.json').write_text(json.dumps({'frozen_selection':frozen,'kernel_check':kernel,
      'neural_integer_arithmetic':arithmetic,'publisher_protocol':protocol,'datasets':reports,'new_model_training_performed':False},indent=2)+'\n')
    print('FROZEN_V4_REFERENCE_PASS '+json.dumps({'datasets':len(reports),'rows':sum(r['trace_rows'] for r in reports)}),flush=True)

if __name__=='__main__':main()
