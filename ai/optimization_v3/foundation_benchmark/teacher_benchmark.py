"""Independent-window Chronos2/3 validation benchmark and conditional teacher labels.

Reads only frozen V3 train/validation. Foundation models are offline teachers,
not FPGA models. Cross-learning is disabled so later overlapping windows cannot
leak information into an earlier anchor through shared batch attention.
"""
from __future__ import annotations
import gc, importlib, importlib.metadata, inspect, json, os, platform, time, traceback
from pathlib import Path
import sys
import numpy as np

ROOT = Path(__file__).resolve().parent
V3 = ROOT.parent
sys.path.insert(0, str(V3))
from model_math import generic_fixed_predict

HORIZONS = (8,16,32,64)
CONTEXT = 128
STRIDE = 32
MODEL_SPECS = (
    ('amazon/chronos-2','chronos.chronos2.pipeline','Chronos2Pipeline'),
    ('amazon/chronos-3-small','chronos.chronos3.pipeline','Chronos3Pipeline'),
)
SOURCES = {
    'official_repository':'https://github.com/amazon-science/chronos-forecasting',
    'official_readme':'https://raw.githubusercontent.com/amazon-science/chronos-forecasting/main/README.md',
    'chronos2_original_report':'https://arxiv.org/abs/2510.15821',
    'chronos2_extended_report':'https://arxiv.org/abs/2610.41956',
    'chronos3_release_readme_date':'2026-12-06',
    'chronos2_model_card':'https://huggingface.co/amazon/chronos-2',
    'chronos3_model_card':'https://huggingface.co/amazon/chronos-3-small',
}


