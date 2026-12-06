"""Reuse frozen6 neural rules and the frozen strong no-NN rule on both val sets."""
from pathlib import Path
import json,os,subprocess,sys,time
import numpy as np

HERE=Path(__file__).resolve().parent
V4=HERE.parent
V3=Path('/root/autodl-tmp/traffic_smart_v3_capacity_20261206')
sys.path.insert(0,str(V3))
import final_reference_eval as ref


def main():
    started=time.time();model_name='n128_h256_asym15_s619'
    original_data=V3/'public_mixed';expanded_data=V4/'augmented_data'
    source=V4/'training/candidates'/model_name
    original=ref.events.load_control_traces(original_data/'validation_traces.txt')
    expanded=ref.events.load_control_traces(expanded_data/'validation_traces.txt')
    om=json.loads((original_data/'validation_manifest.json').read_text());em=json.loads((expanded_data/'validation_manifest.json').read_text())
    assert om['dataset_role']==em['dataset_role']=='policy_validation'
    public_original=[int(d['id']) for d in om['case_details'] if d['family'].startswith('public_')]
    public_expanded=[int(d['id']) for d in em['case_details'] if d['family'].startswith('public_')]
    assert len(public_original)==len(public_expanded)==48
    for a,b in zip(public_original,public_expanded):assert np.array_equal(original[a],expanded[b]),'Public day3 differs; cannot deduplicate blindly'
    cache=HERE/'cross_cache'/model_name;cache.mkdir(parents=True,exist_ok=True)
    model=json.loads((source/'model.json').read_text());payload={}
    for case,rows in expanded.items():
        q,ready=ref.gpu_sequence_predict(rows[:,:2],model);ready[:127]=False
        payload[f'case_{case}']=q;payload[f'ready_{case}']=ready
    np.savez_compressed(cache/'forecast_validation.npz',**payload)
    (cache/'model.json').write_text(json.dumps(model))
    (cache/'cache_provenance.json').write_text(json.dumps({'model':str(source/'model.json'),'data':str(expanded_data),
       'role':'policy_validation','cases':len(expanded),'common_cold':128,'used_for_training':False,'used_final':False,
       'inference':'Existing frozen GPU FP64 integer-equivalent causal predictor, no parameter updates'},indent=2))
    print('CROSS_CACHE_READY',model_name,len(expanded),flush=True)
    commands=[]
    for label,data,candidate_cache in [('original',original_data,source),('expanded',expanded_data,cache)]:
        commands.append([sys.executable,str(HERE/'search_causal.py'),'--validation-only','--data',str(data),'--cache',str(candidate_cache),
            '--configuration-file',str(HERE/'frozen_small_rule_reuse.json'),'--output',str(HERE/f'reuse_{label}'),'--workers','6'])
        commands.append([sys.executable,str(HERE/'search_causal.py'),'--validation-only','--without-nn','--data',str(data),'--cache',str(candidate_cache),
            '--configuration-file',str(HERE/'no_nn_small_rule_reuse.json'),'--output',str(HERE/f'reuse_no_nn_{label}'),'--workers','4'])
    for command in commands:subprocess.run(command,check=True)
    report={'model':model_name,'read_final':False,'rules_refit':False,'model_retrained':False,'mpc':[32,8],
        'public_case_pairs':[list(pair) for pair in zip(public_original,public_expanded)],'public_arrays_identical':True,
        'robust_union_case_count':36+96+48,'public_counted_once':True,'seconds':time.time()-started}
    (HERE/'cross_reuse_metadata.json').write_text(json.dumps(report,indent=2))
    print('CROSS_RULE_REUSE_COMPLETE',json.dumps(report),flush=True)


if __name__=='__main__':main()
