"""Only the robust frozen-rule winner gets one predeclared MA8 startup test.

This reads original/expanded validation only. Public day3 arrays are checked
identical and counted once. No model/rule grid, training or final data access.
"""
from pathlib import Path
import concurrent.futures as cf
import json,multiprocessing as mp,os,sys,time
import numpy as np
HERE=Path(__file__).resolve().parent;V4=HERE.parent
V3=Path(os.environ.get('TRAFFIC_V3_ROOT','/root/autodl-tmp/traffic_smart_v3_capacity_20261206'))
sys.path.insert(0,str(V3));sys.path.insert(0,str(HERE))
import final_reference_eval as ref
import search_causal as research
from forecast_api import CausalForecastPublisher,causal_simple_stream,protocol_self_check

CASES={};GROUP={};STREAMS={}
ARMS=['nn_shared128','nn_warm8','current_shared128','ma8_shared128','current_natural1','ma8_natural8','no_nn_ema_natural8','no_nn_ema_shared128']

def cpu_error_reference(flows,experts,ready,shift,continuity=True):
    n=len(flows);prefix=np.vstack([np.zeros((1,2),dtype=np.int64),np.cumsum(flows,axis=0,dtype=np.int64)])
    state=np.zeros((3,4,2),dtype=np.int64);bias=np.zeros((4,2),dtype=np.int64);scores=[];biases=[];run=0
    for t in range(n):
        if not ready[t]:state[:]=0;bias[:]=0;run=0
        else:
            run+=1
            for h,H in enumerate([8,16,32,64]):
                origin=t-H
                if origin<0 or not ready[origin] or (continuity and run<=H):continue
                for d in range(2):
                    total=int(prefix[t+1,d]-prefix[origin+1,d])
                    for e in range(3):
                        residual=16*total-H*int(experts[origin,e,h,d]);loss=abs(residual)*16//H
                        state[e,h,d]+=(loss-state[e,h,d])//(1<<shift)
                        if e==0:
                            signed=(abs(residual*16)//H)*(1 if residual>=0 else -1)
                            bias[h,d]+=(signed-bias[h,d])//(1<<shift)
        scores.append(state.copy());biases.append(bias.copy())
    return np.array(scores,dtype=np.uint16),np.array(biases,dtype=np.int16)

def score_protocol_audit():
    rng=np.random.default_rng(20261206931);flows=rng.integers(0,4,(240,2),dtype=np.int32);flows[100,1]=16
    e=rng.integers(0,256,(240,3,4,2),dtype=np.uint8)
    _,ready=causal_simple_stream(flows,'ma8');ready=np.array(ready,dtype=np.uint8)
    got=research.online_arrays(flows,e,ready,5);expected=cpu_error_reference(flows,e,ready,5)
    assert all(np.array_equal(a,b) for a,b in zip(got,expected))
    altered=flows.copy();altered[171:]=rng.integers(0,16,altered[171:].shape)
    ae=e.copy();ae[171:]=rng.integers(0,256,ae[171:].shape,dtype=np.uint8)
    future=research.online_arrays(altered,ae,ready,5)
    assert all(np.array_equal(a[:171],b[:171]) for a,b in zip(got,future))
    plain=flows.copy();plain[100]=[1,1];r=np.arange(240)>=127
    old=cpu_error_reference(plain,e,r,5,continuity=False);new=research.online_arrays(plain,e,r.astype(np.uint8),5)
    assert all(np.array_equal(a,b) for a,b in zip(old,new))
    return {'passed':True,'integer_score_bias_values_compared':int(sum(a.size for a in got)),
      'natural8_ood_flush':True,'future_mutation_prefix_unchanged':True,
      'legacy_shared128_without_ood_outputs_unchanged':True,
      'reason_for_continuity_guard':'Invalidate all still-unmatured issues at reset; do not score forecasts from before an OOD interruption'}

def no_nn_stream(flows,expert,ready):
    expert=expert.copy();expert[:,0]=expert[:,1] # Remove NN values BEFORE any scores.
    score,_=research.online_arrays(flows,expert,ready.astype(np.uint8),5)
    which=score[:,:,:3,:].astype(np.int32).sum((2,3)).argmin(1)
    selected=expert[np.arange(len(expert)),which].reshape(-1,8)
    return selected,ready

def evaluate(arm):
    out={}
    for case,rows in CASES.items():
        q,r=STREAMS[arm,case];c=ref.FrozenController(1)
        for i,row in enumerate(rows):c.step(row,q[i],bool(r[i]))
        out[case]=c.metrics()
    groups={}
    for group in ['original_synthetic','expanded_synthetic','public_day3']:
        ms=[m for k,m in out.items() if GROUP[k]==group]
        groups[group]={'queue_area':sum(m['queue_area'] for m in ms),'peak':max(m['maxq'] for m in ms),
          'departures':sum(m['departures'] for m in ms),'arrivals':sum(m['arrivals'] for m in ms),
          'overflow':sum(m['overflow'] for m in ms),'final_queue':sum(m['final_queue_ew']+m['final_queue_ns'] for m in ms)}
    return {'arm':arm,'groups':groups,'case_metrics':out}

def main():
    started=time.time();research.OUT=HERE/'startup_validation';research.OUT.mkdir(exist_ok=True)
    research.LIB=research.setup_kernel();ref.bounded.LIB=research.LIB
    audit={'forecast_protocol':protocol_self_check(),'online_score_protocol':score_protocol_audit()}
    original=V3/'public_mixed';expanded=V4/'augmented_data'
    source=V4/'training/candidates/n128_h256_asym15_s619'
    cache=HERE/'cross_cache/n128_h256_asym15_s619'
    public_arrays=[]
    for kind,data,folder in [('original',original,source),('expanded',expanded,cache)]:
        cases=ref.events.load_control_traces(data/'validation_traces.txt');manifest=json.loads((data/'validation_manifest.json').read_text())
        assert manifest['dataset_role']=='policy_validation'
        pub={int(d['id']) for d in manifest['case_details'] if d['family'].startswith('public_')}
        public_arrays.append([cases[k] for k in sorted(pub)])
        with np.load(folder/'forecast_validation.npz') as neural:
            for case,rows in cases.items():
                if kind=='original' and case in pub:continue
                key=case+(1000 if kind=='expanded' else 0);CASES[key]=rows
                GROUP[key]='public_day3' if case in pub else kind+'_synthetic'
                nn=ref.flatten_forecast(neural[f'case_{case}']);nr=neural[f'ready_{case}'].copy();nr[:127]=False
                cur,cr=causal_simple_stream(rows[:,:2],'current');ma,mr=causal_simple_stream(rows[:,:2],'ma8')
                cur=np.array(cur,dtype=np.uint8);ma=np.array(ma,dtype=np.uint8);cr=np.array(cr,dtype=np.bool_);mr=np.array(mr,dtype=np.bool_)
                p=CausalForecastPublisher();warm=[];wr=[]
                for i,flow in enumerate(rows[:,:2]):
                    value=p.step(*flow,nn[i],bool(nr[i]));warm.append(value['forecast_q4']);wr.append(value['control_ready'])
                streams={'nn_shared128':(nn,nr),'nn_warm8':(np.array(warm,dtype=np.uint8),np.array(wr,dtype=np.bool_)),
                  'current_shared128':(cur,nr),'ma8_shared128':(ma,nr),'current_natural1':(cur,cr),'ma8_natural8':(ma,mr)}
                experts=np.stack([nn.reshape(-1,4,2),cur.reshape(-1,4,2),ma.reshape(-1,4,2)],axis=1)
                streams['no_nn_ema_natural8']=no_nn_stream(rows[:,:2],experts,mr)
                streams['no_nn_ema_shared128']=no_nn_stream(rows[:,:2],experts,nr)
                for arm,value in streams.items():STREAMS[arm,key]=value
    assert len(public_arrays[0])==len(public_arrays[1])==48 and all(np.array_equal(a,b) for a,b in zip(*public_arrays))
    with cf.ProcessPoolExecutor(max_workers=8,mp_context=mp.get_context('fork')) as pool:results=list(pool.map(evaluate,ARMS))
    mapping={r['arm']:r for r in results}
    for row in results:
        for group,m in row['groups'].items():
            m['improvement_percent']={name:100*(mapping[name]['groups'][group]['queue_area']-m['queue_area'])/mapping[name]['groups'][group]['queue_area'] for name in ARMS}
    report={'role':'policy_validation','new_final_read':False,'old_final_read':False,'rules_retrained':False,
      'neural_model':'training/candidates/n128_h256_asym15_s619/model.json','robust_frozen_rule_winner':{'kind':'fixed','weights':[4,0,0],'id':14},
      'warmup_candidate_only_added_after_frozen_rule_winner':True,'mpc':[32,8],'public_arrays_identical':True,'public_counted_once':True,
      'case_groups':{'original_synthetic':36,'expanded_synthetic':96,'public_day3':48},'audits':audit,'results':results,'seconds':time.time()-started}
    (research.OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    print('STARTUP_VALIDATION_COMPLETE '+json.dumps({r['arm']:r['groups'] for r in results}),flush=True)

if __name__=='__main__':main()
