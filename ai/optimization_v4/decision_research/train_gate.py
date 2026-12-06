"""Cost-sensitive shallow gates: train rollout labels, grouped queue validation.

This isolated prototype never opens final data. The imported event simulator
retains the existing safety FSM. Teacher branches commit ONLY the next second's
hold/end action; every subsequent second replans under the same MA8 MPC.
"""
from __future__ import annotations
import argparse
import concurrent.futures as cf
import ctypes
import json
import math
import multiprocessing as mp
import os
from pathlib import Path
import sys
import time
import numpy as np

HERE=Path(__file__).resolve().parent
V4=Path(os.environ.get('TRAFFIC_V4_ROOT',str(HERE.parent)))
V3=Path(os.environ.get('TRAFFIC_V3_ROOT',str(HERE.parent.parent/'optimization_v3')))
sys.path.insert(0,str(V3));sys.path.insert(0,str(V3/'mpc_experiment'))
import final_reference_eval as ref  # Definitions only; its final-data main is not invoked.
import run_bounded as bounded

NAMES=['current','ma8','nn']
PREFERENCE=[1,0,2]  # Equal leaf cost: MA8, current, NN; all minimizers are retained.
COMMON=['phase','phase_odd','elapsed','own_queue','other_queue','queue_difference','queue_total',
        'current_own_q4','current_other_q4','ma8_own_q4','ma8_other_q4',
        'ma16_own_q4','ma16_other_q4','ma32_own_q4','ma32_other_q4',
        'ma64_own_q4','ma64_other_q4','ma128_own_q4','ma128_other_q4',
        'current_minus_ma8_own','current_minus_ma8_other','ma8_minus_ma32_own','ma8_minus_ma32_other',
        'ma32_minus_ma128_own','ma32_minus_ma128_other']
NEURAL=[f'nn{h}_{d}_q4' for h in (8,16,32,64) for d in ('own','other')]+[
        'nn8_minus_ma8_own','nn8_minus_ma8_other','nn32_minus_ma32_own','nn32_minus_ma32_other']
FEATURES=COMMON+NEURAL
CASES={};PACKETS={};READY={};FAMILIES={};MODEL='';TREES={};BASE={}
FOLLOW=1
HORIZON=64


def write_json(path,value):
    path.parent.mkdir(parents=True,exist_ok=True)
    path.write_text(json.dumps(value,indent=2)+'\n',encoding='utf-8')


