"""Summarize completed validation evidence; never runs or selects on final data."""
from pathlib import Path
import json
HERE=Path(__file__).resolve().parent


def main():
    original=json.loads((HERE/'reuse_original/validation_results.json').read_text())
    expanded=json.loads((HERE/'reuse_expanded/validation_results.json').read_text())
    startup=json.loads((HERE/'startup_validation/report.json').read_text())
    a={row['configuration']['id']:row for row in original['results']}
    b={row['configuration']['id']:row for row in expanded['results']}
    def areas(x,y):
        return [sum(int(v) for k,v in x['case_areas'].items() if int(k)<36),
          sum(int(v) for k,v in y['case_areas'].items() if int(k)<96),
          sum(int(v) for k,v in y['case_areas'].items() if int(k)>=96)]
    baselines={name:areas(a[i],b[i]) for i,name in [(4,'current'),(0,'ma8')]}
    ranked=[]
    for i in a:
        values=areas(a[i],b[i]);ratios=[values[j]/min(v[j] for v in baselines.values()) for j in range(3)]
        ranked.append({'configuration':a[i]['configuration'],'areas_original_syn_expanded_syn_public':values,
          'ratios_to_better_simple':ratios,'worst_ratio':max(ratios),
          'weighted_ratio':.25*ratios[0]+.25*ratios[1]+.5*ratios[2]})
    ranked.sort(key=lambda r:(r['worst_ratio'],r['weighted_ratio']))
    assert ranked[0]['configuration']=={'kind':'fixed','weights':[4,0,0],'id':14}
    assert all(v['passed'] for v in startup['audits'].values())
    arms={r['arm']:r for r in startup['results']}
    warm=arms['nn_warm8'];shared=arms['nn_shared128']
    chosen={
      'status':'validation recommendation only; parent must independently freeze final admission',
      'model_relative_to_v4':'training/candidates/n128_h256_asym15_s619/model.json',
      'model_stage':'PTQ, asymmetric MSE underprediction penalty1.5, not QAT or distilled',
      'architecture':{'inputs':128,'hidden':256,'outputs':4,'lanes':128,'horizons':[8,16,32,64],'weight_bits':12,'fraction_bits':8,'prediction_fraction_bits':4},
      'control':{'mpc_horizon':32,'terminal_weight':8,'expert_rule':{'kind':'fixed','weights':[4,0,0]},
        'early_qualification':'MA8 from valid sample8 through127; actual neural publication from sample128',
        'new_sample_while_neural_busy_or_either_flow_gt15':'drop offending sample, clear both qualification histories, hold numbers invalid',
        'after_neural_history_full_but_missing_actual_neural_publication':'grant no valid forecast; existing core fallback/expiry applies',
        'high_water_guard':'unchanged: both published queues>=224 ->45sec ordinary adaptive budget',
        'safety_fsm':'unchanged'},
      'startup_only_effect_percent':{g:warm['groups'][g]['improvement_percent']['nn_shared128'] for g in warm['groups']},
      'validation_warm8_groups':warm['groups'],'read_fresh_final':False,'read_seen_V3_final_for_this_selection':False,
      'NN_influence_isolated_by':'shared128 current/MA8 plus matched-training-budget noNN rules; natural1/8 baselines separately reported',
      'forecast_stream_api':'forecast_api.py:CausalForecastPublisher',
      'protocol_audits':startup['audits']}
    (HERE/'RECOMMENDED_POLICY.json').write_text(json.dumps(chosen,indent=2)+'\n')
    (HERE/'robust_cross_summary.json').write_text(json.dumps({'rule_candidates':ranked,'group_counts':[36,96,48],
      'public_counted_once':True,'baselines':baselines,'recommended':chosen},indent=2)+'\n')
    lines=['# V4因果融合跨验证与启动对照','','本节只使用训练/验证数据。新最终合成99例及公开Apr05/06没有读取；下列数值不是独立最终测试，也不是实际RTL或实板结果。',
      '','## 1. 冻结规则迁移','','原V3上126个小规则按train队列成本筛选，再送28个候选验证；随后冻结3个纯专家与3个规则，复用到新模型，没有重新扩大网格。新模型为`n128_h256_asym15_s619`。',
      '','| 规则 | 原合成36面积 | 新合成96面积 | 公开日3面积 | 最差组相对较强简单基线的比值 |','| --- | ---: | ---: | ---: | ---: |']
    for row in ranked:
        c=row['configuration'];label=str(c)
        values=row['areas_original_syn_expanded_syn_public'];lines.append(f'| `{label}` | {values[0]} | {values[1]} | {values[2]} | {row["worst_ratio"]:.6f} |')
    lines+=['','新模型上纯NN仍是跨组三组的稳健赢家。75%NN＋25%MA8只在公开日3略低211辆·秒，却使两组合成变差；不采用该融合，也不把原V3上的融合改善转写给新模型。',
      '','## 2. 只给稳健赢家补充MA8早期启动','','前8个有效秒不授预测预算；有效样本8—127使用已观测MA8；从第128样本起等待实际NN valid/ready后发布。新统计忙重入或任一flow>15同时清除两历史，违规样本不作为新历史起点。',
      '','| 方案 | 原合成36面积/峰值 | 新合成96面积/峰值 | 公开日3面积/峰值 |','| --- | ---: | ---: | ---: |']
    for name in ARMS_LOCAL:
        row=arms[name];cells=[f'{row["groups"][g]["queue_area"]}/{row["groups"][g]["peak"]}' for g in warm['groups']]
        lines.append('| '+name+' | '+' | '.join(cells)+' |')
    lines+=['','| warm8相对参考的面积改善 | 原合成36 | 新合成96 | 公开日3 |','| --- | ---: | ---: | ---: |']
    for name in ['nn_shared128','current_shared128','ma8_shared128','current_natural1','ma8_natural8','no_nn_ema_natural8']:
        values=[warm['groups'][g]['improvement_percent'][name] for g in warm['groups']]
        lines.append(f'| {name} | {values[0]:.3f}% | {values[1]:.3f}% | {values[2]:.3f}% |')
    lines+=['','三个组各臂全部到达均完成、末队列零、内部无溢出。公开48块在两套验证中逐数组相同，只计一次；原36与新96合成分别报告，不以混合总分掩盖任一组。',
      '','## 3. 消融与因果检查','','强no-NN分支把NN数值在误差、偏置、门控计算之前替换为current，再按相同126规则预算训练筛选；不是只在最后清掉NN输出。自然启动no-NN EMA使用冻结的joint/shift5规则，不根据新增验证重新选规则。',
      '','`forecast_api.py`含7个命名协议自检。自然8秒EMA另用独立Python整数参考核对7680项分数/偏置值，并通过未来后缀扰动、外域清历史及旧shared128无外域行为保持检查。连续资格检查确保外域之前尚未到期的预测不会在恢复后重新评分。',
      '','## 4. RTL实现契约','','- `CausalForecastPublisher.step`表示某个统计帧的完整结果；硬件发布必须由本帧stats或实际NN valid驱动，不能仅检测NN ready电平。',
      '- 早期MA8只需双方向8项环形缓存及求和。选定规则是纯NN，完整神经帧不需要EMA、额外专家MPC或混合乘法。',
      '- 第128样本不先发MA8再发NN；切换为等待本次NN valid，从而每个有效统计帧至多发布一次。',
      '- 没有新统计/神经valid时不反复发布旧值；过期与相位匹配继续由既有MPC/core检查。',
      '- 推荐文件不是fresh数据准入文件，最终冻结、资源综合、实际RTL与独立测试由主代理完成。',
      '','原始结果：`reuse_original/validation_results.json`、`reuse_expanded/validation_results.json`、两个no-NN目录与`startup_validation/report.json`。']
    (HERE/'CROSS_VALIDATION.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')
    print(json.dumps({'recommended':'pure n128_h256_asym15_s619 + MA8warm8','groups':warm['groups'],'read_final':False}))


ARMS_LOCAL=['nn_shared128','nn_warm8','current_shared128','ma8_shared128','current_natural1','ma8_natural8','no_nn_ema_natural8','no_nn_ema_shared128']
if __name__=='__main__':main()
