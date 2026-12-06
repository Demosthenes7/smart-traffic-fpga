"""Fixed already-selected trees on both validation populations; no fitting."""
import concurrent.futures as cf
import json,multiprocessing as mp,time
import train_gate as g
import validation_support as v

def selected_specs():
    selected=json.loads((g.HERE/'results/summary.json').read_text())['models']['v4_asym15']['selected']
    trees={kind:json.loads((g.HERE/'results/v4_asym15'/(name+'.json')).read_text())['tree'] for kind,name in selected.items()}
    specs=[('current_common',0,None,'common'),('ma8_common',1,None,'common'),('nn_common',2,None,'common'),
      ('current_native',0,None,'native_current'),('ma8_native',1,None,'native_ma8'),('nn_warm8',2,None,'warm8'),
      ('selected_three_common',None,trees['three_expert'],'common'),('selected_three_warm8',None,trees['three_expert'],'warm8'),
      ('selected_no_nn_common',None,trees['no_nn'],'common'),('selected_no_nn_native',None,trees['no_nn'],'native_ma8')]
    return selected,specs

def main():
    started=time.time();g.bounded.LIB=g.bounded.load_kernel(g.V3/'mpc_experiment/libmpc.so')
    selected,specs=selected_specs();reports={};snapshot=None;pairs=None
    for label in ['original','expanded']:
        metadata=v.prepare_dataset(label)
        if label=='original':snapshot=v.public_snapshot()
        else:pairs=v.verify_public_identity(snapshot)
        with cf.ProcessPoolExecutor(max_workers=8,mp_context=mp.get_context('fork')) as pool:results=list(pool.map(v.evaluate,specs))
        reports[label]={'metadata':metadata,'results':results}
        print('FIXED_TREE_VALIDATION',label,json.dumps({r['name']:[r['synthetic']['queue_area'],r['public']['queue_area']] for r in results}),flush=True)
    report={'uses_final':False,'trees_refit':False,'selected_previously_on_original_validation':selected,
      'public_counted_once':True,'public_input_and_packet_pairs':pairs,'populations':reports,
      'robust':v.robust_report(reports['original']['results'],reports['expanded']['results']),'seconds':time.time()-started}
    g.write_json(g.HERE/'results/cross_validation.json',report)
    print('FIXED_TREE_CROSS_PASS',json.dumps(report['robust'][:4]),flush=True)

if __name__=='__main__':main()
