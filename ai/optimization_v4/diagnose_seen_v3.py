"""Descriptive V3 regression diagnosis only; never reads V4 holdout contents."""
from __future__ import annotations
import json,sys
from pathlib import Path
import numpy as np

ROOT=Path(__file__).resolve().parent
V3=ROOT.parent/'optimization_v3'
sys.path.insert(0,str(V3))
from analyze_v3 import aggregate


def compact(cases):
    a=aggregate(cases)
    return {'cases':len(cases),'areas':{s:m['queue_area'] for s,m in a['arms'].items()},
            'comparisons':{key:{field:value[field] for field in ('total_area_improvement_percent','area_saved','wins','ties','losses')}
                           for key,value in a['comparisons'].items()}}


def forecast_diagnostics(path):
    with np.load(path,allow_pickle=False) as data:
        pred=data['fixed12_q4'];target=data['target'];groups=data['group']
        derived=2*pred[:,1:]-pred[:,:-1]
        true_cumulative=target*np.array([8,16,32,64])
        if np.any(np.diff(true_cumulative,axis=1)<0):raise AssertionError('True cumulative count should not decrease')
        result={}
        for group in ['ALL',*np.unique(groups).tolist()]:
            mask=np.ones(len(pred),dtype=bool) if group=='ALL' else groups==group
            delta=derived[mask];error=pred[mask]-target[mask]
            result[group]={'windows':int(mask.sum()),'mean_signed_error':float(error.mean()),
              'bias_by_horizon':dict(zip(['8','16','32','64'],error.mean(0).tolist())),
              'any_nonmonotonic_cumulative_head_fraction':float(np.any(delta<0,axis=1).mean()),
              'negative_derived_rate_fraction_by_bucket':dict(zip(['8_16','16_32','32_64'],np.mean(delta<0,axis=0).tolist())),
              'mean_clipped_negative_derived_rate':float(np.maximum(-delta,0).mean())}
        return result


