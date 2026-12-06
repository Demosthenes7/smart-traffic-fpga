"""CPU-only causal fusion search; closed-loop queue loss selects small rules.

Reads only frozen public_mixed training/validation and frozen V3 forecast caches.
No architecture/weights/RTL/final data are modified or read for selection.
"""
from __future__ import annotations
import concurrent.futures as cf
import argparse
import ctypes
import json
import multiprocessing as mp
from pathlib import Path
import subprocess
import sys
import time
import numpy as np

HERE=Path(__file__).resolve().parent
V3=Path('/root/autodl-tmp/traffic_smart_v3_capacity_20261206')
sys.path.insert(0,str(V3))
from event_sim import load_control_traces,run_scenario

CASES={};EXPERTS={};READY={};SCORES={};BIAS={};FAMILIES={};BASE={};LIB=None
SOURCE=V3/'public_training/candidates/n128_h256_mae_s101'
DATA=V3/'public_mixed'
OUT=HERE
WITHOUT_NN=False
WORKERS=24
COMMON_COLD=128


def configurations():
    result=[]
    for nn in range(5):
        for current in range(5-nn):result.append({'kind':'fixed','weights':[nn,current,4-nn-current]})
    for background in (1,2):
        for short in (0,2,4):
            for long in (0,2,4):
                if short!=long:result.append({'kind':'horizon_blend','background':background,'short':short,'long':long})
    for shift in (3,4,5):
        for grouping in ('head','direction','joint'):
            for margin in (0,1,2):result.append({'kind':'online_select','shift':shift,'grouping':grouping,'nn_margin_q4':margin})
        for nn in (1,2,3):result.append({'kind':'online_blend','shift':shift,'nn_weight':nn})
        for gain in (1,2):
            for nn in (2,4):result.append({'kind':'bias_calibration','shift':shift,'gain_half_units':gain,'nn_weight':nn})
    for mode in ('rising','falling','both'):
        for threshold in (4,8,16):
            for nn in (0,2):
                for heads in ('short','all'):result.append({'kind':'platoon_gate','mode':mode,'threshold_q4':threshold,'trigger_nn_weight':nn,'heads':heads})
    for kind in ('median','min','max'):result.append({'kind':kind})
    for threshold in (4,16,64):
        for inverse in (False,True):result.append({'kind':'queue_gate','threshold':threshold,'inverse':inverse})
    for background in (1,2):
        for inverse in (False,True):result.append({'kind':'phase_gate','background':background,'inverse':inverse})
    result.append({'kind':'fixed','weights':[4,0,0],'consistent':True})
    result.append({'kind':'median','consistent':True})
    for i,c in enumerate(result):c['id']=i
    return result


def setup_kernel():
    output=OUT/'libpolicy.so'
    subprocess.run(['g++','-O3','-std=c++17','-shared','-fPIC',str(HERE/'policy_kernel.cpp'),str(V3/'mpc_experiment/mpc_core.cpp'),'-o',str(output)],check=True,capture_output=True)
    lib=ctypes.CDLL(str(output))
    lib.mpc_choose.argtypes=[ctypes.c_int]*4+[ctypes.POINTER(ctypes.c_int)]+[ctypes.c_int]*2+[ctypes.POINTER(ctypes.c_int64)]
    lib.mpc_choose.restype=ctypes.c_int
    lib.causal_errors.argtypes=[ctypes.c_int,ctypes.c_void_p,ctypes.c_void_p,ctypes.c_void_p,ctypes.c_int,ctypes.c_void_p,ctypes.c_void_p]
    return lib


def online_arrays(flows,experts,ready,shift):
    flows=np.ascontiguousarray(flows,dtype=np.int32);experts=np.ascontiguousarray(experts,dtype=np.uint8);ready=np.ascontiguousarray(ready,dtype=np.uint8)
    scores=np.empty_like(experts,dtype=np.uint16);bias=np.empty((len(flows),4,2),dtype=np.int16)
    LIB.causal_errors(len(flows),flows.ctypes.data,experts.ctypes.data,ready.ctypes.data,shift,scores.ctypes.data,bias.ctypes.data)
    return scores,bias


