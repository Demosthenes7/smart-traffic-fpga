"""Post-freeze prediction and quantization audit of ONE deployed V3 model.

8/10/12-bit sensitivity is evaluated on mixed validation only, never used to
select a new precision. Final prediction audits exclude all artificial drain.
No weights, controller, selected candidate or previous source file is changed.
"""
from __future__ import annotations
import argparse,json,sys,time
from pathlib import Path
import numpy as np

ROOT=Path(__file__).resolve().parent
HORIZONS=(8,16,32,64)


def read_windows(trace_path:Path,manifest_path:Path,only_main:bool=False) -> tuple[dict,dict]:
    manifest=json.loads(manifest_path.read_text(encoding='utf-8-sig'))
    raw=np.loadtxt(trace_path,dtype=np.int64,ndmin=2)
    if raw.ndim!=2 or raw.shape[1]!=5:raise ValueError('Expected five-column traffic data')
    x=[];target=[];cases=[];directions=[];anchors=[];groups=[];details=[]
    offset=0
    for detail in manifest['case_details']:
        seconds=int(manifest['seconds_per_case']);block=raw[offset:offset+seconds];offset+=seconds
        if len(block)!=seconds or not np.all(block[:,0]==detail['id']):raise ValueError('Case ordering or length differs')
        if only_main and detail.get('stress'):continue
        public=manifest['dataset_role']=='frozen_external_public_test'
        active=int(detail.get('original_seconds',manifest.get('original_seconds_per_case',0))) if public else seconds-int(manifest['drain_seconds'])
        if active<=128+64:raise ValueError('Active segment too short')
        values=block[:active,1:3]
        if np.any(values<0) or np.any(values>15):raise ValueError('Audit windows require valid0..15 predictor inputs')
        ts=np.arange(127,active-64,dtype=np.int64)
        group=detail.get('source_group',detail['family'])
        for direction in (0,1):
            series=values[:,direction]
            x.append(np.lib.stride_tricks.sliding_window_view(series,128)[ts-127])
            prefix=np.r_[np.zeros(1,dtype=np.int64),series.cumsum(dtype=np.int64)]
            target.append(np.stack([(prefix[ts+1+h]-prefix[ts+1])/float(h) for h in HORIZONS],axis=1))
            cases.extend([int(detail['id'])]*len(ts));directions.extend([direction]*len(ts))
            anchors.extend(ts.tolist());groups.extend([group]*len(ts))
        details.append({'id':int(detail['id']),'group':group,'active_seconds':active,'windows_per_direction':len(ts)})
    if offset!=len(raw):raise ValueError('Unmapped input rows')
    data={'context':np.concatenate(x).astype(np.uint8),'target':np.concatenate(target).astype(np.float64),
          'case':np.asarray(cases,dtype=np.int32),'direction':np.asarray(directions,dtype=np.int8),
          'anchor':np.asarray(anchors,dtype=np.int32),'group':np.asarray(groups)}
    info={'dataset_role':manifest['dataset_role'],'input':str(trace_path),'manifest':str(manifest_path),
          'cases':len(details),'windows':len(data['target']),'details':details,'heads':list(HORIZONS),
          'history':128,'artificial_drain_excluded':True,'windows_cross_cases':False,
          'source_scope':'final frozen prediction audit' if manifest['dataset_role']!='policy_validation' else 'validation-only software precision sensitivity'}
    return data,info


