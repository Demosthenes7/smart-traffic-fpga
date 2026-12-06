"""Exactly27 mixed-validation MPC candidates plus best-candidate ablations.

Model selection is fixed to old n16_h32_mae_s47_qat and one public-trained
candidate per architecture, chosen solely by reported four-head validation MAE.
Only mixed train/validation metadata and forecast_validation caches are read.
"""
from __future__ import annotations
import concurrent.futures as cf
import json
import multiprocessing as mp
from pathlib import Path
import sys
import time
import numpy as np

HERE=Path(__file__).resolve().parent
V3=HERE.parent
sys.path.insert(0,str(HERE));sys.path.insert(0,str(V3))
import run_bounded as bounded
from event_sim import load_control_traces,run_scenario
from model_math import sequence_predict
from search_v3 import Policy

CASES={};PREDICTIONS={};CURRENT={};MEAN8={};FAMILIES={};PURE={};V2BASE={};AFFINES={}
AFFINE_PARAMETERS=[-8,8,0,16,12,0,2,0]
OLD_NAME='n16_h32_mae_s47_qat'


def aggregate(metrics):
    return {'queue_area':sum(row['queue_area'] for row in metrics.values()),
            'maximum_queue':max(row['maxq'] for row in metrics.values()),
            'maximum_case_area':max(row['queue_area'] for row in metrics.values()),
            'departures':sum(row['departures'] for row in metrics.values()),
            'direction_areas':[sum(row[f'queue_area_{direction}'] for row in metrics.values()) for direction in ('ew','ns')],
            'family_areas':{family:sum(metrics[case]['queue_area'] for case in CASES if FAMILIES[case]==family) for family in sorted(set(FAMILIES.values()))}}


def improvement(reference,treatment):return 100*(reference-treatment)/reference


def evaluate(task):
    name,horizon,eta,source=task;started=time.time();policy=bounded.MPCPolicy(horizon,eta)
    metrics={}
    for case,rows in CASES.items():
        q,ready=PREDICTIONS[name,case]
        predictions=q if source=='mlp' else (CURRENT[case] if source=='current' else MEAN8[case])
        metrics[case]=run_scenario(rows,predictions=(predictions,ready),ai_enabled=True,policy=policy)['metrics']
    result=aggregate(metrics);v2=aggregate(V2BASE);affine=aggregate(AFFINES[name]);old_affine=aggregate(AFFINES[OLD_NAME]);pure=aggregate(PURE)
    result.update(model=name,horizon=horizon,terminal_eta=eta,source=source,seconds=time.time()-started,
       improvement_vs_v2_percent=improvement(v2['queue_area'],result['queue_area']),
       improvement_vs_same_model_affine_percent=improvement(affine['queue_area'],result['queue_area']),
       improvement_vs_frozen_original_affine_percent=improvement(old_affine['queue_area'],result['queue_area']),
       improvement_vs_pure_percent=improvement(pure['queue_area'],result['queue_area']),
       family_ratios_vs_v2={f:area/v2['family_areas'][f] for f,area in result['family_areas'].items()},
       family_ratios_vs_same_model_affine={f:area/affine['family_areas'][f] for f,area in result['family_areas'].items()},
       paired_cases_worse_than_v2=sum(metrics[k]['queue_area']>V2BASE[k]['queue_area'] for k in CASES),
       paired_cases_worse_than_same_model_affine=sum(metrics[k]['queue_area']>AFFINES[name][k]['queue_area'] for k in CASES),
       worst_paired_area_ratio_vs_v2=max(metrics[k]['queue_area']/max(1,V2BASE[k]['queue_area']) for k in CASES),
       case_metrics=metrics)
    result['worst_family_ratio_vs_v2']=max(result['family_ratios_vs_v2'].values())
    return result


