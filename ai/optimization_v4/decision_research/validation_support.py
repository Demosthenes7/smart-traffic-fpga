"""Read only the two allowed policy-validation populations and evaluate gates."""
from __future__ import annotations
import json
import numpy as np
import train_gate as g

class WarmPolicy:
    def __init__(self,tree=None):self.tree=tree
    def __call__(self,x):
        if x.adaptive and min(x.queue)>=224:return 45
        expert=1 if not x.prediction_q4[32] else (2 if self.tree is None else g.choose_tree(self.tree,g.features(x)))
        return g.mpc(x,expert)

def prepare_dataset(label):
    if label=='original':return g.prepare('validation','v4_asym15')
    if label!='expanded':raise ValueError('Only explicitly allowed validation populations may be opened')
    data=g.V4/'augmented_data';manifest=json.loads((data/'validation_manifest.json').read_text())
    if manifest['dataset_role']!='policy_validation' or manifest['case_count']!=144:raise ValueError('Expected fixed144 policy-validation cases')
    g.CASES=g.ref.events.load_control_traces(data/'validation_traces.txt')
    g.FAMILIES={int(d['id']):d['family'] for d in manifest['case_details']};g.MODEL='v4_asym15'
    cache=g.V4/'policy_research/cross_cache/n128_h256_asym15_s619'
    frozen=json.loads((g.V4/'training/candidates/n128_h256_asym15_s619/model.json').read_text())
    assert json.loads((cache/'model.json').read_text())==frozen,'Cross cache model differs'
    g.PACKETS={};g.READY={}
    with np.load(cache/'forecast_validation.npz') as arrays:
        for case,rows in g.CASES.items():
            nn=arrays[f'case_{case}'].astype(np.int64);ready=arrays[f'ready_{case}'].astype(bool)
            assert nn.shape==(len(rows),2,4)
            packet,qual=g.make_packets(rows,nn)
            assert np.array_equal(ready,qual['common'])
            g.PACKETS[case]=packet;g.READY[case]=qual
    return {'split':'validation','role':'policy_validation','population':label,'data':str(data),
      'model':str(g.V4/'training/candidates/n128_h256_asym15_s619/model.json'),'forecast_cache':str(cache),
      'cases':len(g.CASES),'seconds':sum(map(len,g.CASES.values())),'uses_final':False}

def evaluate(spec):
    name,expert,tree,qualification=spec
    metrics={};use=[0,0,0];warm_count=0
    for case,rows in g.CASES.items():
        c=g.GateController(expert,tree)
        if qualification=='warm8':c.policy=WarmPolicy(tree)
        monitor=g.ref.SafetyMonitor()
        for i,row in enumerate(rows):
            neural_ready=bool(g.READY[case]['common'][i])
            packet=g.PACKETS[case][i]
            if qualification=='warm8':packet=np.r_[packet,int(neural_ready)]
            ready=g.READY[case]['native_ma8' if qualification=='warm8' else qualification][i]
            state=c.step(row,packet,bool(ready),return_state=True);monitor.observe(c,state)
            if c.stage==g.ref.events.GREEN and c.phase<4 and c.level==g.ref.events.NORMAL and c.prediction_available:
                if qualification=='warm8' and not neural_ready:choice=1;warm_count+=1
                else:choice=int(expert) if tree is None else g.choose_tree(tree,g.features(g.context(c)))
                use[choice]+=1
        metrics[case]={**c.metrics(),'safety_checks':monitor.checks,'safety_errors':0}
    return {'name':name,'qualification':qualification,**g.aggregate(metrics),'case_metrics':metrics,
      'expert_use_seconds':use,'warm_ma8_seconds':warm_count,'uses_final':False}

def verify_public_identity(original):
    # Called after preparing expanded; only packet/input arrays, never scores.
    expanded=[k for k in g.CASES if g.FAMILIES[k].startswith('public_')]
    assert len(original)==len(expanded)==48
    for (old,rows,packet),new in zip(original,expanded):
        assert np.array_equal(rows,g.CASES[new]),'Shared public input differs'
        assert np.array_equal(packet,g.PACKETS[new]),'Shared public forecast/feature packet differs'
    return [[old,new] for (old,_,_),new in zip(original,expanded)]

def public_snapshot():
    return [(k,g.CASES[k].copy(),g.PACKETS[k].copy()) for k in g.CASES if g.FAMILIES[k].startswith('public_')]

def robust_report(original,expanded):
    old={r['name']:r for r in original};new={r['name']:r for r in expanded}
    assert set(old)==set(new)
    result=[]
    for name in old:
        assert old[name]['public']['queue_area']==new[name]['public']['queue_area'],'Shared public controller result differs'
        scopes={}
        for group,table,domain in [('original_synthetic',old,'synthetic'),('expanded_synthetic',new,'synthetic'),('public_day3',new,'public')]:
            area=table[name][domain]['queue_area']
            comparators=['current_native','ma8_native','nn_common','nn_warm8']
            base={key:table[key][domain]['queue_area'] for key in comparators}
            scopes[group]={'queue_area':area,'peak':table[name][domain]['maxq'],
              'improvement_percent':{key:100*(value-area)/value for key,value in base.items()},
              'ratio_to_best_native_simple':area/min(base[k] for k in ['current_native','ma8_native'])}
        ratios=[scopes[k]['ratio_to_best_native_simple'] for k in ['original_synthetic','expanded_synthetic','public_day3']]
        result.append({'name':name,'qualification':old[name]['qualification'],'groups':scopes,
          'worst_ratio':max(ratios),'weighted_ratio':.25*ratios[0]+.25*ratios[1]+.5*ratios[2]})
    return sorted(result,key=lambda r:(r['worst_ratio'],r['weighted_ratio']))
