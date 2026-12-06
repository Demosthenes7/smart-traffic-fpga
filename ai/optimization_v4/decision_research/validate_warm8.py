"""One warm8 startup variant per already selected tree; validation only."""
import json
import time
import numpy as np
import train_gate as g


class WarmPolicy:
    def __init__(self,tree):self.tree=tree
    def __call__(self,x):
        if x.adaptive and min(x.queue)>=224:return 45
        which=g.choose_tree(self.tree,g.features(x)) if x.prediction_q4[32] else 1
        return g.mpc(x,which)


def main():
    start=time.time();g.bounded.LIB=g.bounded.load_kernel(g.V3/'mpc_experiment/libmpc.so')
    summary=json.loads((g.HERE/'results/summary.json').read_text())
    assert summary['complete'] and not summary['uses_final']
    # Separate finite readiness/reset check, never a final-data scenario.
    rows=np.zeros((200,4),dtype=np.int64);rows[25,0]=16
    _,r=g.make_packets(rows,np.zeros((200,2,4),dtype=np.int64))
    assert not r['native_ma8'][6] and r['native_ma8'][7]
    assert not r['native_ma8'][25:33].any() and r['native_ma8'][33]
    assert not r['common'][:153].any() and r['common'][153]
    all_reports={}
    for model,original in summary['models'].items():
        name=original['selected']['three_expert']
        tree=json.loads((g.HERE/'results'/model/(name+'.json')).read_text())['tree']
        metadata=g.prepare('validation',model);metrics={};use=[0,0,0];cold_ma8_seconds=0
        for case,values in g.CASES.items():
            c=g.GateController(1);c.policy=WarmPolicy(tree);monitor=g.ref.SafetyMonitor()
            for i,row in enumerate(values):
                nn_ready=bool(g.READY[case]['common'][i])
                packet=np.r_[g.PACKETS[case][i],int(nn_ready)]
                state=c.step(row,packet,bool(g.READY[case]['native_ma8'][i]),return_state=True)
                monitor.observe(c,state)
                if c.stage==g.ref.events.GREEN and c.phase<4 and c.level==g.ref.events.NORMAL and c.prediction_available:
                    expert=g.choose_tree(tree,g.features(g.context(c))) if nn_ready else 1
                    use[expert]+=1;cold_ma8_seconds+=not nn_ready
            metrics[case]={**c.metrics(),'safety_checks':monitor.checks,'safety_errors':0}
        result={'model':model,'tree':name,'qualification':'8valid -> MA8;128valid -> selected tree; flow>15 resets both; no new tree/grid',
                **g.aggregate(metrics),'case_metrics':metrics,'expert_use_seconds':use,'cold_ma8_seconds':cold_ma8_seconds,
                'validation':metadata,'uses_final':False}
        by={r['name']:r for r in original['results']}
        for domain in ('synthetic','public'):
            result[domain]['improvement_percent']={k:100*(by[k][domain]['queue_area']-result[domain]['queue_area'])/by[k][domain]['queue_area']
                for k in ['current_common','ma8_common','nn_common','current_native','ma8_native',name,original['selected']['no_nn']+'_native']}
        all_reports[model]=result
        g.write_json(g.HERE/'results'/f'{model}_warm8.json',result)
        print('WARM8_VALIDATED',model,json.dumps({d:result[d] for d in ['synthetic','public']}),flush=True)
    g.write_json(g.HERE/'results/warm8_summary.json',{'passed':True,'readiness_reset_check':True,'uses_final':False,'models':all_reports,'seconds':time.time()-start})
    print('WARM8_PASS',time.time()-start,flush=True)


if __name__=='__main__':main()
