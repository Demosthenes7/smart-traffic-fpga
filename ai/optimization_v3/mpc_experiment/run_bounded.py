"""Bounded nine-candidate MPC validation experiment; never reads final data."""
from __future__ import annotations
import argparse
import concurrent.futures as cf
import ctypes
import json
import multiprocessing as mp
import os
from pathlib import Path
import subprocess
import sys
import time

import numpy as np

HERE=Path(__file__).resolve().parent
V3=HERE.parent
sys.path.insert(0,str(V3))
from event_sim import load_control_traces,run_scenario
from model_math import sequence_predict
from search_v3 import Policy

CASES={};PREDS={};BASE={};AFFINE={};OLD={};FAMILIES={};LIB=None
CONFIGS=[(t,eta) for t in (32,48,64) for eta in (0,4,8)]
AFFINE_PARAMETERS=[-8,8,0,16,12,0,2,0]


def compile_kernel():
    output=HERE/'libmpc.so'
    subprocess.run(['g++','-O3','-std=c++17','-shared','-fPIC',str(HERE/'mpc_core.cpp'),'-o',str(output)],check=True,capture_output=True,text=True)
    return output


def load_kernel(path):
    lib=ctypes.CDLL(str(path))
    lib.mpc_choose.argtypes=[ctypes.c_int]*4+[ctypes.POINTER(ctypes.c_int)]+[ctypes.c_int]*2+[ctypes.POINTER(ctypes.c_int64)]
    lib.mpc_choose.restype=ctypes.c_int
    return lib


class MPCPolicy:
    def __init__(self,horizon,eta):self.horizon=horizon;self.eta=eta
    def __call__(self,x):
        forecasts=(ctypes.c_int*8)(*x.prediction_q4)
        return LIB.mpc_choose(x.phase,x.elapsed,x.queue[0],x.queue[1],forecasts,self.horizon,self.eta,None)


def reference(phase,elapsed,queue,pred,horizon,eta):
    rates=[list(pred[:2])]
    for head in range(1,4):rates.append([max(0,2*pred[2*head+d]-pred[2*(head-1)+d]) for d in (0,1)])
    costs=[]
    for length in range(15,46,2):
        q=[queue[0]*16,queue[1]*16];p=phase;stage=0;remaining=max(1,length-elapsed);cost=0
        for second in range(horizon):
            bucket=0 if second<8 else (1 if second<16 else (2 if second<32 else 3))
            for direction in (0,1):q[direction]=max(0,q[direction]+rates[bucket][direction]-(32 if stage==0 and int(p>=2)==direction else 0))
            cost+=sum(q);remaining-=1
            if remaining==0:
                if stage==0:stage=1;remaining=3
                elif stage==1:stage=2;remaining=1
                else:stage=0;remaining=15;p=(p+1)&3
        costs.append(cost+eta*max(q))
    return 15+2*int(np.argmin(costs)),costs


def kernel_check():
    rng=np.random.default_rng(2026120691);checks=0
    for horizon,eta in CONFIGS:
        for _ in range(24):
            phase=int(rng.integers(0,4));elapsed=int(rng.integers(0,45));q=rng.integers(0,256,2).tolist();pred=rng.integers(0,256,8).tolist()
            expected,costs=reference(phase,elapsed,q,pred,horizon,eta)
            out=(ctypes.c_int64*16)();forecast=(ctypes.c_int*8)(*pred)
            actual=LIB.mpc_choose(phase,elapsed,*q,forecast,horizon,eta,out)
            if actual!=expected or list(out)!=costs:raise AssertionError('C++ MPC differs from independent Python reference')
            checks+=16
    return {'passed':True,'candidate_costs_compared':checks,'states':len(CONFIGS)*24,
            'tie_break':'shortest absolute green budget','seed':2026120691}


def prepare(data,model_path,ids=None,limit=None):
    global CASES,PREDS,BASE,AFFINE,OLD,FAMILIES
    meta=json.loads((data/'validation_manifest.json').read_text())
    if meta['dataset_role']!='policy_validation':raise ValueError('Only policy_validation role is permitted')
    all_cases=load_control_traces(data/'validation_traces.txt')
    FAMILIES={int(v['id']):v['family'] for v in meta['case_details']}
    CASES={k:(rows[:limit].copy() if limit else rows) for k,rows in all_cases.items() if ids is None or k in ids}
    model=json.loads(model_path.read_text());v2=json.loads((HERE/'model_v2_reference.json').read_text())
    PREDS={};BASE={};AFFINE={};OLD={}
    for case,rows in CASES.items():
        q,r=sequence_predict(rows[:,:2],model)
        PREDS[case]=(q.transpose(0,2,1).reshape(len(rows),8),r)
        BASE[case]=run_scenario(rows,ai_enabled=False)['metrics']
        AFFINE[case]=run_scenario(rows,predictions=PREDS[case],ai_enabled=True,policy=Policy(AFFINE_PARAMETERS))['metrics']
        old,oldready=sequence_predict(rows[:,:2],v2)
        old=np.tile(old[:,:,0],(1,4))
        OLD[case]=run_scenario(rows,predictions=(old,oldready),ai_enabled=True,policy=Policy([-8,8,0,16,12,0,0,0]))['metrics']
    return meta


