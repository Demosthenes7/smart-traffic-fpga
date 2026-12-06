"""Frozen five-arm final event-model evaluation; outputs are NOT RTL runs.

Uses the independently checked event Controller and the existing C++ MPC
kernel. Inputs are read only when explicitly invoked after final-data admission.
No policy/model candidate is selected or changed by this program.
"""
from __future__ import annotations
import argparse,csv,json,sys,time
from pathlib import Path
import numpy as np

ROOT=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT));sys.path.insert(0,str(ROOT/'mpc_experiment'))
import event_sim as events
import run_bounded as bounded
from model_math import dimensions,generic_fixed_predict,sequence_predict
from search_v3 import Policy

SIDES={0:'legacy_logic',1:'frozen_v3_mlp_mpc',2:'same_mpc_current_flow',3:'same_mpc_ma8',4:'frozen_v2_mlp_affine'}
METRIC_COLUMNS=['scenario','side','seconds','arrivals','departures','queue_area','maxq','overflow','safety_checks','safety_errors',
 'arrivals_ew','arrivals_ns','departures_ew','departures_ns','queue_area_ew','queue_area_ns','maxq_ew','maxq_ns',
 'overflow_ew','overflow_ns','final_queue_ew','final_queue_ns','ai_predictions','ai_ready_seconds','internal_queue_ew','internal_queue_ns']
TRACE_COLUMNS=['scenario','second','side','arrival_ew','arrival_ns','true_queue_ew','true_queue_ns','internal_queue_ew','internal_queue_ns',
 'stage','phase','service','countdown','green','ped_green','predicted_ew_q4','predicted_ns_q4','prediction_ready','priority_req','ped_req',
 'departures_ew','departures_ns','forecast_ew_all','forecast_ns_all','own_head','opponent_head','adaptive_budget','budget_ready','budget_phase','green_budget','elapsed']


def load_frozen(selection_path:Path=ROOT/'FINAL_SELECTION.json') -> tuple[dict,dict,dict]:
    selection=json.loads(selection_path.read_text(encoding='utf-8-sig'))
    if not selection.get('frozen_before_final_holdout'):raise ValueError('Final evaluation requires a frozen selection')
    arch=selection['architecture'];control=selection['control']
    if (arch['inputs'],arch['hidden'],arch['outputs'],arch['lanes'])!=(128,256,4,128):raise ValueError('Unexpected frozen architecture')
    if (control['horizon'],control['terminal_weight'])!=(32,8):raise ValueError('Unexpected frozen MPC configuration')
    if control['high_queue_guard']['both_directions_at_least']!=224 or control['high_queue_guard']['budget']!=45:
        raise ValueError('Unexpected high-water guard')
    model=json.loads((ROOT/selection['selected_model']).read_text(encoding='utf-8-sig'))
    old=json.loads((ROOT/'mpc_experiment/model_v2_reference.json').read_text(encoding='utf-8-sig'))
    if dimensions(model)!=(128,256,4) or dimensions(old)!=(8,16,1):raise ValueError('Frozen parameter dimensions differ')
    return selection,model,old


def initialize_kernel() -> dict:
    path=ROOT/'mpc_experiment/libmpc.so'
    if not path.exists():raise FileNotFoundError('Existing server C++ kernel required:'+str(path))
    bounded.LIB=bounded.load_kernel(path)
    check=bounded.kernel_check()
    return {'kernel':str(path),'bytes':path.stat().st_size,'python_reference_check':check,
            'configuration':{'horizon':32,'terminal_weight':8},'rebuilt_by_this_script':False}


def gpu_sequence_predict(flows:np.ndarray,p:dict,device:str='cuda',batch_size:int=2048) -> tuple[np.ndarray,np.ndarray]:
    if device=='cpu':return sequence_predict(flows,p,batch_size=batch_size)
    import torch
    from train_v3 import gpu_q8,gpu_qparams
    inputs,_,outputs=dimensions(p)
    flows=np.asarray(flows,dtype=np.int64)
    if flows.ndim!=2 or flows.shape[1]!=2 or np.any(flows<0) or np.any(flows>255):raise ValueError('Invalid complete-second flow inputs')
    result=np.zeros((len(flows),2,outputs),dtype=np.uint8);ready=np.zeros(len(flows),dtype=np.bool_)
    valid=np.all(flows<=15,axis=1)
    changes=np.diff(np.r_[False,valid,False].astype(np.int8))
    qparams=gpu_qparams(torch,p,device)
    with torch.inference_mode():
        for start,end in zip(np.flatnonzero(changes==1),np.flatnonzero(changes==-1)):
            if end-start<inputs:continue
            at=int(start)+inputs-1;ready[at:int(end)]=True
            for direction in (0,1):
                windows=np.lib.stride_tricks.sliding_window_view(flows[int(start):int(end),direction],inputs)
                for offset in range(0,len(windows),batch_size):
                    x=torch.as_tensor(np.array(windows[offset:offset+batch_size],copy=True),device=device)
                    q8=gpu_q8(torch,x,qparams)
                    q4=torch.floor((q8+2)/4).clamp(0,255).to(torch.uint8).cpu().numpy()
                    result[at+offset:at+offset+len(q4),direction]=q4
    if len(flows):
        last=np.maximum.accumulate(np.where(ready,np.arange(len(flows)),-1))
        held=np.flatnonzero(~ready&(last>=0));result[held]=result[last[held]]
    return result,ready