def cpu_fixed(x:np.ndarray,p:dict,bits:int,frac:int) -> tuple[np.ndarray,np.ndarray]:
    scale=1<<frac;maximum=(1<<bits)-1
    w1,b1,w2,b2=[np.clip(np.floor(np.asarray(p[k],dtype=np.float64)*scale+.5),-(1<<(bits-1)),(1<<(bits-1))-1).astype(np.int64) for k in ('w1','b1','w2','b2')]
    a=np.clip(np.floor(np.asarray(x,dtype=np.float64)*scale/4+.5),0,maximum).astype(np.int64)
    h=np.clip((a@w1.T+b1*scale+scale//2)>>frac,0,maximum)
    out=np.clip((h@w2.T+b2*scale+scale//2)>>frac,0,maximum)
    real=out.astype(np.float64)*4/scale
    interface=np.clip(np.floor(real*16+.5),0,255)/16
    return real,interface


def gpu_parameters(torch,p:dict,bits:int,frac:int,device:str):
    scale=1<<frac
    return tuple(torch.as_tensor(np.clip(np.floor(np.asarray(p[k],dtype=np.float64)*scale+.5),-(1<<(bits-1)),(1<<(bits-1))-1),dtype=torch.float64,device=device) for k in ('w1','b1','w2','b2'))


def gpu_fixed(torch,x,params,bits:int,frac:int):
    scale=1<<frac;maximum=(1<<bits)-1;w1,b1,w2,b2=params
    a=torch.floor(x.to(torch.float64)*scale/4+.5).clamp(0,maximum)
    h=torch.floor((a@w1.T+b1*scale+scale/2)/scale).clamp(0,maximum)
    out=torch.floor((h@w2.T+b2*scale+scale/2)/scale).clamp(0,maximum)
    real=out*4/scale
    return real,torch.floor(real*16+.5).clamp(0,255)/16


def audit_arithmetic(torch,p:dict,device:str) -> dict:
    rng=np.random.default_rng(20261206123)
    n=len(p['w1'][0]);x=np.vstack((rng.integers(0,16,(64,n)),np.zeros((1,n)),np.full((1,n),3),np.full((1,n),15)))
    for bits,frac in ((8,4),(10,6),(12,8)):
        expected=cpu_fixed(x,p,bits,frac)
        with torch.inference_mode():got=gpu_fixed(torch,torch.as_tensor(x,device=device),gpu_parameters(torch,p,bits,frac,device),bits,frac)
        if any(not np.array_equal(e,g.cpu().numpy()) for e,g in zip(expected,got)):
            raise AssertionError(f'CPU/GPU integer reference mismatch at{bits}bits')
    return {'passed':True,'precisions':[[8,4],[10,6],[12,8]],'windows_per_precision':len(x),
            'physical_outputs_and_q4_interfaces_exactly_equal':True,'cpu':'int64','gpu':'FP64 exact integer sums, all below2^53'}


def predict(torch,data:dict,p:dict,device:str,batch:int,precisions:tuple) -> dict:
    x=data['context'];result={'float':np.empty((len(x),4),np.float64)}
    floating=[torch.as_tensor(np.asarray(p[k]),dtype=torch.float64,device=device) for k in ('w1','b1','w2','b2')]
    quantized={bits:gpu_parameters(torch,p,bits,frac,device) for bits,frac in precisions}
    for bits,_ in precisions:
        result[f'fixed{bits}_real']=np.empty((len(x),4),np.float64)
        result[f'fixed{bits}_q4']=np.empty((len(x),4),np.float64)
    with torch.inference_mode():
        for start in range(0,len(x),batch):
            raw=torch.as_tensor(x[start:start+batch],device=device).to(torch.float64)
            w1,b1,w2,b2=floating
            hidden=torch.relu((raw/4)@w1.T+b1)
            result['float'][start:start+len(raw)]=(torch.clamp(hidden@w2.T+b2,0,3.999)*4).cpu().numpy()
            for bits,frac in precisions:
                real,q4=gpu_fixed(torch,raw,quantized[bits],bits,frac)
                result[f'fixed{bits}_real'][start:start+len(raw)]=real.cpu().numpy()
                result[f'fixed{bits}_q4'][start:start+len(raw)]=q4.cpu().numpy()
    result['current']=np.repeat(x[:,-1,None].astype(np.float64),4,axis=1)
    result['ma8']=np.repeat(x[:,-8:].mean(1)[:,None],4,axis=1)
    return result


def score(y:np.ndarray,p:np.ndarray) -> dict:
    e=p-y;mae=np.abs(e).mean(0);rmse=np.sqrt((e*e).mean(0))
    return {'mae':float(np.abs(e).mean()),'rmse_pooled':float(np.sqrt((e*e).mean())),
            'mean_horizon_rmse':float(rmse.mean()),'mean_target':float(y.mean()),'mean_prediction':float(p.mean()),'mean_bias':float(e.mean()),
            'by_horizon':{str(h):{'mae':float(a),'rmse':float(r),'mean_target':float(y[:,i].mean()),
                                  'mean_prediction':float(p[:,i].mean()),'mean_bias':float(e[:,i].mean())}
                          for i,(h,a,r) in enumerate(zip(HORIZONS,mae,rmse))}}


def deviation(floating:np.ndarray,fixed:np.ndarray) -> dict:
    error=fixed-floating
    return {'mean_absolute':float(abs(error).mean()),'maximum_absolute':float(abs(error).max()),
            'rmse':float(np.sqrt((error*error).mean())),'mean_signed':float(error.mean()),
            'by_horizon':{str(h):{'mean_absolute':float(abs(error[:,i]).mean()),'maximum_absolute':float(abs(error[:,i]).max()),
                                  'rmse':float(np.sqrt((error[:,i]**2).mean())),'mean_signed':float(error[:,i].mean())}
                          for i,h in enumerate(HORIZONS)}}


def dataset_audit(torch,data:dict,info:dict,p:dict,old:dict,device:str,batch:int,output:Path,precisions:tuple,old8:bool) -> dict:
    started=time.perf_counter();predictions=predict(torch,data,p,device,batch,precisions)
    summary={'data':info,'metrics':{name:score(data['target'],values) for name,values in predictions.items()},
             'quantization_deviation':{name:deviation(predictions['float'],values) for name,values in predictions.items() if name.startswith('fixed')},
             'groups':{group:{'windows':int((data['group']==group).sum()),
                      'metrics':{name:score(data['target'][data['group']==group],values[data['group']==group]) for name,values in predictions.items()}}
                      for group in np.unique(data['group'])}}
    if old8:
        # Only the old model's native8-second head is compared, never tiled.
        old_prediction=np.empty(len(data['target']),np.float64)
        params=gpu_parameters(torch,old,12,8,device)
        with torch.inference_mode():
            for start in range(0,len(old_prediction),batch):
                raw=torch.as_tensor(data['context'][start:start+batch,-8:],device=device)
                _,q4=gpu_fixed(torch,raw,params,12,8)
                old_prediction[start:start+len(raw)]=q4.cpu().numpy()[:,0]
        error=old_prediction-data['target'][:,0]
        summary['old_v2_native8_only']={'mae':float(abs(error).mean()),'rmse':float(np.sqrt((error*error).mean())),
           'mean_prediction':float(old_prediction.mean()),'mean_target':float(data['target'][:,0].mean()),'native_horizon':8,
           'four_horizon_native_model':False,'same_anchor_count':len(old_prediction)}
        predictions['old_v2_native8_q4']=old_prediction
    np.savez_compressed(output,**data,**predictions)
    summary['raw_arrays']=str(output);summary['seconds']=time.perf_counter()-started
    return summary


def write_report(result:dict,output:Path) -> None:
    lines=['# 冻结V3模型的预测与量化审计','',
           '本审计只检查已冻结的public n128_h256_mae_s101参数，不再训练、选模型或改控制器。人工零流量段从预测误差标签中排除，窗口不跨场景。所有误差单位为辆/秒。','',
           '## 1. 最终数据上的四跨度预测','',
           '| 数据 | 方法 | 窗口数 | 四头MAE | 汇合RMSE | 预测均值 | 真值均值 |',
           '| --- | --- | ---: | ---: | ---: | ---: | ---: |']
    for key in ('synthetic_main','public_external'):
        ds=result['datasets'][key]
        for method in ('current','ma8','float','fixed12_real','fixed12_q4'):
            m=ds['metrics'][method]
            lines.append(f"| {key} | {method} | {ds['data']['windows']} | {m['mae']:.6f} | {m['rmse_pooled']:.6f} | {m['mean_prediction']:.6f} | {m['mean_target']:.6f} |")
    lines+=['','汇合RMSE为所有窗口与四个头的平方误差先合并再开方；逐头RMSE和四头RMSE均值另保存在JSON，二者不混写。','',
            '| 数据 | 原生跨度 | current MAE | MA8 MAE | V3 Q4 MAE | V3 Q4 RMSE |',
            '| --- | ---: | ---: | ---: | ---: | ---: |']
    for key in ('synthetic_main','public_external'):
        ds=result['datasets'][key]
        for h in HORIZONS:
            v=ds['metrics']['fixed12_q4']['by_horizon'][str(h)]
            lines.append(f"| {key} | {h} | {ds['metrics']['current']['by_horizon'][str(h)]['mae']:.6f} | {ds['metrics']['ma8']['by_horizon'][str(h)]['mae']:.6f} | {v['mae']:.6f} | {v['rmse']:.6f} |")
    lines+=['','### 1.1 合成家族与公开来源组','',
            '| 数据与组 | current MAE | MA8 MAE | V3 Q4 MAE | V3 Q4汇合RMSE | V3预测均值 | 真值均值 |',
            '| --- | ---: | ---: | ---: | ---: | ---: | ---: |']
    for key in ('synthetic_main','public_external'):
        for group,scope in result['datasets'][key]['groups'].items():
            m=scope['metrics']['fixed12_q4']
            lines.append(f"| {key}/{group} | {scope['metrics']['current']['mae']:.6f} | {scope['metrics']['ma8']['mae']:.6f} | {m['mae']:.6f} | {m['rmse_pooled']:.6f} | {m['mean_prediction']:.6f} | {m['mean_target']:.6f} |")
    bias_syn=result['datasets']['synthetic_main']['metrics']['fixed12_q4']['mean_bias']
    bias_pub=result['datasets']['public_external']['metrics']['fixed12_q4']['mean_bias']
    lines+=['',f"冻结Q4模型的平均有符号误差为合成{bias_syn:.6f}、公开{bias_pub:.6f}辆/秒；本次预测均值偏低。浮点网络已有同方向均值差异，不能把该偏差全部归因于量化。各组逐跨度结果见JSON。",'',
            '## 2. 量化与接口误差','',
            '| 数据 | 相对浮点参考 | 平均绝对偏差 | 最大绝对偏差 | RMSE | 有符号均值偏差 |',
            '| --- | --- | ---: | ---: | ---: | ---: |']
    for key in ('synthetic_main','public_external'):
        for method in ('fixed12_real','fixed12_q4'):
            m=result['datasets'][key]['quantization_deviation'][method]
            lines.append(f"| {key} | {method} | {m['mean_absolute']:.6f} | {m['maximum_absolute']:.6f} | {m['rmse']:.6f} | {m['mean_signed']:.6f} |")
    lines+=['','浮点参考以已训练参数执行FP64线性运算：输入除4，隐藏ReLU，输出裁到0—3.999后乘4还原物理量。定点Q8实数还原是最终输出激活除64；Q4进一步执行接口舍入与8bit饱和。参数、逐层激活及接口误差分别执行，逐头偏差见JSON。','',
            '## 3. 验证集的软件位宽敏感性','',
            '| 参数/激活位宽 | 小数位 | 验证Q4 MAE | 验证Q4汇合RMSE | 说明 |',
            '| --- | ---: | ---: | ---: | --- |']
    val=result['datasets']['mixed_validation_sensitivity']
    for bits,frac in ((8,4),(10,6),(12,8)):
        m=val['metrics'][f'fixed{bits}_q4']
        lines.append(f"| {bits} | {frac} | {m['mae']:.6f} | {m['rmse_pooled']:.6f} | {'冻结部署精度；不重新选择' if bits==12 else '仅软件，未实际综合资源'} |")
    lines+=['','敏感性只使用mixed validation84例；8/10bit未在最终数据上用于选型，也没有实际综合其ALM/DSP/M10K资源。12bit在本审计前已冻结。','',
            '## 4. 单独8秒旧模型对照','',
            '| 数据 | 同anchor旧V2原生8s MAE | 同anchor旧V2原生8s RMSE | V3原生8s MAE |',
            '| --- | ---: | ---: | ---: |']
    for key in ('synthetic_main','public_external'):
        ds=result['datasets'][key];old=ds['old_v2_native8_only']
        lines.append(f"| {key} | {old['mae']:.6f} | {old['rmse']:.6f} | {ds['metrics']['fixed12_q4']['by_horizon']['8']['mae']:.6f} |")
    lines+=['','旧V2只有一个原生8秒输出，不复制成4个原生预测跨度。预测精度与闭环排队表现分别评价，本审计不据此修改冻结控制。各合成家族及公开来源组的全部误差、均值和原始数组均保留。','',
            f"冻结架构共{result['architecture']['parameter_words']}个参数、12bit有效参数{result['architecture']['effective_parameter_bits_12']}bit；现有宽ROM总内容为791040bit，其中纯填充382416bit。整机Fitter资源和时序以主会话最终复编记录为准，本审计不推测8/10bit综合节省量。",'']
    (output/'AUDIT.md').write_text('\n'.join(lines),encoding='utf-8')


def write_training_overview(output:Path) -> None:
    paths={'synthetic':ROOT/'model_training/training_results.json','public_mixed':ROOT/'public_training/training_results.json'}
    rows=[]
    for name,path in paths.items():
        if not path.exists():continue
        r=json.loads(path.read_text(encoding='utf-8-sig'))
        rows.append({'stage':name,'ptq_candidates':r['ptq_candidate_count'],'qat_candidates':r['qat_candidate_count'],
                     'total_candidates':len(r['candidates']),'training_cases':r['data']['train_cases'],
                     'validation_cases':r['data']['validation_cases'],'train_windows':r['data']['train_windows'],
                     'validation_windows':r['data']['validation_windows'],'wall_seconds':r['elapsed_seconds'],
                     'final_holdout_used_for_selection':False})
    source_manifest=ROOT/'public_data/aggregate_manifest.json'
    sources=[]
    if source_manifest.exists():
        r=json.loads(source_manifest.read_text(encoding='utf-8-sig'))
        sources=[{key:s[key] for key in ('city','source_file','source_date','role')} for s in r['raw_continuous_sources']]
    teacher_path=ROOT/'foundation_benchmark/results/teacher_benchmark.json';teachers={}
    if teacher_path.exists():
        r=json.loads(teacher_path.read_text(encoding='utf-8-sig'))
        teachers={name:{'ran':t['ran'],'quantile_mean_q4_mae':t.get('metrics',{}).get('quantile_integral_nonnegative_q4',{}).get('mean_mae')} for name,t in r['teachers'].items()}
        teachers['distillation_labels_generated']=r['distillation_decision']['labels_generated']
        teachers['comparison_protocol']='3240syntheticvalidation tasks, not these final audits'
    overview={'training_stages':rows,'v3_candidate_total':sum(r['total_candidates'] for r in rows),
              'candidate_count_definition':'60synthetic=48PTQ+12QAT;12public=8PTQ+4QAT;teachers and earlierV2 are not added to72',
              'public_source_roles':sources,'foundation_teachers':teachers,
              'selection_basis':'Frozen FINAL_SELECTION: bounded27 mixed queue-MPC validation; final audits do not select precision/model/controller'}
    (output/'training_selection_overview.json').write_text(json.dumps(overview,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    lines=['# V3训练与选型总表','',
           '| 阶段 | PTQ候选 | QAT候选 | 总候选 | 训练场景 | 验证场景 | 训练窗口 | 验证窗口 | 阶段wall秒数 |',
           '| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |']
    for row in rows:
        lines.append('| '+row['stage']+' | '+' | '.join(str(row[k]) if k!='wall_seconds' else f"{row[k]:.3f}" for k in ('ptq_candidates','qat_candidates','total_candidates','training_cases','validation_cases','train_windows','validation_windows','wall_seconds'))+' |')
    lines+=['','72表示V3实际候选数60+12，不把两个基础教师或早期V2重复计入。候选预测误差用于筛候选，最终选择依据mixed队列验证及硬件可实现性，不能称最低预测MAE自动等于最佳控制。','',
            '| 公开来源 | 日期 | 角色 |', '| --- | --- | --- |']
    for source in sources:lines.append(f"| {source['city']}/{source['source_file']} | {source['source_date']} | {source['role']} |")
    lines+=['','Xuancheng4月1/2日用于训练，4月3日用于验证，4月4日仅冻结后时间留出测试；Jinan/Hangzhou6文件仅外部城市测试，不假定变体是独立日。原始连续到达文件保存不变，训练适配窗口和外部追加drain方案分别由其清单定义。','',
            '| 基础教师 | 实际运行 | 同3240验证任务积分均值Q4 MAE |', '| --- | --- | ---: |']
    for name,value in teachers.items():
        if isinstance(value,dict):lines.append(f"| {name} | {value['ran']} | {value['quantile_mean_q4_mae']} |")
    lines+=['','Chronos2/C3未超过预设教师门槛，没有启动蒸馏；C3官方fit接口不支持微调的核对另有记录。教师结果和本次最终预测审计的样本范围不同，不把它们放在同一误差排序中混比。','']
    (output/'TRAINING_SELECTION_OVERVIEW.md').write_text('\n'.join(lines),encoding='utf-8')


def plot(result:dict,output:Path) -> None:
    import matplotlib;matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'axes.spines.top':False,'axes.spines.right':False})
    fig,axes=plt.subplots(1,2,figsize=(11,4.4),layout='constrained',sharex=True)
    styles={'current':('Current value','#9aa5b1','--'),'ma8':('Mean8','#e09d37','--'),
            'float':('Float reference','#457b9d',':'),'fixed12_q4':('Frozen12bit Q4','#138a70','-')}
    for ax,key,title in zip(axes,('synthetic_main','public_external'),('Synthetic main holdout','External public holdout')):
        ds=result['datasets'][key]
        for method,(label,color,style) in styles.items():
            ax.plot(HORIZONS,[ds['metrics'][method]['by_horizon'][str(h)]['mae'] for h in HORIZONS],marker='o',label=label,color=color,ls=style)
        ax.scatter([8],[ds['old_v2_native8_only']['mae']],marker='x',s=55,c='#9467bd',label='OldV2 native8s only')
        ax.set(title=title,xlabel='Forecast horizon (s)',ylabel='MAE (vehicles/s)',xticks=HORIZONS);ax.grid(alpha=.2)
    handles,labels=axes[0].get_legend_handles_labels();fig.legend(handles,labels,loc='outside lower center',ncol=3,fontsize=8)
    fig.savefig(output/'forecast_accuracy.png',dpi=180);plt.close(fig)
    val=result['datasets']['mixed_validation_sensitivity'];fig,axes=plt.subplots(1,2,figsize=(10,4.3),layout='constrained')
    bits=(8,10,12);maes=[val['metrics'][f'fixed{b}_q4']['mae'] for b in bits]
    bars=axes[0].bar([str(b) for b in bits],maes,color=['#aab4c0','#457b9d','#138a70'])
    for bar,value in zip(bars,maes):axes[0].text(bar.get_x()+bar.get_width()/2,value+.002,f'{value:.5f}',ha='center',fontsize=8)
    axes[0].axhline(val['metrics']['float']['mae'],color='#555',ls='--',label='Float reference');axes[0].legend(fontsize=8)
    axes[0].set(title='Frozen-model software sensitivity',xlabel='Parameter/activation bits',ylabel='Mixed-validation MAE (vehicles/s)')
    x=np.arange(2)
    for i,method in enumerate(('fixed12_real','fixed12_q4')):
        values=[result['datasets'][key]['quantization_deviation'][method]['mean_absolute'] for key in ('synthetic_main','public_external')]
        axes[1].bar(x+(i-.5)*.32,values,.32,label='Q8 physical' if i==0 else 'Q4 interface',color=['#457b9d','#138a70'][i])
    axes[1].set(xticks=x,xticklabels=['Synthetic','Public'],ylabel='Mean absolute deviation from float (vehicles/s)',title='Deployment precision deviation')
    axes[1].legend(fontsize=8)
    fig.savefig(output/'quantization_sensitivity.png',dpi=180);plt.close(fig)


def main() -> None:
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--synthetic-input',type=Path,default=ROOT/'final_inputs/synthetic.txt')
    parser.add_argument('--synthetic-manifest',type=Path,default=ROOT/'final_inputs/synthetic_manifest.json')
    parser.add_argument('--public-input',type=Path,default=ROOT/'final_inputs/public.txt')
    parser.add_argument('--public-manifest',type=Path,default=ROOT/'final_inputs/public_manifest.json')
    parser.add_argument('--validation-input',type=Path,default=ROOT/'public_mixed/validation_traces.txt')
    parser.add_argument('--validation-manifest',type=Path,default=ROOT/'public_mixed/validation_manifest.json')
    parser.add_argument('--output',type=Path,default=ROOT/'results/forecast_audit')
    parser.add_argument('--device',default='cuda');parser.add_argument('--batch',type=int,default=4096)
    parser.add_argument('--plot-only',action='store_true')
    args=parser.parse_args();args.output.mkdir(parents=True,exist_ok=True)
    if args.plot_only:
        result=json.loads((args.output/'audit.json').read_text(encoding='utf-8-sig'))
        write_report(result,args.output);write_training_overview(args.output);plot(result,args.output);print('FORECAST_AUDIT_REPORTS_CREATED');return
    import torch
    torch.set_num_threads(4);torch.set_float32_matmul_precision('highest');torch.backends.cuda.matmul.allow_tf32=False
    selection=json.loads((ROOT/'FINAL_SELECTION.json').read_text(encoding='utf-8-sig'))
    if selection['selected_model']!='public_training/candidates/n128_h256_mae_s101/model.json' or not selection['frozen_before_final_holdout']:
        raise ValueError('Only the frozen deployed model may be audited')
    p=json.loads((ROOT/selection['selected_model']).read_text());old=json.loads((ROOT/'mpc_experiment/model_v2_reference.json').read_text())
    started=time.perf_counter();audit=audit_arithmetic(torch,p,args.device)
    actual_parameters=sum(np.asarray(p[key]).size for key in ('w1','b1','w2','b2'))
    if actual_parameters!=34052 or np.asarray(p['w1']).shape!=(256,128) or np.asarray(p['w2']).shape!=(4,256):
        raise ValueError('Frozen architecture differs from audit contract')
    result={'model':selection['selected_model'],'model_or_precision_selected_by_audit':False,'arithmetic_audit':audit,
            'floating_reference':'trained parameter values withFP64 arithmetic; raw input/4, hiddenReLU, normalized output clip0..3.999, physical output multiplied4',
            'architecture':{'inputs':128,'hidden':256,'outputs':4,'parameter_words':34052,'effective_parameter_bits_12':408624,
                            'existing_wide_rom_total_content_bits':791040,'wide_rom_pure_padding_bits':382416,
                            'wide_rom_layout_source':'frozen128-lane RTL export format; total content includes effective parameters and pure padding; physical Fitter blocks reported separately'},
            'precision_sensitivity_scope':'mixed validation only;8/10bit actual FPGA resource synthesis not performed;12bit already frozen',
            'environment':{'torch':torch.__version__,'numpy':np.__version__,'device':args.device,'gpu':torch.cuda.get_device_name(0) if args.device.startswith('cuda') else None},'datasets':{}}
    for name,trace,manifest,main,precisions,old8 in (
      ('synthetic_main',args.synthetic_input,args.synthetic_manifest,True,((12,8),),True),
      ('public_external',args.public_input,args.public_manifest,False,((12,8),),True),
      ('mixed_validation_sensitivity',args.validation_input,args.validation_manifest,False,((8,4),(10,6),(12,8)),False)):
        data,info=read_windows(trace,manifest,only_main=main)
        expected={'synthetic_main':('final_holdout',48,137184),'public_external':('frozen_external_public_test',60,193080),
                  'mixed_validation_sensitivity':('policy_validation',84,240072)}[name]
        if (info['dataset_role'],info['cases'],info['windows'])!=expected:
            raise ValueError(f'Wrong/incomplete dataset for{name}:{info}')
        result['datasets'][name]=dataset_audit(torch,data,info,p,old,args.device,args.batch,args.output/(name+'_arrays.npz'),precisions,old8)
        print('FORECAST_AUDIT_DATASET '+json.dumps({'dataset':name,'windows':info['windows'],'cases':info['cases'],
             'frozen_q4_mae':result['datasets'][name]['metrics']['fixed12_q4']['mae']}),flush=True)
    result['elapsed_seconds']=time.perf_counter()-started
    (args.output/'audit.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    write_report(result,args.output);write_training_overview(args.output)
    print('FROZEN_FORECAST_AUDIT_COMPLETE '+json.dumps({'seconds':result['elapsed_seconds'],'output':str(args.output)}),flush=True)


if __name__=='__main__':main()