def make_packets(rows,nn):
    """Current/MA8/NN flat forecasts followed by causal MA16/32/64/128."""
    flows=rows[:,:2].astype(np.int64)
    current,mean=ref.fake_forecasts(flows)
    extra=np.zeros((len(flows),8),dtype=np.int64)
    ready128=np.zeros(len(flows),dtype=bool);ready8=np.zeros_like(ready128);ready1=np.zeros_like(ready128)
    history=[]
    for i,values in enumerate(flows):
        if np.any(values>15):history=[];continue
        history.append(values.copy());history=history[-128:]
        ready1[i]=True;ready8[i]=len(history)>=8;ready128[i]=len(history)>=128
        for j,width in enumerate((16,32,64,128)):
            v=np.asarray(history[-width:],dtype=np.int64)
            extra[i,2*j:2*j+2]=(v.sum(0)*16+len(v)//2)//len(v)
    packed=np.column_stack((ref.flatten_forecast(current),ref.flatten_forecast(mean),ref.flatten_forecast(nn),extra))
    return packed,{'common':ready128,'native_current':ready1,'native_ma8':ready8}


def features(x):
    p=x.prediction_q4;d=int(x.phase>=2);o=1-d
    cur=[int(p[d]),int(p[o])];ma8=[int(p[8+d]),int(p[8+o])]
    av=[[int(p[24+2*j+d]),int(p[24+2*j+o])] for j in range(4)]
    nn=[[int(p[16+2*h+d]),int(p[16+2*h+o])] for h in range(4)]
    own,other=int(x.queue[d]),int(x.queue[o])
    return [int(x.phase),int(x.phase&1),int(x.elapsed),own,other,own-other,own+other]+cur+ma8+sum(av,[])+[
        cur[0]-ma8[0],cur[1]-ma8[1],ma8[0]-av[1][0],ma8[1]-av[1][1],av[1][0]-av[3][0],av[1][1]-av[3][1]
    ]+sum(nn,[])+[nn[0][0]-ma8[0],nn[0][1]-ma8[1],nn[2][0]-av[1][0],nn[2][1]-av[1][1]]


def choose_tree(tree,values):
    node=tree
    while 'feature' in node:
        node=node['left'] if values[node['feature']]<=node['threshold'] else node['right']
    return int(node['expert'])


def mpc(x,expert):
    p=x.prediction_q4[8*expert:8*(expert+1)]
    buf=(ctypes.c_int*8)(*p)
    return int(bounded.LIB.mpc_choose(x.phase,x.elapsed,*x.queue,buf,32,8,None))


class GatePolicy:
    def __init__(self,expert=None,tree=None):self.expert=expert;self.tree=tree
    def __call__(self,x):
        if x.adaptive and min(x.queue)>=224:return 45
        which=int(self.expert) if self.tree is None else choose_tree(self.tree,features(x))
        return mpc(x,which)


class GateController(ref.FrozenController):
    def __init__(self,expert=None,tree=None):
        super().__init__(1)
        self.policy=GatePolicy(expert,tree)


def context(c):
    return ref.events.BudgetContext(c.plan,c.phase,c.saved_adapt,tuple(c.saved_queue),tuple(c.saved_flow),
                                   tuple(c.prediction),True,c.elapsed,c.mode)


def clone(c):
    # Event-controller state is scalar or a list. Policies are immutable.
    n=GateController.__new__(GateController)
    n.__dict__={k:v.copy() if isinstance(v,list) else v for k,v in c.__dict__.items()}
    return n


def eligible(c):
    return (c.stage==ref.events.GREEN and c.phase<4 and c.level==ref.events.NORMAL and c.saved_adapt
            and c.prediction_available and c.prediction_seen and c.prediction_age==0
            and 14<=c.elapsed<44 and min(c.saved_queue)<224
            and not c.pending_priority and not (c.pending_ped and not c.ped_block))


def label_state(case,index,state):
    x=context(state);budgets=[mpc(x,e) for e in range(3)]
    actions=[int(b<=state.elapsed+1) for b in budgets]  # 0 hold; 1 end.
    costs={};actual_actions={}
    # Equal next-step actions share EXACTLY one rollout, regardless of L.
    for action in sorted(set(actions)):
        branch=clone(state);branch.policy=GatePolicy(FOLLOW)
        branch.budget=15 if action else 45
        initial_area=sum(branch.queue_area)
        for j in range(index+1,index+1+HORIZON):
            branch.step(CASES[case][j],PACKETS[case][j],bool(READY[case]['common'][j]),return_state=False)
            if j==index+1:
                actual_actions[action]=int(branch.stage!=ref.events.GREEN)
                # Future arriving hard requests may force hold into end; never the reverse.
                if action and branch.stage!=ref.events.YELLOW:raise AssertionError('End action failed to reach yellow')
        costs[action]=sum(branch.queue_area)-initial_area
    return features(x),[costs[a] for a in actions],budgets,actions,actual_actions,len(costs)


def collect_case(task):
    case,quota=task;rows=CASES[case];rng=np.random.default_rng(6174000+case)
    pool=[];counts=[]
    # Equal trajectory sources; reservoir sampling uses no costs or future scores.
    for actor in range(3):
        c=GateController(actor);reservoir=[];seen=0;cap=quota
        for i,row in enumerate(rows):
            c.step(row,PACKETS[case][i],bool(READY[case]['common'][i]),return_state=False)
            if i+HORIZON>=len(rows) or not eligible(c):continue
            seen+=1
            at=len(reservoir) if len(reservoir)<cap else int(rng.integers(seen))
            if at<cap:
                entry=(i,actor,clone(c))
                if at==len(reservoir):reservoir.append(entry)
                else:reservoir[at]=entry
        pool.extend(reservoir);counts.append(seen)
    # Remove exact duplicate observed states reached by multiple actors.
    unique={}
    for index,actor,c in pool:
        key=(index,c.phase,c.elapsed,*c.saved_queue,*c.true_queue,c.pending_priority,c.pending_ped,c.ped_block)
        unique.setdefault(key,(index,actor,c))
    pool=list(unique.values());take=rng.choice(len(pool),size=min(quota,len(pool)),replace=False) if pool else []
    output=[];rollouts=0;all_same=0;overridden=0
    for at in take:
        index,actor,c=pool[int(at)]
        x,costs,budgets,actions,actual,n=label_state(case,index,c)
        output.append((x,costs,[case,index,actor,c.phase,c.elapsed,*c.saved_queue,*c.true_queue],budgets,actions))
        rollouts+=n;all_same+=n==1;overridden+=any(a!=b for a,b in actual.items())
    return {'case':case,'samples':output,'seen_by_actor':counts,'unique_pool':len(pool),'rollouts':rollouts,
            'all_experts_same_action':all_same,'future_request_overrides':overridden}


def best_expert(total,experts):
    minimum=min(float(total[e]) for e in experts)
    ties=[e for e in PREFERENCE if e in experts and abs(float(total[e])-minimum)<1e-8]
    return ties[0],ties,minimum


def fit_cost_tree(X,costs,depth,minleaf,experts,allowed):
    """CART splits minimize total leaf regret directly, not class accuracy."""
    regret=costs-costs[:,experts].min(1)[:,None]
    def grow(index,level):
        total=regret[index].sum(0);expert,ties,parent=best_expert(total,experts)
        node={'expert':expert,'ties':ties,'samples':len(index),'sum_regret':total.tolist(),'objective':parent}
        if level==depth or len(index)<2*minleaf or parent<=0:return node
        best=None
        for feature in allowed:
            order=np.argsort(X[index,feature],kind='stable');ii=index[order];value=X[ii,feature]
            changes=np.flatnonzero(value[:-1]!=value[1:])
            changes=changes[(changes+1>=minleaf)&(len(ii)-changes-1>=minleaf)]
            if len(changes)>64:changes=changes[np.unique(np.linspace(0,len(changes)-1,64).astype(int))]
            if not len(changes):continue
            cumul=np.cumsum(regret[ii],axis=0)
            left=cumul[changes][:,experts].min(1)
            right=(total[None,:]-cumul[changes])[:,experts].min(1)
            obj=left+right;j=int(np.argmin(obj));gain=parent-float(obj[j]);at=int(changes[j])
            if gain>1e-8 and (best is None or gain>best[0]+1e-8):
                best=(gain,feature,int(value[at]),ii[:at+1],ii[at+1:])
        if best is None:return node
        gain,feature,threshold,left,right=best
        node.update(feature=feature,threshold=threshold,gain=gain,left=grow(left,level+1),right=grow(right,level+1))
        return node
    return grow(np.arange(len(X)),0)


def tree_size(node):
    if 'feature' not in node:return {'nodes':1,'leaves':1,'depth':0,'features':[]}
    a,b=tree_size(node['left']),tree_size(node['right'])
    return {'nodes':1+a['nodes']+b['nodes'],'leaves':a['leaves']+b['leaves'],'depth':1+max(a['depth'],b['depth']),
            'features':sorted(set(a['features']+b['features']+[node['feature']]))}


def export_tree(name,tree,out,no_nn):
    def expression(node):
        if 'feature' not in node:return "2'd"+str(node['expert'])
        threshold=node['threshold'];constant=("-" if threshold<0 else "")+"16'sd"+str(abs(threshold))
        return f"(($signed(features[{node['feature']}]) <= {constant}) ? {expression(node['left'])} : {expression(node['right'])})"
    count=len(COMMON) if no_nn else len(FEATURES)
    code=f'// Isolated prototype; integer features, one expert index, no traffic state mutation.\nmodule gate_{name}(input wire signed [15:0] features [0:{count-1}], output wire [1:0] expert);\nassign expert = {expression(tree)};\nendmodule\n'
    (out/f'{name}.sv').write_text(code)
    write_json(out/f'{name}.json',{'name':name,'features':FEATURES[:count],'expert_map':NAMES,'equal_cost_preference':PREFERENCE,'tree':tree,'size':tree_size(tree)})


def prepare(split,model):
    global CASES,PACKETS,READY,FAMILIES,MODEL
    MODEL=model;data=V3/'public_mixed'
    if not data.exists():data=V3/'public_data/mixed_v3_data'
    manifest=json.loads((data/f'{split}_manifest.json').read_text())
    expected={'train':'optimization_train','validation':'policy_validation'}[split]
    if manifest['dataset_role']!=expected:raise ValueError('Only explicitly allowed training/validation roles may be read')
    CASES=ref.events.load_control_traces(data/f'{split}_traces.txt')
    FAMILIES={int(d['id']):d['family'] for d in manifest['case_details']}
    if set(CASES)!=set(FAMILIES):raise AssertionError('Manifest cases differ')
    source=(V3/'public_training/candidates/n128_h256_mae_s101' if model=='v3_mae' else
            V4/'training/candidates/n128_h256_asym15_s619')
    PACKETS={};READY={}
    with np.load(source/f'forecast_{split}.npz') as cache:
        for case,rows in CASES.items():
            nn=cache[f'case_{case}'].astype(np.int64);ready=cache[f'ready_{case}'].astype(bool)
            if nn.shape!=(len(rows),2,4):raise AssertionError('Forecast shape differs')
            packet,qual=make_packets(rows,nn)
            if not np.array_equal(ready,qual['common']):raise AssertionError('Cache readiness differs from causal128 history')
            PACKETS[case]=packet;READY[case]=qual
    return {'split':split,'role':expected,'data':str(data),'model':str(source),'cases':len(CASES),'seconds':sum(map(len,CASES.values())),
            'family_counts':{f:sum(v==f for v in FAMILIES.values()) for f in sorted(set(FAMILIES.values()))}}


def aggregate(metrics):
    out={}
    for name,keys in [('synthetic',[k for k in metrics if not FAMILIES[int(k)].startswith('public_')]),
                      ('public',[k for k in metrics if FAMILIES[int(k)].startswith('public_')])]:
        out[name]={'queue_area':sum(metrics[k]['queue_area'] for k in keys),
                   'maxq':max(metrics[k]['maxq'] for k in keys),
                   **{field:sum(metrics[k][field] for k in keys) for field in ['queue_area_ew','queue_area_ns','departures','overflow','final_queue_ew','final_queue_ns','safety_errors']}}
    out['family_areas']={f:sum(m['queue_area'] for k,m in metrics.items() if FAMILIES[int(k)]==f) for f in sorted(set(FAMILIES.values()))}
    out['total_area']=sum(m['queue_area'] for m in metrics.values())
    return out


def evaluate(task):
    name,expert,tree,qualification=task;metrics={};counts=[0,0,0];t0=time.time()
    for case,rows in CASES.items():
        c=GateController(expert,tree);monitor=ref.SafetyMonitor()
        for i,row in enumerate(rows):
            state=c.step(row,PACKETS[case][i],bool(READY[case][qualification][i]),return_state=True)
            monitor.observe(c,state)
            if c.stage==ref.events.GREEN and c.phase<4 and c.level==ref.events.NORMAL and c.prediction_available:
                which=expert if tree is None else choose_tree(tree,features(context(c)));counts[which]+=1
        metrics[case]={**c.metrics(),'safety_checks':monitor.checks,'safety_errors':0}
    return {'name':name,'qualification':qualification,**aggregate(metrics),'case_metrics':metrics,'expert_use_seconds':counts,'seconds':time.time()-t0}


def audit():
    # Different packet widths must not change fixed-expert event semantics.
    first=[];seen=set()
    for case in CASES:
        f=FAMILIES[case]
        if f not in seen:first.append(case);seen.add(f)
    frames=0
    for case in first:
        for expert in range(3):
            a=GateController(expert);b=ref.FrozenController(1)
            for i,row in enumerate(CASES[case][:300]):
                a.step(row,PACKETS[case][i],bool(READY[case]['common'][i]),return_state=False)
                b.step(row,PACKETS[case][i,8*expert:8*(expert+1)],bool(READY[case]['common'][i]),return_state=False)
                keys=('stage','phase','level','elapsed','budget','saved_queue','internal_queue','true_queue','queue_area','pending_priority','pending_ped')
                if any(getattr(a,k)!=getattr(b,k) for k in keys):raise AssertionError('Fixed gate differs from established event model')
                frames+=1
    # Future mutation leaves raw features and qualification before cut unchanged.
    case=first[0];cut=min(700,len(CASES[case])//2);rows=CASES[case].copy()
    raw=PACKETS[case][:,16:24].reshape(-1,4,2).transpose(0,2,1).copy()
    rng=np.random.default_rng(613001);rows[cut:,:2]=rng.integers(0,16,rows[cut:,:2].shape);raw[cut:]=rng.integers(0,256,raw[cut:].shape)
    packet,qual=make_packets(rows,raw)
    if not np.array_equal(packet[:cut],PACKETS[case][:cut]):raise AssertionError('Future entered feature prefix')
    for k in qual:
        if not np.array_equal(qual[k][:cut],READY[case][k][:cut]):raise AssertionError('Future entered readiness')
    return {'passed':True,'fixed_expert_frames_compared':frames,'causal_prefix_packet_values':int(packet[:cut].size),
            'future_cut':cut,'scope':'Train cases only; packet widths and causal feature generation; neural cache producer is unchanged'}


def main():
    global TREES,BASE
    ap=argparse.ArgumentParser();ap.add_argument('--state-target',type=int,default=10000);ap.add_argument('--workers',type=int,default=8)
    ap.add_argument('--models',default='v3_mae,v4_asym15');args=ap.parse_args()
    started=time.time();bounded.LIB=bounded.load_kernel(V3/'mpc_experiment/libmpc.so')
    out=HERE/'results';out.mkdir(exist_ok=True)
    config={'role':'training_and_grouped_policy_validation_only','models':args.models.split(','),'target_states_per_model':args.state_target,
            'history':128,'forecast_q4':True,'mpc_horizon':32,'terminal_weight':8,'teacher_rollout_seconds':HORIZON,
            'teacher_followup':'MA8 MPC replanned EVERY subsequent second; only first hold/end action forced',
            'training_actors':NAMES,'tree_depths':[3,4],'min_leaf':[64,128],'max_thresholds_per_feature':64,
            'tree_objective':'sum of leaf minimum aggregate rollout regret; no hard per-row argmin labels',
            'equal_leaf_cost_preference':[NAMES[e] for e in PREFERENCE],'features':FEATURES,'common_feature_count':len(COMMON),
            'no_nn_ablation':'same sampled states, costs restricted to current/MA8, common causal features only, same depth/leaf budgets',
            'selection':'minimize worst synthetic/public area ratio to better SAME-MPC current/MA8 common128, then mean ratio, then total',
            'native_simple_comparators':'current after1, MA8 and no-NN gate after8 valid seconds; reported separately',
            'uses_final':False,'changes_active_rtl':False,'seed':6174000,'workers':args.workers}
    write_json(out/'config.json',config)
    all_results={}
    for model in args.models.split(','):
        metadata=prepare('train',model);checks=audit();print('TRAIN_PREPARED',model,json.dumps(metadata),flush=True)
        quota=math.ceil(args.state_target/len(CASES));items=[]
        with cf.ProcessPoolExecutor(max_workers=args.workers,mp_context=mp.get_context('fork')) as pool:
            for n,result in enumerate(pool.map(collect_case,[(k,quota) for k in CASES],chunksize=1)):
                items.append(result)
                if (n+1)%24==0:print('LABELED',model,n+1,'states',sum(len(r['samples']) for r in items),flush=True)
        samples=[s for item in items for s in item['samples']]
        X=np.asarray([s[0] for s in samples],dtype=np.int16);costs=np.asarray([s[1] for s in samples],dtype=np.int64)
        state=np.asarray([s[2] for s in samples],dtype=np.int64);budgets=np.asarray([s[3] for s in samples],dtype=np.int16);actions=np.asarray([s[4] for s in samples],dtype=np.int8)
        if X.shape[1]!=len(FEATURES):raise AssertionError('Feature names differ')
        np.savez_compressed(out/f'{model}_training_states.npz',features=X,costs=costs,state=state,budgets=budgets,actions=actions)
        # Explicit equality property of the action-grouped teacher labels.
        for a in range(3):
            for b in range(a+1,3):
                mask=actions[:,a]==actions[:,b]
                if not np.all(costs[mask,a]==costs[mask,b]):raise AssertionError('Same action received different cost')
        training={'metadata':metadata,'audit':checks,'samples':len(samples),'rollouts':sum(i['rollouts'] for i in items),
                  'all_experts_same_action':sum(i['all_experts_same_action'] for i in items),
                  'future_hard_request_overrides':sum(i['future_request_overrides'] for i in items),
                  'informative_cost_states':int(np.count_nonzero(np.ptp(costs,axis=1))),
                  'case_sampling':[{k:v for k,v in i.items() if k!='samples'}|{'sample_count':len(i['samples'])} for i in items],
                  'cost_semantics':'J_roll under fixed MA8 follow-up, not an optimal global cost-to-go'}
        write_json(out/f'{model}_training.json',training)
        trees={};export=out/model;export.mkdir(exist_ok=True)
        for no_nn in (False,True):
            for depth in (3,4):
                for minleaf in (64,128):
                    name=f'{"no_nn" if no_nn else "three"}_d{depth}_l{minleaf}'
                    tree=fit_cost_tree(X,costs,depth,minleaf,[0,1] if no_nn else [0,1,2],range(len(COMMON) if no_nn else len(FEATURES)))
                    trees[name]=tree;export_tree(name,tree,export,no_nn)
                    print('TRAINED_TREE',model,name,json.dumps(tree_size(tree)),flush=True)
        validation_meta=prepare('validation',model)
        tasks=[(name,None,tree,'common') for name,tree in trees.items()]
        tasks += [(f'{NAMES[e]}_common',e,None,'common') for e in range(3)]
        tasks += [('current_native',0,None,'native_current'),('ma8_native',1,None,'native_ma8')]
        tasks += [(name+'_native',None,tree,'native_ma8') for name,tree in trees.items() if name.startswith('no_nn')]
        results=[]
        with cf.ProcessPoolExecutor(max_workers=args.workers,mp_context=mp.get_context('fork')) as pool:
            for result in pool.map(evaluate,tasks,chunksize=1):
                results.append(result);print('VALIDATED',model,result['name'],result['synthetic']['queue_area'],result['public']['queue_area'],flush=True)
        baseline={r['name']:r for r in results if r['name'] in ['current_common','ma8_common','nn_common','current_native','ma8_native']}
        for r in results:
            ratios=[]
            for domain in ('synthetic','public'):
                best=min(baseline[k][domain]['queue_area'] for k in ('current_common','ma8_common'))
                ratios.append(r[domain]['queue_area']/best)
                r[domain]['improvement_percent']={k:100*(v[domain]['queue_area']-r[domain]['queue_area'])/v[domain]['queue_area'] for k,v in baseline.items()}
            r['worst_domain_ratio']=max(ratios);r['mean_domain_ratio']=sum(ratios)/2
            if r['name'] in trees:r['tree_size']=tree_size(trees[r['name']])
        rank=lambda r:(r['worst_domain_ratio'],r['mean_domain_ratio'],r['total_area'])
        selected={kind:min((r for r in results if r['name'].startswith(prefix) and r['qualification']=='common'),key=rank)['name']
                  for kind,prefix in [('three_expert','three_'),('no_nn','no_nn_')]}
        report={'model':model,'validation':validation_meta,'training':training,'selected':selected,'results':results,
                'uses_final':False,'evidence':'event-equivalent reference plus integer MPC; not actual RTL or board performance'}
        write_json(out/f'{model}_validation.json',report);all_results[model]=report
        print('MODEL_COMPLETE',model,json.dumps(selected),flush=True)
    write_json(out/'summary.json',{'complete':True,'config':config,'models':all_results,'seconds':time.time()-started,'uses_final':False})
    print('DECISION_RESEARCH_PASS',json.dumps({'models':list(all_results),'seconds':time.time()-started}),flush=True)


if __name__=='__main__':main()