def arithmetic_audit(p:dict,device:str) -> dict:
    rng=np.random.default_rng(20261206113);n=dimensions(p)[0]
    x=np.vstack((np.zeros((1,n)),np.full((1,n),3),np.full((1,n),15),rng.integers(0,16,(64,n))))
    real,expected,_=generic_fixed_predict(x,p)
    if device=='cpu':
        return {'passed':True,'vectors':len(x),'mode':'NumPy int64 reference'}
    import torch
    from train_v3 import gpu_q8,gpu_qparams
    with torch.inference_mode():
        q8=gpu_q8(torch,torch.as_tensor(x,device=device),gpu_qparams(torch,p,device))
        got=torch.floor((q8+2)/4).clamp(0,255).to(torch.int64).cpu().numpy()
        raw=q8.to(torch.int64).cpu().numpy()
    if not np.array_equal(expected,got) or not np.array_equal((real*64).astype(np.int64),raw):
        raise AssertionError('GPU FP64 predictor differs from CPU integer arithmetic')
    return {'passed':True,'vectors':len(x),'q8_and_q4_values':int(got.size),'mode':'GPU FP64 versus CPU int64'}


def fake_forecasts(flows:np.ndarray) -> tuple[np.ndarray,np.ndarray]:
    """Raw TB current/MA8 values update before acceptance, including cold start."""
    flows=np.asarray(flows,dtype=np.int64);current=np.zeros((len(flows),2),dtype=np.uint8);mean=np.zeros_like(current)
    history=[];last_current=np.zeros(2,dtype=np.uint8);last_mean=np.zeros(2,dtype=np.uint8)
    for i,values in enumerate(flows):
        if np.any(values>15):
            history=[] # real TB keeps numeric values while clearing both histories
        else:
            history.append(values.copy());history=history[-8:]
            last_current=(values*16).astype(np.uint8)
            last_mean=(np.sum(history,axis=0,dtype=np.int64)*2).astype(np.uint8)
        current[i]=last_current;mean[i]=last_mean
    return np.repeat(current[:,:,None],4,axis=2),np.repeat(mean[:,:,None],4,axis=2)


class GuardedMPC:
    def __init__(self):self.kernel_policy=bounded.MPCPolicy(32,8)
    def __call__(self,context):
        if context.adaptive and context.own_queue>=224 and context.opponent_queue>=224:return 45
        return self.kernel_policy(context)


class FrozenController(events.Controller):
    def __init__(self,side:int):
        self.side=side
        super().__init__(ai_enabled=side!=0,mode=0,
            policy=GuardedMPC() if 1<=side<=3 else (Policy([-8,8,0,16,12,0,0,0]) if side==4 else None))
    def normal_budget(self,plan:int,phase:int,have_prediction:bool) -> int:
        value=super().normal_budget(plan,phase,have_prediction)
        # The RTL high-water guard applies to ordinary adaptive budgets even
        # during cold start or revoked prediction qualification.
        if 1<=self.side<=3 and self.saved_adapt and min(self.saved_queue)>=224:return 45
        return value


