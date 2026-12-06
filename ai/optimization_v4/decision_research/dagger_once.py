"""One authorized cost-sensitive aggregation round, never final-data fitting.

Visit the original TRAIN trajectories with the previously selected warm8 gate,
label about10k valid neural-ready states with the same one-step64s teacher,
merge with the original state pool, and refit only the original finite tree
grid. The newly added validation population is not a training source.
"""
from __future__ import annotations
import concurrent.futures as cf
import json,math,multiprocessing as mp,time
import numpy as np
import train_gate as g
import validation_support as v
STUDENT_TREE=None

def collect_visitation(task):
    case,quota=task;rows=g.CASES[case];rng=np.random.default_rng(6208000+case)
    c=g.GateController(1);c.policy=v.WarmPolicy(STUDENT_TREE)
    reservoir=[];seen=0
    for i,row in enumerate(rows):
        neural_ready=bool(g.READY[case]['common'][i])
        c.step(row,np.r_[g.PACKETS[case][i],int(neural_ready)],bool(g.READY[case]['native_ma8'][i]),return_state=False)
        # The tree is actually used only after128, even though startup is8.
        if not neural_ready or i+g.HORIZON>=len(rows) or not g.eligible(c):continue
        seen+=1;at=len(reservoir) if len(reservoir)<quota else int(rng.integers(seen))
        if at<quota:
            entry=(i,g.clone(c))
            if at==len(reservoir):reservoir.append(entry)
            else:reservoir[at]=entry
    samples=[];rollouts=0
    for i,state in reservoir:
        features,costs,budgets,actions,actual,n=g.label_state(case,i,state)
        samples.append((features,costs,[case,i,3,state.phase,state.elapsed,*state.saved_queue,*state.true_queue],budgets,actions))
        rollouts+=n
    return {'case':case,'seen':seen,'samples':samples,'rollouts':rollouts}

def make_specs(trees,prior):
    specs=[('current_common',0,None,'common'),('ma8_common',1,None,'common'),('nn_common',2,None,'common'),
      ('current_native',0,None,'native_current'),('ma8_native',1,None,'native_ma8'),('nn_warm8',2,None,'warm8'),
      ('prior_three_common',None,prior,'common'),('prior_three_warm8',None,prior,'warm8')]
    for name,tree in trees.items():
        no=name.startswith('no_nn')
        specs.append(('dagger_'+name+'_common',None,tree,'common'))
        specs.append(('dagger_'+name+('_native' if no else '_warm8'),None,tree,'native_ma8' if no else 'warm8'))
    return specs