def prepare(split):
    global CASES,EXPERTS,READY,SCORES,BIAS,FAMILIES
    data=DATA;manifest=json.loads((data/f'{split}_manifest.json').read_text())
    assert manifest['dataset_role']==('optimization_train' if split=='train' else 'policy_validation')
    CASES=load_control_traces(data/f'{split}_traces.txt')
    FAMILIES={int(d['id']):d['family'] for d in manifest['case_details']}
    EXPERTS={};READY={};SCORES={};BIAS={}
    with np.load(SOURCE/f'forecast_{split}.npz') as cache:
        for case,rows in CASES.items():
            assert rows[:,:2].max()<=15
            nn=cache[f'case_{case}'].astype(np.int16);ready=cache[f'ready_{case}'].astype(np.uint8);ready[:COMMON_COLD-1]=0
            current=np.repeat((rows[:,:2]*16)[:,None,:],4,axis=1)
            sums=np.vstack([np.zeros((1,2),dtype=np.int64),rows[:,:2].cumsum(0)])
            mean=np.zeros((len(rows),2),dtype=np.int64);mean[7:]=(sums[8:]-sums[:-8])*2
            mean=np.repeat(mean[:,None,:],4,axis=1)
            # Cache order is[T,direction,head]; expert order here[T,E,H,D].
            experts=np.stack([nn.transpose(0,2,1),current,mean],axis=1).astype(np.uint8)
            if WITHOUT_NN:experts[:,0]=experts[:,1]
            EXPERTS[case]=experts;READY[case]=ready
            for shift in (3,4,5):SCORES[shift,case],BIAS[shift,case]=online_arrays(rows[:,:2],experts,ready,shift)
    return manifest


def fused(configuration,case):
    e=EXPERTS[case].astype(np.int32);nn=e[:,0];kind=configuration['kind']
    if kind=='fixed':out=(e*np.array(configuration['weights'])[None,:,None,None]).sum(1);out=(out+2)>>2
    elif kind=='horizon_blend':
        w=np.array([configuration['short']]*2+[configuration['long']]*2)[None,:,None]
        out=(nn*w+e[:,configuration['background']]*(4-w)+2)>>2
    elif kind=='online_select':
        score=SCORES[configuration['shift'],case].astype(np.int32);score[:,0]-=configuration['nn_margin_q4']*16
        grouping=configuration['grouping']
        if grouping=='head':which=score.argmin(1)
        elif grouping=='direction':which=np.repeat(score[:,:,:3,:].sum(2).argmin(1)[:,None,:],4,axis=1)
        else:which=np.repeat(score[:,:,:3,:].sum((2,3)).argmin(1)[:,None,None],8,axis=1).reshape(-1,4,2)
        out=np.take_along_axis(e,which[:,None,:,:],axis=1)[:,0]
    elif kind=='online_blend':
        score=SCORES[configuration['shift'],case][:,1:].astype(np.int32)
        best=score.argmin(1);background=np.take_along_axis(e[:,1:],best[:,None,:,:],axis=1)[:,0]
        w=configuration['nn_weight'];out=(w*nn+(4-w)*background+2)>>2
    elif kind=='bias_calibration':
        bias=BIAS[configuration['shift'],case].astype(np.int32)
        correction=(bias*configuration['gain_half_units']+16)>>5
        calibrated=np.clip(nn+correction,0,255);w=configuration['nn_weight']
        out=(calibrated*w+e[:,2]*(4-w)+2)>>2
    elif kind=='platoon_gate':
        delta=e[:,1,0]-e[:,2,0];threshold=configuration['threshold_q4']
        mode=configuration['mode'];trigger=(delta>=threshold) if mode=='rising' else ((delta<=-threshold) if mode=='falling' else (np.abs(delta)>=threshold))
        mixed=(nn*configuration['trigger_nn_weight']+e[:,1]*(4-configuration['trigger_nn_weight'])+2)>>2
        mask=np.repeat(trigger[:,None,:],4,axis=1)
        if configuration['heads']=='short':mask[:,2:]=False
        out=np.where(mask,mixed,nn)
    elif kind=='median':out=np.median(e,axis=1).astype(np.int32)
    elif kind=='min':out=e.min(1)
    elif kind=='max':out=e.max(1)
    else:out=nn # Queue/phase gates select a second stream inside the callback.
    out=np.clip(out,0,255)
    if configuration.get('consistent'):
        for h in range(1,4):out[:,h]=np.maximum(out[:,h],(out[:,h-1]+1)>>1)
    return out.reshape(-1,8).astype(np.uint8)