def main():
    syn=json.loads((V3/'results/final_reference/synthetic_summary.json').read_text(encoding='utf-8'))
    public=json.loads((V3/'results/final_reference/public_summary.json').read_text(encoding='utf-8'))
    cases=[c for c in syn['cases'] if not c['stress']]
    families={family:compact([c for c in cases if c['family']==family]) for family in sorted({c['family'] for c in cases})}
    strata={name:compact([c for c in cases if (c['stratum']=='parameter_extrapolation')==extended])
            for name,extended in [('standard_V3_range',False),('extended_relative_to_V3_train',True)]}
    cross={}
    for family in families:
        cross[family]={}
        for label,extended in [('standard_V3_range',False),('extended_relative_to_V3_train',True)]:
            subset=[c for c in cases if c['family']==family and (c['stratum']=='parameter_extrapolation')==extended]
            if subset:cross[family][label]=compact(subset)
    groups={group:compact([c for c in public['cases'] if c['source_group']==group]) for group in ('Xday4','Jinan','Hangzhou')}
    result={'V4_role':'seen_regression_observation_not_new_independent_test','V3_historical_records_modified':False,
            'new_V4_holdout_contents_read':False,'source_kind':'V3 independent event-model performance, actual RTL coverage is separate',
            'synthetic_families':families,'synthetic_strata':strata,'family_by_stratum':cross,'public_groups':groups,
            'forecast_regression_diagnostics':{
                'synthetic':forecast_diagnostics(V3/'results/forecast_audit/synthetic_main_arrays.npz'),
                'public':forecast_diagnostics(V3/'results/forecast_audit/public_external_arrays.npz')},
            'interpretation':{'range_gap_not_established_as_main_cause':True,
              'basis':'Seen standard-range cases lose2.748percent versus same-MPCcurrent; seen extended cases gain0.483percent. Broadening training is coverage strengthening, not a proven root-cause fix.',
              'head_consistency_not_single_cause':'Some groups with no cumulative-head inconsistency still loseMA8. Treat consistency and calibration as bounded experiments, not established causal explanations.',
              'forecast_window_scope':'Postwarmup windows with all64future labels available, excluding drain; not identical to all controller decision frames.'}}
    (ROOT/'REGRESSION_DIAGNOSIS.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    lines=['# V3已见数据的V4回归诊断','',
           '下列数值来自V3冻结版本的既有事件模型参考和预测审计。数据已经被观察，对V4只作regression诊断，不作为新独立分数。没有运行V4模型，也没有读取新合成或Apr05/06内容。','',
           '## 1. 每个合成家族与公开来源组','',
           '| 已见组 | 对原逻辑改善/% | 对same-MPCcurrent改善/% | 对same-MPCMA8改善/% | 对旧V2改善/% | current净节省面积 |',
           '| --- | ---: | ---: | ---: | ---: | ---: |']
    for name,group in [*families.items(),*groups.items()]:
        c=group['comparisons'];lines.append(f"| {name} | {c['mlp_vs_legacy']['total_area_improvement_percent']:.3f} | {c['mlp_vs_current']['total_area_improvement_percent']:.3f} | {c['mlp_vs_ma8']['total_area_improvement_percent']:.3f} | {c['mlp_vs_v2']['total_area_improvement_percent']:.3f} | {c['mlp_vs_current']['area_saved']} |")
    lines+=['','合成对current的总净节省为−14283辆·秒：交替车团贡献+5914，EW−1004、NS−3524、随机突发−7087、突增后下降−5793、稳定低流量−2789。当前V3交替家族已经优于current，不把更早版本的交替退化混到此版本。公开对MA8合计只节省3810辆·秒，由Xday4−58、Jinan−8448、Hangzhou+12316抵消形成，不能称各组均优。','',
           '## 2. 原参数范围与扩展范围','',
           '| V3既有范围 | 场景数 | 对current改善/% | 对MA8改善/% |','| --- | ---: | ---: | ---: |']
    for name,s in strata.items():lines.append(f"| {name} | {s['cases']} | {s['comparisons']['mlp_vs_current']['total_area_improvement_percent']:.3f} | {s['comparisons']['mlp_vs_ma8']['total_area_improvement_percent']:.3f} |")
    lines+=['','这一分层不支持把亏损主要归因于原训练未覆盖的扩展范围：标准随机突发对current为−5.551%、对MA8为−9.149%，标准突增后下降对current为−4.240%。样本小且为已见观察，不能据此作严格因果判定。V4扩增两种范围可加强覆盖，但门控、状态时机与控制损失仍须单独验证。','',
           '## 3. 预测校准与多跨度一致性','',
           '| 数据/组 | 平均有符号误差/辆秒⁻¹ | 累计头非单调窗口/% |','| --- | ---: | ---: |']
    for dataset,diags in result['forecast_regression_diagnostics'].items():
        for group,d in diags.items():lines.append(f"| {dataset}/{group} | {d['mean_signed_error']:.6f} | {100*d['any_nonmonotonic_cumulative_head_fraction']:.3f} |")
    lines+=['','累计头一致性要求8μ8≤16μ16≤32μ32≤64μ64。现MPC对负的分桶增量截到0；该诊断发现合成约2.064%、公开约1.210%的窗口存在至少一个违反，值得测试物理一致性处理，但Jinan为0仍输MA8，不能把它当作唯一原因。稳定低流量均值偏差很小仍在控制上输current；预测平均误差不足以解释全部决策损失。','',
           '## 4. 建议验证的机制','',
           '1. 候选排序直接用两域分别对current和MA8的配对队列regret，保留家族/方向/峰值，避免只优化全局混合面积或预测MAE。','',
           '2. 在不可预知短突发、下降边沿、稳定低流量中测试基于历史残差和状态的保守门控；任何残差校准只能使用已经完整到期的过去预测标签，不能借未来计数决定门控。','',
           '3. 标签是未来平均流量，但MAE最优点估计通常是该标签条件median，并不保证无偏期望。比较对MPC需求更合适的校准/风险目标，最终仍由闭环验证决定，不只凭误差曲线选型。','',
           '4. 把多跨度物理一致性与冷启动/invalid恢复分别作为可归因实验；对同controller的current/MA8固定接受资格，另给无NN的native启动代价，避免把控制器/资格变化冒算预测贡献。','',
           '5. 短时current信号在MPC中也可能承担反应式压力作用，和“未来平均流量预测更准”不是同一件事。通过动作预算差异、队列状态和事后成本配对定位，而非把更大的网络当作充分解释。','']
    (ROOT/'REGRESSION_DIAGNOSIS.md').write_text('\n'.join(lines),encoding='utf-8')
    print('SEEN_V3_REGRESSION_DIAGNOSIS_WRITTEN; no fresh holdout content accessed')


if __name__=='__main__':main()