class SafetyMonitor:
    def __init__(self):
        self.checks=0;self.stage=events.ALL_RED;self.phase=0;self.level=events.NORMAL;self.enter=0
    def check(self,condition:bool,message:str):
        self.checks+=1
        if not condition:raise AssertionError(message)
    def observe(self,c:events.Controller,state:dict):
        self.check(state['green'].bit_count()<=1,'Conflicting vehicle greens')
        self.check(state['ped_green'].bit_count()<=1,'Conflicting pedestrian greens')
        self.check(not state['ped_green'] or state['green']==0,'Pedestrian conflicts with vehicle green')
        self.check(c.plan==1,'Final datasets require common plan1')
        for direction in (0,1):self.check(c.arrivals[direction]==c.departures[direction]+c.true_queue[direction],'Vehicle conservation')
        if (c.stage,c.phase,c.level)!=(self.stage,self.phase,self.level):
            duration=c.seconds-self.enter
            if self.stage==events.GREEN:
                if self.phase<4:
                    self.check(15<=duration<=45,'Ordinary vehicle green outside15..45')
                    self.check(c.stage==events.YELLOW,'Vehicle green skipped yellow')
                    if self.level==events.URGENT:self.check(duration==15,'Urgent duration differs')
                else:
                    self.check(duration==8,'Pedestrian duration differs');self.check(c.stage==events.ALL_RED,'Pedestrian skipped all-red')
            elif self.stage==events.YELLOW:
                self.check(duration==3,'Yellow duration differs');self.check(c.stage==events.ALL_RED,'Yellow skipped all-red')
            elif self.stage==events.ALL_RED:self.check(duration==1,'All-red duration differs')
            self.enter=c.seconds
        self.stage,self.phase,self.level=c.stage,c.phase,c.level


def flatten_forecast(q:np.ndarray) -> np.ndarray:
    return q.transpose(0,2,1).reshape(len(q),8).astype(np.int64)


def pack_forecast(q:np.ndarray,direction:int) -> int:
    return sum(int(q[2*head+direction])<<(8*head) for head in range(4))


def case_predictions(rows:np.ndarray,model:dict,old:dict,device:str) -> list[tuple[np.ndarray,np.ndarray]]:
    q,new_ready=gpu_sequence_predict(rows[:,:2],model,device=device)
    qold,old_ready=sequence_predict(rows[:,:2],old)
    current,mean=fake_forecasts(rows[:,:2])
    zero=np.zeros((len(rows),8),dtype=np.int64)
    return [(zero,np.zeros(len(rows),dtype=np.bool_)),(flatten_forecast(q),new_ready),
            (flatten_forecast(current),new_ready),(flatten_forecast(mean),new_ready),
            (flatten_forecast(np.repeat(qold,4,axis=2)),old_ready)]


def simulate_case(case:int,rows:np.ndarray,predictions:list,trace_writer=None) -> tuple[list[dict],dict]:
    controllers=[FrozenController(s) for s in range(5)];monitors=[SafetyMonitor() for _ in range(5)]
    planner=[{'adaptive_budget':15 if 1<=s<=3 else 0,'budget_ready':0,'budget_phase':0} for s in range(5)]
    guard_seconds=[0]*5
    raw_mpc=bounded.MPCPolicy(32,8)
    for i,row in enumerate(rows):
        for side,c in enumerate(controllers):
            q,ready=predictions[side]
            state=c.step(row,q[i],bool(ready[i]),return_state=True)
            monitors[side].observe(c,state)
            if 1<=side<=3:
                planner[side]['budget_ready']=0
                if ready[i] and c.stage==events.GREEN and c.phase<4 and c.level==events.NORMAL:
                    context=events.BudgetContext(c.plan,c.phase,c.saved_adapt,tuple(c.saved_queue),tuple(c.saved_flow),tuple(q[i]),True,c.elapsed,c.mode)
                    planner[side]={'adaptive_budget':int(raw_mpc(context)),'budget_ready':1,'budget_phase':c.phase}
                if c.stage==events.GREEN and c.phase<4 and c.level==events.NORMAL and min(c.saved_queue)>=224:
                    guard_seconds[side]+=1
            if trace_writer is not None:
                state.update(scenario=case,side=side,forecast_ew_all=pack_forecast(q[i],0),forecast_ns_all=pack_forecast(q[i],1),
                    own_head=0 if side==4 else -1,opponent_head=0 if side==4 else -1,
                    green_budget=c.budget,elapsed=c.elapsed,**planner[side])
                trace_writer.writerow(state)
    metrics=[]
    for side,c in enumerate(controllers):
        metrics.append({'scenario':case,'side':side,**c.metrics(),'safety_checks':monitors[side].checks,'safety_errors':0})
    return metrics,{'case':case,'high_water_guard_seconds_by_side':guard_seconds}