def aggregate(metrics):
    return {'queue_area':sum(m['queue_area'] for m in metrics.values()),'departures':sum(m['departures'] for m in metrics.values()),
            'maximum_queue':max(m['maxq'] for m in metrics.values()),'worst_case_area':max(m['queue_area'] for m in metrics.values()),
            'direction_areas':[sum(m[f'queue_area_{direction}'] for m in metrics.values()) for direction in ('ew','ns')]}


def evaluate(config):
    started=time.time();horizon,eta=config;policy=MPCPolicy(horizon,eta)
    metrics={case:run_scenario(rows,predictions=PREDS[case],ai_enabled=True,policy=policy)['metrics'] for case,rows in CASES.items()}
    result=aggregate(metrics);affine=aggregate(AFFINE);old=aggregate(OLD);pure=aggregate(BASE)
    case_ratios={case:metrics[case]['queue_area']/max(1,AFFINE[case]['queue_area']) for case in CASES}
    result.update(horizon=horizon,terminal_eta=eta,seconds=time.time()-started,
      improvement_vs_affine_percent=100*(affine['queue_area']-result['queue_area'])/affine['queue_area'],
      improvement_vs_v2_percent=100*(old['queue_area']-result['queue_area'])/old['queue_area'],
      improvement_vs_pure_percent=100*(pure['queue_area']-result['queue_area'])/pure['queue_area'],
      worst_case_area_ratio_vs_affine=max(case_ratios.values()),cases_worse_than_affine=sum(v>1 for v in case_ratios.values()),
      family_areas={family:sum(metrics[case]['queue_area'] for case in CASES if FAMILIES[case]==family) for family in sorted(set(FAMILIES[case] for case in CASES))},
      cases={case:{'family':FAMILIES[case],'mpc':metrics[case],'affine':AFFINE[case],'v2':OLD[case],'pure':BASE[case]} for case in CASES})
    result['material_and_no_case_or_peak_harm']=(result['improvement_vs_affine_percent']>=3 and max(case_ratios.values())<=1 and result['maximum_queue']<=affine['maximum_queue'])
    return result


def run_grid(workers):
    with cf.ProcessPoolExecutor(max_workers=min(9,workers),mp_context=mp.get_context('fork')) as pool:
        rows=list(pool.map(evaluate,CONFIGS))
    return sorted(rows,key=lambda row:row['queue_area'])


def main():
    global LIB
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--data',type=Path,default=V3/'data')
    parser.add_argument('--model',type=Path,default=HERE/'model_v3_reference.json')
    parser.add_argument('--workers',type=int,default=9)
    args=parser.parse_args();started=time.time();LIB=load_kernel(compile_kernel())
    check=kernel_check();print('KERNEL_CHECK '+json.dumps(check),flush=True)
    manifest=json.loads((args.data/'validation_manifest.json').read_text())
    first=[];seen=set()
    for detail in manifest['case_details']:
        if detail['family'] not in seen:first.append(int(detail['id']));seen.add(detail['family'])
        if len(first)==6:break
    prepare(args.data,args.model,set(first),300)
    quick={'cases':first,'seconds_per_case':300,'pure':aggregate(BASE),'v2':aggregate(OLD),'affine':aggregate(AFFINE),'candidates':run_grid(args.workers)}
    (HERE/'quick_debug_results.json').write_text(json.dumps(quick,indent=2)+'\n')
    print('QUICK_COMPLETE '+json.dumps({k:quick['candidates'][0][k] for k in ('horizon','terminal_eta','queue_area','improvement_vs_affine_percent','cases_worse_than_affine')}),flush=True)
    prepare(args.data,args.model)
    if len(CASES)!=36:raise ValueError('This bounded run is fixed to the36-case synthetic validation set')
    rows=run_grid(args.workers)
    result={'experiment':'Offline MPC strategy prototype, not FPGA deployment','fixed_model':str(args.model),
      'fixed_affine_parameters':AFFINE_PARAMETERS,'data':str(args.data),'role':'policy_validation','cases':len(CASES),
      'logical_seconds':sum(len(rows) for rows in CASES.values()),'read_final':False,'configurations':CONFIGS,
      'kernel_check':check,'pure':aggregate(BASE),'v2':aggregate(OLD),'affine':aggregate(AFFINE),'candidates':rows,
      'acceptance':'At least3% queue-area gain over affine, no case area harm, and no maximum-queue harm; descriptive engineering gate, not a statistical p-value',
      'eligible_for_rtl_discussion':[{'horizon':r['horizon'],'eta':r['terminal_eta']} for r in rows if r['material_and_no_case_or_peak_harm']],
      'no_rtl_or_model_modified':True,'seconds':time.time()-started}
    (HERE/'validation_results.json').write_text(json.dumps(result,indent=2)+'\n')
    print('FULL_COMPLETE '+json.dumps({key:rows[0][key] for key in ('horizon','terminal_eta','queue_area','improvement_vs_affine_percent','improvement_vs_v2_percent','maximum_queue','worst_case_area_ratio_vs_affine','cases_worse_than_affine')}),flush=True)
    print('RTL_DISCUSSION_GATE '+json.dumps(result['eligible_for_rtl_discussion']),flush=True)


if __name__=='__main__':main()