class Planner:
    def __init__(self,configuration):self.configuration=configuration
    def __call__(self,x):
        if x.queue[0]>=224 and x.queue[1]>=224:return 45
        values=list(x.prediction_q4[:8]);kind=self.configuration['kind']
        if kind=='queue_gate':
            for direction in (0,1):
                choose_nn=(x.queue[direction]>=self.configuration['threshold'])!=self.configuration['inverse']
                if not choose_nn:
                    for h in range(4):values[2*h+direction]=x.prediction_q4[8+2*h+direction]
        elif kind=='phase_gate':
            choose_nn=((x.phase&1)==0)!=self.configuration['inverse']
            if not choose_nn:values=list(x.prediction_q4[8:16])
        forecast=(ctypes.c_int*8)(*values)
        return LIB.mpc_choose(x.phase,x.elapsed,*x.queue,forecast,32,8,None)


def evaluate(configuration):
    started=time.time();areas={};peaks={};departures=0;directions=[0,0]
    for case,rows in CASES.items():
        q=fused(configuration,case)
        if configuration['kind'] in ('queue_gate','phase_gate'):
            source=configuration.get('background',2)
            q=np.column_stack([q,EXPERTS[case][:,source].reshape(-1,8)])
        metrics=run_scenario(rows,predictions=(q,READY[case]),ai_enabled=True,policy=Planner(configuration))['metrics']
        areas[case]=metrics['queue_area'];peaks[case]=metrics['maxq'];departures+=metrics['departures']
        directions[0]+=metrics['queue_area_ew'];directions[1]+=metrics['queue_area_ns']
    families={family:sum(areas[k] for k in areas if FAMILIES[k]==family) for family in sorted(set(FAMILIES.values()))}
    return {'configuration':configuration,'area':sum(areas.values()),'maximum_queue':max(peaks.values()),'departures':departures,
        'family_areas':families,'direction_areas':directions,'case_areas':areas,'case_peaks':peaks,'seconds':time.time()-started}


def run(configs):
    with cf.ProcessPoolExecutor(max_workers=min(WORKERS,len(configs)),mp_context=mp.get_context('fork')) as pool:
        results=[]
        for i,result in enumerate(pool.map(evaluate,configs,chunksize=1)):
            results.append(result)
            if (i+1)%20==0:print('SCORED',i+1,'BEST',min(r['area'] for r in results),flush=True)
    return sorted(results,key=lambda r:(r['area'],r['maximum_queue']))


def causality_check():
    case=next(iter(CASES));flows=CASES[case][:,:2].copy();experts=EXPERTS[case].copy();ready=READY[case].copy()
    cut=700;rng=np.random.default_rng(2026120677)
    flows[cut:]=rng.integers(0,16,flows[cut:].shape);experts[cut:]=rng.integers(0,256,experts[cut:].shape)
    comparisons=0
    for shift in (3,4,5):
        score,bias=online_arrays(flows,experts,ready,shift)
        assert np.array_equal(score[:cut],SCORES[shift,case][:cut])
        assert np.array_equal(bias[:cut],BIAS[shift,case][:cut]);comparisons+=score[:cut].size+bias[:cut].size
    return {'passed':True,'future_mutation_starts_at':cut,'unchanged_prefix_values':comparisons,
        'truth_window':'At t, origin=t-h; target=sum(flow[origin+1:t+1]); issue must have common-ready qualification'}