def evaluate_dataset(input_path:Path,output_prefix:Path,model:dict,old:dict,device:str='cuda',manifest_path:Path|None=None) -> dict:
    started=time.perf_counter();cases=events.load_control_traces(input_path)
    manifest=None
    if manifest_path is not None:
        manifest=json.loads(manifest_path.read_text(encoding='utf-8-sig'))
        if manifest['dataset_role'] not in ('final_holdout','frozen_external_public_test'):raise ValueError('Expected a frozen final role')
        detail={int(d['id']):d for d in manifest['case_details']}
        if set(cases)!=set(detail):raise ValueError('Final input case IDs differ from manifest')
        for case,rows in cases.items():
            if len(rows)!=manifest['seconds_per_case']:raise ValueError('Final case is incomplete')
            if rows[:,:2].sum(axis=0).tolist()!=[detail[case]['arrivals_ew'],detail[case]['arrivals_ns']]:raise ValueError('Final arrivals differ from manifest')
    output_prefix.parent.mkdir(parents=True,exist_ok=True)
    metrics_path=output_prefix.with_name(output_prefix.name+'_metrics.csv')
    trace_path=output_prefix.with_name(output_prefix.name+'_trace.csv')
    all_metrics=[];case_notes=[]
    with metrics_path.open('w',encoding='utf-8',newline='') as mf,trace_path.open('w',encoding='utf-8',newline='') as tf:
        mw=csv.DictWriter(mf,fieldnames=METRIC_COLUMNS);mw.writeheader()
        tw=csv.DictWriter(tf,fieldnames=TRACE_COLUMNS);tw.writeheader()
        for case,rows in cases.items():
            predictions=case_predictions(rows,model,old,device)
            metrics,notes=simulate_case(case,rows,predictions,tw)
            mw.writerows(metrics);mf.flush();tf.flush();all_metrics.extend(metrics);case_notes.append(notes)
            print('FINAL_REFERENCE_CASE '+json.dumps({'prefix':output_prefix.name,'case':case,'seconds':len(rows),'areas':[m['queue_area'] for m in metrics]}),flush=True)
    summary={'source':'independent event-equivalent reference model plus existing C++ MPC; NOT a ModelSim RTL run',
             'input':str(input_path),'manifest':str(manifest_path) if manifest_path else None,
             'role':manifest['dataset_role'] if manifest else 'explicit precheck input',
             'case_count':len(cases),'logical_seconds_per_side':sum(len(rows) for rows in cases.values()),
             'sides':SIDES,'metrics':str(metrics_path),'trace':str(trace_path),'case_notes':case_notes,
             'totals':{str(side):{key:sum(m[key] for m in all_metrics if m['side']==side)
                       for key in ('arrivals','departures','queue_area','overflow','safety_errors')}
                       for side in range(5)},
             'seconds':time.perf_counter()-started,'policy_or_model_changed':False,
             'safety_check_scope':'per-second phase/green/pedestrian state, completed transition durations and directional conservation; counts are not RTL per-clock monitor counts'}
    output_prefix.with_name(output_prefix.name+'_metadata.json').write_text(json.dumps(summary,indent=2)+'\n',encoding='utf-8')
    return summary


def main() -> None:
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--datasets',choices=['both','synthetic','public'],default='both')
    parser.add_argument('--synthetic-input',type=Path,default=ROOT/'data/final_holdout_traces.txt')
    parser.add_argument('--synthetic-manifest',type=Path,default=ROOT/'data/final_holdout_manifest.json')
    parser.add_argument('--public-input',type=Path,default=ROOT/'public_data/external_test_traces.txt')
    parser.add_argument('--public-manifest',type=Path,default=ROOT/'public_data/external_test_manifest.json')
    parser.add_argument('--output',type=Path,default=ROOT/'results/final_reference')
    parser.add_argument('--device',default='cuda')
    args=parser.parse_args();started=time.perf_counter()
    selection,model,old=load_frozen();kernel=initialize_kernel()
    audit=arithmetic_audit(model,args.device)
    if args.device!='cpu':
        import torch
        torch.set_num_threads(4)
    result={'source':'independent checked event model, not actual RTL','frozen_selection':selection,
            'kernel':kernel,'arithmetic_audit':audit,'datasets':[],'no_search_or_tuning':True}
    if args.datasets in ('both','synthetic'):
        result['datasets'].append(evaluate_dataset(args.synthetic_input,args.output/'synthetic',model,old,args.device,args.synthetic_manifest))
    if args.datasets in ('both','public'):
        result['datasets'].append(evaluate_dataset(args.public_input,args.output/'public',model,old,args.device,args.public_manifest))
    result['elapsed_seconds']=time.perf_counter()-started
    args.output.mkdir(parents=True,exist_ok=True)
    (args.output/'summary_metadata.json').write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    print('FROZEN_EVENT_REFERENCE_COMPLETE '+json.dumps({'datasets':len(result['datasets']),'seconds':result['elapsed_seconds']}),flush=True)


if __name__=='__main__':main()