def main():
    global CASES,PREDICTIONS,CURRENT,MEAN8,FAMILIES,PURE,V2BASE,AFFINES
    started=time.time();bounded.LIB=bounded.load_kernel(bounded.compile_kernel());kernel_check=bounded.kernel_check()
    data=V3/'public_mixed';manifest=json.loads((data/'validation_manifest.json').read_text())
    assert manifest['dataset_role']=='policy_validation' and manifest['case_count']==84
    CASES=load_control_traces(data/'validation_traces.txt');assert len(CASES)==84
    FAMILIES={int(detail['id']):detail['family'] for detail in manifest['case_details']}
    training=json.loads((V3/'public_training/training_results.json').read_text())
    assert training['complete'] and not training.get('final_holdout_read',False)
    selected=[]
    for inputs,hidden in [(16,32),(128,256)]:
        candidate=min((c for c in training['candidates'] if (c['inputs'],c['hidden'])==(inputs,hidden)),key=lambda c:c['validation_q4']['mean_mae'])
        selected.append(candidate)
    directories={OLD_NAME:V3/'mixed_cache'/OLD_NAME}
    directories.update({candidate['name']:V3/'public_training/candidates'/candidate['name'] for candidate in selected})
    for name,directory in directories.items():
        with np.load(directory/'forecast_validation.npz') as cache:
            for case,rows in CASES.items():
                q=cache[f'case_{case}'];ready=cache[f'ready_{case}']
                assert q.shape==(len(rows),2,4) and ready.shape==(len(rows),)
                PREDICTIONS[name,case]=(q.transpose(0,2,1).reshape(len(rows),8),ready)
    v2=json.loads((HERE/'model_v2_reference.json').read_text())
    for case,rows in CASES.items():
        PURE[case]=run_scenario(rows,ai_enabled=False)['metrics']
        q,r=sequence_predict(rows[:,:2],v2)
        V2BASE[case]=run_scenario(rows,predictions=(np.tile(q[:,:,0],(1,4)),r),ai_enabled=True,
                                policy=Policy([-8,8,0,16,12,0,0,0]))['metrics']
        CURRENT[case]=np.tile(rows[:,:2]*16,(1,4))
        running=np.vstack([np.zeros((1,2),dtype=np.int64),rows[:,:2].cumsum(0)])
        mean=np.zeros((len(rows),2),dtype=np.int64);mean[7:]=(running[8:]-running[:-8])*2
        MEAN8[case]=np.tile(mean,(1,4))
    for name in directories:
        AFFINES[name]={case:run_scenario(rows,predictions=PREDICTIONS[name,case],ai_enabled=True,
                                       policy=Policy(AFFINE_PARAMETERS))['metrics'] for case,rows in CASES.items()}
    if '--refresh-report' in sys.argv:
        path=HERE/'mixed_validation_results.json'
        existing=json.loads(path.read_text())
        existing['baseline_case_metrics']={'pure':PURE,'v2':V2BASE,'affine_by_model':AFFINES}
        existing['baseline_report_refreshed_without_new_mpc_candidates']=True
        path.write_text(json.dumps(existing,indent=2)+'\n')
        print('BASELINE_CASE_REPORT_COMPLETE',flush=True)
        return
    tasks=[(name,t,eta,'mlp') for name in directories for t,eta in bounded.CONFIGS]
    assert len(tasks)==27
    with cf.ProcessPoolExecutor(max_workers=9,mp_context=mp.get_context('fork')) as pool:
        rows=[]
        for index,result in enumerate(pool.map(evaluate,tasks,chunksize=1)):
            rows.append(result)
            print('MIXED_CANDIDATE '+json.dumps({k:result[k] for k in ['model','horizon','terminal_eta','queue_area','improvement_vs_v2_percent','maximum_queue']}),flush=True)
    rows.sort(key=lambda row:(row['queue_area'],row['maximum_queue'],row['worst_family_ratio_vs_v2']))
    best=rows[0]
    ablations=[evaluate((best['model'],best['horizon'],best['terminal_eta'],source)) for source in ('current','mean8')]
    gains={row['source']:improvement(row['queue_area'],best['queue_area']) for row in ablations}
    result={'experiment':'Bounded27-candidate offline MPC mixed validation; no FPGA deployment',
        'model_selection':'Original frozen n16_h32_mae_s47_qat plus minimum four-head Q4 validation MAE per public-trained architecture; no controller scores used to choose the two public models',
        'models':[{'name':OLD_NAME,'kind':'original_synthetic_frozen'}]+[
            {'name':c['name'],'kind':'public_mixed_trained','inputs':c['inputs'],'hidden':c['hidden'],
             'stage':c['stage'],'validation_q4_mean_mae':c['validation_q4']['mean_mae']} for c in selected],
        'data':str(data),'dataset_role':'policy_validation','case_count':len(CASES),
        'logical_seconds':sum(len(rows) for rows in CASES.values()),'family_case_counts':{f:sum(FAMILIES[k]==f for k in CASES) for f in sorted(set(FAMILIES.values()))},
        'candidate_count':27,'parameter_grid':bounded.CONFIGS,'affine_parameters':AFFINE_PARAMETERS,
        'kernel_check':kernel_check,'pure':aggregate(PURE),'v2':aggregate(V2BASE),
        'affine_by_model':{name:aggregate(metrics) for name,metrics in AFFINES.items()},
        'candidates':rows,'best':{key:value for key,value in best.items() if key!='case_metrics'},
        'best_mpc_same_policy_ablations':ablations,'mlp_gain_over_same_mpc_baselines_percent':gains,
        'mlp_benefit_over_either':any(value>0 for value in gains.values()),
        'mlp_benefit_over_both':all(value>0 for value in gains.values()),
        'rtl_discussion_candidate':best['improvement_vs_v2_percent']>=3 and any(value>0 for value in gains.values()),
        'ranking':'total queue area primary; global peak and worst family ratio secondary; paired harm is reported, not a zero-harm rejection',
        'read_final':False,'model_or_rtl_changed':False,'seconds':time.time()-started}
    (HERE/'mixed_validation_results.json').write_text(json.dumps(result,indent=2)+'\n')
    print('MIXED_FULL_COMPLETE '+json.dumps({**result['best'],'mlp_baseline_gains':gains,'rtl_discussion_candidate':result['rtl_discussion_candidate']}),flush=True)


if __name__=='__main__':main()