def main():
    global LIB,SOURCE,DATA,OUT,WITHOUT_NN,WORKERS,COMMON_COLD
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cache',type=Path,default=SOURCE);parser.add_argument('--data',type=Path,default=DATA)
    parser.add_argument('--output',type=Path,default=HERE);parser.add_argument('--without-nn',action='store_true')
    parser.add_argument('--workers',type=int,default=24);parser.add_argument('--configuration-file',type=Path)
    parser.add_argument('--validation-only',action='store_true',help='Reuse already frozen rules; do not search or tune them again')
    args=parser.parse_args();SOURCE=args.cache;DATA=args.data;OUT=args.output;WITHOUT_NN=args.without_nn;WORKERS=args.workers
    OUT.mkdir(parents=True,exist_ok=True)
    if (SOURCE/'model.json').exists():
        model=json.loads((SOURCE/'model.json').read_text());COMMON_COLD=max(128,int(model.get('contract',{}).get('inputs',len(model['w1'][0]))))
    started=time.time();LIB=setup_kernel();configs=configurations()
    if args.configuration_file:
        supplied=json.loads(args.configuration_file.read_text());configs=supplied['configs'] if isinstance(supplied,dict) else supplied
    (OUT/'frozen_configurations.json').write_text(json.dumps({'configs':configs,'mpc':[32,8],'uses_final':False,
      'selection_objective':'closed-loop train queue area, not forecast MAE','model':str(SOURCE)},indent=2))
    if args.validation_only:
        assert args.configuration_file,'Validation-only requires a previously frozen explicit rule file'
        prepare('validation');audit=causality_check();validation=run(configs);baselines={}
        for row in validation:
            c=row['configuration']
            if c['kind']=='fixed' and max(c['weights'])==4 and not c.get('consistent'):
                labels=['current_duplicate' if WITHOUT_NN else 'nn','current','ma8'];baselines[labels[c['weights'].index(4)]]=row
        for row in validation:row['improvement_percent']={name:100*(base['area']-row['area'])/base['area'] for name,base in baselines.items()}
        result={'source':'Fixed-rule reuse on validation only; no new rule tuning','model':str(SOURCE),'data':str(DATA),'mpc':[32,8],
                'qualification':f'common{COMMON_COLD}-window ready','nn_forecast_numbers_used':not WITHOUT_NN,
                'frozen_rules':str(args.configuration_file),'config_count':len(configs),'cases':len(CASES),
                'causality_check':audit,'baselines':baselines,'results':validation,'read_final':False,'model_or_rtl_changed':False,
                'seconds':time.time()-started}
        (OUT/'validation_results.json').write_text(json.dumps(result,indent=2))
        print('FIXED_RULE_REUSE_COMPLETE',json.dumps({k:validation[0][k] for k in ['configuration','area','maximum_queue','improvement_percent']}),flush=True)
        return
    prepare('train');audit=causality_check();print('CAUSALITY_CHECK',json.dumps(audit),flush=True)
    train=run(configs);(OUT/'training_results.json').write_text(json.dumps({'stage':'train','cases':len(CASES),'causality':audit,'results':train},indent=2))
    # Fixed finalist rule: best20 by training cost, best per template kind, and
    # three pure expert references. No validation observation chooses finalists.
    finalists={r['configuration']['id']:r['configuration'] for r in train[:20]}
    for kind in {c['kind'] for c in configs}:
        row=next(r for r in train if r['configuration']['kind']==kind);finalists[row['configuration']['id']]=row['configuration']
    for c in configs:
        if c['kind']=='fixed' and max(c['weights'])==4 and not c.get('consistent'):finalists[c['id']]=c
    (OUT/'frozen_validation_finalists.json').write_text(json.dumps({'chosen_using':'train only','configs':list(finalists.values())},indent=2))
    prepare('validation');validation=run(list(finalists.values()))
    baselines={}
    for row in validation:
        c=row['configuration']
        if c['kind']=='fixed' and max(c['weights'])==4 and not c.get('consistent'):
            labels=['current_duplicate' if WITHOUT_NN else 'nn','current','ma8']
            baselines[labels[c['weights'].index(4)]]=row
    for row in validation:
        row['improvement_percent']={name:100*(base['area']-row['area'])/base['area'] for name,base in baselines.items()}
    result={'source':'CPU offline causal forecast fusion prototype, not FPGA deployment','model':str(SOURCE),'mpc':[32,8],
      'qualification':f'All experts use common{COMMON_COLD}-window ready, including online issued forecasts',
      'nn_forecast_numbers_used':not WITHOUT_NN,
      'no_nn_control_protocol':'NN slot replaced by current BEFORE every causal error/calibration/gate computation' if WITHOUT_NN else None,
      'data':str(DATA),'train_candidates':len(configs),'validation_finalists':len(finalists),'cases':len(CASES),'family_count':len(set(FAMILIES.values())),
      'causality_check':audit,'baselines':baselines,'results':validation,'read_final':False,'model_or_rtl_changed':False,
      'seconds':time.time()-started}
    (OUT/'validation_results.json').write_text(json.dumps(result,indent=2))
    print('POLICY_RESEARCH_COMPLETE',json.dumps({k:validation[0][k] for k in ['configuration','area','maximum_queue','improvement_percent']}),flush=True)


if __name__=='__main__':main()