def main():
    global STUDENT_TREE
    started=time.time();out=g.HERE/'results/dagger_once';out.mkdir(parents=True,exist_ok=True)
    g.bounded.LIB=g.bounded.load_kernel(g.V3/'mpc_experiment/libmpc.so')
    summary=json.loads((g.HERE/'results/summary.json').read_text())
    selected=summary['models']['v4_asym15']['selected']['three_expert']
    STUDENT_TREE=json.loads((g.HERE/'results/v4_asym15'/(selected+'.json')).read_text())['tree']
    config={'model':'v4_asym15','rounds':1,'student_tree':selected,'student_startup':'MA8 after8, tree after128',
      'target_additional_states':10000,'sample_seed_base':6208000,'train_only':True,'uses_final':False,
      'teacher':'one legal next-step hold/end, then identical MA8 receding-horizon followup64s',
      'depths':[3,4],'min_leaf':[64,128],'max_thresholds':64,'features_unchanged':g.FEATURES,
      'new_no_nn':'same merged state pool; allowed features0..24 and expertscurrent/MA8 only',
      'selection':'worst ratio to better natural-current1/natural-MA8 across original synthetic36, expanded synthetic96, public48 once; then weights.25/.25/.5',
      'further_rounds_allowed':False}
    g.write_json(out/'config.json',config)
    metadata=g.prepare('train','v4_asym15');quota=math.ceil(10000/len(g.CASES));parts=[]
    with cf.ProcessPoolExecutor(max_workers=8,mp_context=mp.get_context('fork')) as pool:
        for index,part in enumerate(pool.map(collect_visitation,[(k,quota) for k in g.CASES],chunksize=1)):
            parts.append(part)
            if (index+1)%48==0:print('DAGGER_LABELED',index+1,sum(len(p['samples']) for p in parts),flush=True)
    added=[sample for part in parts for sample in part['samples']]
    with np.load(g.HERE/'results/v4_asym15_training_states.npz') as old:
        arrays={key:old[key].copy() for key in ['features','costs','state','budgets','actions']}
    X=np.asarray([r[0] for r in added],dtype=np.int16);costs=np.asarray([r[1] for r in added],dtype=np.int64)
    state=np.asarray([r[2] for r in added],dtype=np.int64);budgets=np.asarray([r[3] for r in added],dtype=np.int16);actions=np.asarray([r[4] for r in added],dtype=np.int8)
    np.savez_compressed(out/'additional_training_states.npz',features=X,costs=costs,state=state,budgets=budgets,actions=actions)
    prior_count=len(arrays['state']);merged={key:np.concatenate([arrays[key],new]) for key,new in [('features',X),('costs',costs),('state',state),('budgets',budgets),('actions',actions)]}
    keep=[];identities={}
    for i,row in enumerate(merged['state']):
        # Ignore source actor; retain exactly the same physical state once.
        key=tuple(row[[0,1,3,4,5,6,7,8]].tolist())
        if key in identities:
            earlier=identities[key]
            assert np.array_equal(merged['costs'][earlier],merged['costs'][i]),'Duplicate physical state has different teacher cost'
        else:identities[key]=i;keep.append(i)
    merged={key:value[keep] for key,value in merged.items()}
    X,costs=merged['features'],merged['costs']
    for a in range(3):
        for b in range(a+1,3):
            mask=merged['actions'][:,a]==merged['actions'][:,b]
            assert np.all(costs[mask,a]==costs[mask,b]),'Same action costs differ'
    np.savez_compressed(out/'merged_training_states.npz',**merged)
    train={'metadata':metadata,'original_states':prior_count,'sampled_student_states':len(added),'unique_merged_states':len(X),
      'new_unique_states':len(X)-prior_count,'rollouts':sum(p['rollouts'] for p in parts),
      'informative_merged_states':int(np.count_nonzero(np.ptp(costs,axis=1))),
      'only_one_round':True,'uses_validation_for_labels':False,'uses_final':False}
    g.write_json(out/'training.json',train);trees={};tree_dir=out/'trees';tree_dir.mkdir(exist_ok=True)
    for no in [False,True]:
        for depth in [3,4]:
            for leaf in [64,128]:
                name=f'{"no_nn" if no else "three"}_d{depth}_l{leaf}'
                trees[name]=g.fit_cost_tree(X,costs,depth,leaf,[0,1] if no else [0,1,2],range(len(g.COMMON) if no else len(g.FEATURES)))
                g.export_tree(name,trees[name],tree_dir,no)
                print('DAGGER_TREE_FIT',name,json.dumps(g.tree_size(trees[name])),flush=True)
    specs=make_specs(trees,STUDENT_TREE);reports={};snapshot=None;pairs=None
    for label in ['original','expanded']:
        vm=v.prepare_dataset(label)
        if label=='original':snapshot=v.public_snapshot()
        else:pairs=v.verify_public_identity(snapshot)
        with cf.ProcessPoolExecutor(max_workers=8,mp_context=mp.get_context('fork')) as pool:results=list(pool.map(v.evaluate,specs))
        reports[label]={'metadata':vm,'results':results}
        print('DAGGER_VALIDATED',label,json.dumps({r['name']:[r['synthetic']['queue_area'],r['public']['queue_area']] for r in results}),flush=True)
    robust=v.robust_report(reports['original']['results'],reports['expanded']['results'])
    tree_rows=[r for r in robust if r['name'].startswith('dagger_three_')]
    best_tree=tree_rows[0];raw_best=min((r for r in robust if r['name'] in ['nn_common','nn_warm8']),key=lambda r:(r['worst_ratio'],r['weighted_ratio']))
    report={'config':config,'training':train,'populations':reports,'public_input_and_packet_pairs':pairs,'public_counted_once':True,
      'robust':robust,'best_dagger_tree':best_tree,'best_pure_neural':raw_best,
      'tree_beats_best_neural_robust_objective':(best_tree['worst_ratio'],best_tree['weighted_ratio'])<(raw_best['worst_ratio'],raw_best['weighted_ratio']),
      'no_further_round_or_retune':True,'uses_final':False,'seconds':time.time()-started}
    g.write_json(out/'report.json',report)
    print('DAGGER_ONCE_PASS',json.dumps({'best_tree':best_tree,'best_neural':raw_best,'tree_better':report['tree_beats_best_neural_robust_objective'],'seconds':report['seconds']}),flush=True)

if __name__=='__main__':main()