def write_json(path: Path, value: dict) -> None:
    temp=path.with_suffix(path.suffix+'.tmp')
    temp.write_text(json.dumps(value,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    temp.replace(path)


def windows(split: str, stride: int=STRIDE, limit: int|None=None, seed: int=2026120699) -> dict:
    if split not in ('train','validation'):
        raise ValueError('Final holdout is intentionally unsupported')
    manifest=json.loads((V3/'data'/f'{split}_manifest.json').read_text(encoding='utf-8-sig'))
    expected='optimization_train' if split=='train' else 'policy_validation'
    if manifest['dataset_role']!=expected:raise ValueError('Unexpected split role')
    raw=np.loadtxt(V3/'data'/f'{split}_traces.txt',dtype=np.int64,ndmin=2)
    seconds=int(manifest['seconds_per_case']);active=seconds-int(manifest['drain_seconds'])
    contexts=[];future=[];case=[];direction=[];anchor=[];family=[]
    for k,meta in enumerate(manifest['case_details']):
        block=raw[k*seconds:(k+1)*seconds]
        if not np.all(block[:,0]==meta['id']) or meta.get('stress'):raise ValueError('Only complete main cases')
        values=block[:active,1:3]
        if np.any(values<0) or np.any(values>3):raise ValueError('Main-domain inputs required')
        for t in range(CONTEXT-1,active-max(HORIZONS),stride):
            for d in (0,1):
                contexts.append(values[t-CONTEXT+1:t+1,d]);future.append(values[t+1:t+65,d])
                case.append(meta['id']);direction.append(d);anchor.append(t);family.append(meta['family'])
    result={'context':np.asarray(contexts,dtype=np.float32),'future':np.asarray(future,dtype=np.float32),
            'case':np.asarray(case,dtype=np.int32),'direction':np.asarray(direction,dtype=np.int8),
            'anchor':np.asarray(anchor,dtype=np.int32),'family':np.asarray(family)}
    result['target']=np.stack([result['future'][:,:h].mean(1) for h in HORIZONS],axis=1)
    if limit is not None and len(result['context'])>limit:
        index=np.sort(np.random.default_rng(seed).choice(len(result['context']),limit,replace=False))
        result={key:value[index] for key,value in result.items()}
    return result


def metric(target: np.ndarray,prediction: np.ndarray,data: dict) -> dict:
    e=prediction.astype(np.float64)-target.astype(np.float64)
    maes=np.abs(e).mean(0);rmses=np.sqrt((e*e).mean(0))
    per_case={str(int(c)):float(np.abs(e[data['case']==c]).mean()) for c in np.unique(data['case'])}
    return {'mean_mae':float(maes.mean()),'mean_rmse':float(rmses.mean()),
            'by_horizon':{str(h):{'mae':float(a),'rmse':float(r)} for h,a,r in zip(HORIZONS,maes,rmses)},
            'per_family':{f:{'mean_mae':float(np.abs(e[data['family']==f]).mean()),
                            'mean_rmse':float(np.sqrt((e[data['family']==f]**2).mean()))} for f in np.unique(data['family'])},
            'per_case_mean_mae':per_case}


def q4_rate(value: np.ndarray) -> np.ndarray:
    return np.clip(np.floor(value*16+.5),0,255)/16


def horizon_mean(point_steps: np.ndarray) -> np.ndarray:
    return np.stack([point_steps[:,:h].mean(1) for h in HORIZONS],axis=1)


def point_methods(quantiles: np.ndarray,levels: np.ndarray) -> dict[str,np.ndarray]:
    # quantiles[N,Q,64]. Integral of Q(u) du, with endpoint-constant tails.
    median=quantiles[:,int(np.argmin(abs(levels-.5))),:]
    if abs(levels[int(np.argmin(abs(levels-.5)))]-.5)>1e-6:raise ValueError('No median quantile')
    def integral(q):
        x=np.r_[0.,levels,1.]
        y=np.concatenate([q[:,:1],q,q[:,-1:]],axis=1)
        return np.trapezoid(y,x=x,axis=1)
    raw_mean=integral(quantiles)
    nonnegative_mean=integral(np.maximum(quantiles,0))
    predictions={'marginal_median_time_mean_raw':horizon_mean(median),
                 'quantile_integral_time_mean_raw':horizon_mean(raw_mean),
                 'marginal_median_nonnegative':horizon_mean(np.maximum(median,0)),
                 'quantile_integral_nonnegative':horizon_mean(nonnegative_mean)}
    for name in ('marginal_median_nonnegative','quantile_integral_nonnegative'):
        predictions[name+'_q4']=q4_rate(predictions[name])
    return predictions


def predict_native(pipeline,data: dict,batch_size: int=64) -> tuple[np.ndarray,dict]:
    import torch
    start=time.perf_counter();all_forecasts=[]
    with torch.inference_mode():
        for i in range(0,len(data['context']),batch_size):
            # Each task has exactly one variate. Never group different anchors.
            x=torch.from_numpy(data['context'][i:i+batch_size,None,:])
            forecasts=pipeline.predict(x,prediction_length=64,batch_size=batch_size,context_length=128,cross_learning=False)
            values=np.stack([f.detach().float().cpu().numpy()[0] for f in forecasts])
            if values.shape!=(len(x),len(pipeline.quantiles),64):raise ValueError(f'Unexpected forecast shape {values.shape}')
            all_forecasts.append(values)
            if (i//batch_size)%8==0:print(f'PREDICTION_PROGRESS {i+len(x)}/{len(data["context"])}',flush=True)
    torch.cuda.synchronize()
    return np.concatenate(all_forecasts),{'inference_seconds':time.perf_counter()-start,'series':len(data['context']),
            'batch_size':batch_size,'context':128,'prediction_steps':64,'cross_learning':False,
            'input_shape':'[batch,1,128]; each item is an independent univariate task',
            'future_covariates':None,'same_anchor_multivariate_grouping':False}


def independence_probe(pipeline,data: dict,canonical_batch_size: int=64) -> dict:
    import torch
    with torch.inference_mode():
        kw=dict(prediction_length=64,context_length=128,cross_learning=False)
        one=pipeline.predict(torch.from_numpy(data['context'][:1,None,:]),batch_size=1,**kw)[0].float().cpu().numpy()
        two=data['context'][[0,2]]  # next anchor of the same direction overlaps earlier future
        if canonical_batch_size==1:
            # Canonical singleton execution never presents two anchors to a
            # forward pass. Test history/order independence in that same mode.
            pipeline.predict(torch.from_numpy(two[1:2,None,:]),batch_size=1,**kw)
            pair=pipeline.predict(torch.from_numpy(two[:1,None,:]),batch_size=1,**kw)[0].float().cpu().numpy()
            reverse=pipeline.predict(torch.from_numpy(two[:1,None,:]),batch_size=1,**kw)[0].float().cpu().numpy()
        else:
            pair=pipeline.predict(torch.from_numpy(two[:,None,:]),batch_size=2,**kw)[0].float().cpu().numpy()
            reverse=pipeline.predict(torch.from_numpy(two[::-1].copy()[:,None,:]),batch_size=2,**kw)[1].float().cpu().numpy()
    error=max(float(np.max(abs(one-pair))),float(np.max(abs(one-reverse))))
    passed=bool(np.allclose(one,pair,atol=1e-4,rtol=1e-4) and np.allclose(one,reverse,atol=1e-4,rtol=1e-4))
    if not passed:raise RuntimeError(f'Independent-task batch probe failed: maxdifference={error}')
    return {'passed':passed,'maximum_absolute_difference':error,'atol':1e-4,'rtol':1e-4,
            'canonical_batch_size':canonical_batch_size,
            'comparison':'repeated singleton after another independent anchor' if canonical_batch_size==1 else 'same prefix alone, in pair, and reversed pair; cross_learning=False'}


def model_metadata(model_id: str) -> dict:
    from huggingface_hub import HfApi
    try:
        info=HfApi().model_info(model_id)
        card=info.card_data.to_dict() if info.card_data is not None else {}
        return {'public':not info.private,'gated':info.gated,'license':card.get('license'),
                'model_card':f'https://huggingface.co/{model_id}'}
    except Exception:
        return {'model_card':f'https://huggingface.co/{model_id}','model_card_lookup_error':traceback.format_exc()}


def paired_case_interval(reference: dict,treatment: dict,data: dict) -> dict:
    rng=np.random.default_rng(2026120691)
    groups={f:np.unique(data['case'][data['family']==f]) for f in np.unique(data['family'])}
    values=[]
    for _ in range(2000):
        selected=np.concatenate([rng.choice(cases,len(cases),replace=True) for cases in groups.values()])
        ref=np.mean([reference['per_case_mean_mae'][str(int(c))] for c in selected])
        trt=np.mean([treatment['per_case_mean_mae'][str(int(c))] for c in selected])
        values.append(100*(ref-trt)/ref)
    return {'percent_mae_improvement_ci95':np.quantile(values,[.025,.975]).tolist(),
            'repetitions':2000,'seed':2026120691,'unit':'complete paired case, family-stratified'}


def main() -> None:
    import torch
    torch.set_num_threads(4)
    started=time.perf_counter()
    results_dir=ROOT/'results';results_dir.mkdir(exist_ok=True)
    data=windows('validation')
    if len(data['context'])!=3240:raise ValueError(f'Expected3240validation prefixes, got{len(data["context"])}')
    np.savez_compressed(results_dir/'validation_windows.npz',**data)
    training=json.loads((V3/'model_training/training_results.json').read_text(encoding='utf-8-sig'))
    best=min(training['candidates'],key=lambda c:c['validation_q4']['mean_mae'])['name']
    selected='n16_h32_mae_s47_qat'
    baselines={};baseline_predictions={}
    for name in dict.fromkeys([best,selected]):
        p=json.loads((V3/'model_training/candidates'/name/'model.json').read_text())
        inputs=int(p['contract']['inputs'])
        real,q4,_=generic_fixed_predict(data['context'][:,-inputs:],p)
        key='mlp_'+name
        baseline_predictions[key]=q4/16.0;baselines[key]=metric(data['target'],q4/16.0,data)
        baselines[key]['kind']='trained student fixed12bit Q4 output'
        baselines[key]['inputs']=inputs
    for key,point in [('persistence',data['context'][:,-1]),('moving_average8',data['context'][:,-8:].mean(1))]:
        prediction=np.repeat(point[:,None],4,axis=1)
        baseline_predictions[key]=prediction;baselines[key]=metric(data['target'],prediction,data)
    np.savez_compressed(results_dir/'baseline_predictions.npz',**baseline_predictions)
    reference_key='mlp_'+best
    environment=json.loads((ROOT/'environment_probe.json').read_text()) if (ROOT/'environment_probe.json').exists() else {}
    report={'complete':False,'environment':environment,'sources':SOURCES,
            'download_endpoint':os.environ.get('HF_ENDPOINT','https://huggingface.co'),
            'benchmark':{'split':'V3 policy validation only','cases':36,'series':3240,'context':128,'stride':32,
                         'anchors':'127..1555 at stride32; future64 lies wholly before drain',
                         'directions':'independent univariate tasks; EW and NS evaluated on identical anchors',
                         'horizon_labels':list(HORIZONS),'cross_learning':False,'future_covariates':False,
                         'final_holdout_read':False},
            'baseline_models':baselines,'best_forecast_student':best,'control_selected_student':selected,
            'teachers':{},'distillation_gate':{'minimum_relative_mae_improvement_percent':5.0,
                         'paired_case_ci95_lower_above_zero_required':True,'maximum_training_labels':16000,
                         'note':'Frozen before teacher scoring; compare Q4 output against best forecast student on same prefixes.'}}
    write_json(results_dir/'teacher_benchmark.json',report)
    eligible=[]
    for model_id,module,cls_name in MODEL_SPECS:
        short=model_id.split('/')[-1]
        t0=time.perf_counter()
        try:
            cls=getattr(importlib.import_module(module),cls_name)
            pipeline=cls.from_pretrained(model_id,device_map='cuda')
            metadata=model_metadata(model_id)
            metadata.update({'class':cls_name,'parameter_count':sum(p.numel() for p in pipeline.model.parameters()),
                             'parameter_dtype':str(next(pipeline.model.parameters()).dtype),
                             'predict_signature':str(inspect.signature(cls.predict)),
                             'native_quantile_levels':list(pipeline.quantiles),
                             'load_seconds':time.perf_counter()-t0,
                             'official_mean_slot':'median (q0.5), verified in official predict_quantiles source; not arithmetic expectation'})
            canonical_batch=1 if cls_name=='Chronos3Pipeline' else 64
            metadata['canonical_execution']='singleton forwards for Chronos3 to avoid batch-dependent floating-point/rounding effects; cross_learning disabled for both'
            metadata['batch_isolation_probe']=independence_probe(pipeline,data,canonical_batch)
            torch.cuda.reset_peak_memory_stats()
            quantiles,timing=predict_native(pipeline,data,batch_size=canonical_batch)
            levels=np.asarray(pipeline.quantiles,dtype=np.float64)
            methods=point_methods(quantiles,levels)
            scores={name:metric(data['target'],prediction,data) for name,prediction in methods.items()}
            for name in ('marginal_median_nonnegative_q4','quantile_integral_nonnegative_q4'):
                score=scores[name]
                gain=100*(baselines[reference_key]['mean_mae']-score['mean_mae'])/baselines[reference_key]['mean_mae']
                interval=paired_case_interval(baselines[reference_key],score,data)
                score.update(relative_mae_improvement_over_best_student_percent=gain,paired_interval=interval)
                eligible.append({'model_id':model_id,'module':module,'class':cls_name,'method':name,
                                 'mae':score['mean_mae'],'gain':gain,
                                 'ci_lower':interval['percent_mae_improvement_ci95'][0]})
            archive={'native_quantiles':quantiles,'native_quantile_levels':levels,**methods}
            np.savez_compressed(results_dir/(short+'_predictions.npz'),**archive)
            report['teachers'][model_id]={'ran':True,'metadata':metadata,'timing':timing,'metrics':scores,
              'point_mean_definition':'trapezoidal integral of native marginal quantiles over probability, constant extension on [0,qmin] and [qmax,1], then time-average first8/16/32/64steps',
              'median_definition':'native stepwise q0.5 then time-average; not the median of the future-time mean',
              'quantile_crossing_fraction':float(np.mean(np.diff(quantiles,axis=1)<0)),
              'peak_gpu_allocated_bytes':torch.cuda.max_memory_allocated(),'seconds_total':time.perf_counter()-t0}
            print('TEACHER_RESULT '+json.dumps({'model':model_id,'scores':{k:v['mean_mae'] for k,v in scores.items()}}),flush=True)
            del pipeline,quantiles;gc.collect();torch.cuda.empty_cache()
        except Exception:
            report['teachers'][model_id]={'ran':False,'seconds':time.perf_counter()-t0,'error':traceback.format_exc()}
            print('TEACHER_FAILED '+json.dumps(report['teachers'][model_id]),flush=True)
            gc.collect();torch.cuda.empty_cache()
        write_json(results_dir/'teacher_benchmark.json',report)
    winner=min(eligible,key=lambda row:row['mae']) if eligible else None
    report['distillation_decision']={'teacher_candidate':winner,'labels_generated':False,
       'reason':'No successful teacher' if winner is None else 'Teacher must exceed5%relativeMAE and positive paired95%lower bound against forecast-best student.'}
    if winner and winner['gain']>=5 and winner['ci_lower']>0:
        print('DISTILLATION_GATE_PASSED '+json.dumps(winner),flush=True)
        teacher_data=windows('train',stride=1,limit=16000,seed=2026120699)
        cls=getattr(importlib.import_module(winner['module']),winner['class'])
        pipeline=cls.from_pretrained(winner['model_id'],device_map='cuda')
        native,timing=predict_native(pipeline,teacher_data,batch_size=1 if winner['class']=='Chronos3Pipeline' else 64)
        method=point_methods(native,np.asarray(pipeline.quantiles))[winner['method']]
        np.savez_compressed(results_dir/'teacher_train_labels.npz',**teacher_data,teacher=method)
        report['distillation_decision'].update(labels_generated=True,training_label_count=len(method),
                    reason='Forecast threshold and paired-case interval satisfied; training labels only, no distilled student trained here.',timing=timing)
        del pipeline;torch.cuda.empty_cache()
    elif winner:
        report['distillation_decision']['reason']='No teacher meets the frozen5%improvement plus positive paired95%lower-bound gate; no distillation labels generated.'
    report.update(complete=True,elapsed_seconds=time.perf_counter()-started,final_holdout_read=False)
    write_json(results_dir/'teacher_benchmark.json',report)
    print('FOUNDATION_BENCHMARK_COMPLETE '+json.dumps(report['distillation_decision']),flush=True)


if __name__=='__main__':main()
