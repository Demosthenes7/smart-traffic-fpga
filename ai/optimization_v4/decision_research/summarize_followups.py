"""Report finite followups without selecting any model using final data."""
import json
from pathlib import Path
HERE=Path(__file__).resolve().parent

def main():
    cross=json.loads((HERE/'results/cross_validation.json').read_text())
    dagger_path=HERE/'results/dagger_once/report.json'
    dagger=json.loads(dagger_path.read_text()) if dagger_path.exists() else None
    lines=['# 成本敏感树跨验证与单轮状态聚合结果','',
      '本节仅使用训练与策略验证数据。原合成36例、新合成96例分别报告；两套验证共享的公开日3 48例，经输入、预测包和闭环结果一致性核对后只计一次。结果来自事件等价参考与整数MPC，不是整机RTL或实板结果。','',
      '## 1. 已选树的固定跨验证','',
      '| 控制器 | 原合成36面积 | 新合成96面积 | 公开日3面积 | 最差域比值 |',
      '| --- | ---: | ---: | ---: | ---: |']
    desired=['current_native','ma8_native','nn_common','nn_warm8','selected_three_common','selected_three_warm8','selected_no_nn_native']
    by={r['name']:r for r in cross['robust']}
    for name in desired:
        r=by[name];values=[r['groups'][g]['queue_area'] for g in ['original_synthetic','expanded_synthetic','public_day3']]
        lines.append('| '+name+' | '+' | '.join(map(str,values))+f" | {r['worst_ratio']:.6f} |")
    lines += ['',
      '最差域比值在三个域分别相对自然启动current（1秒）／MA8（8秒）较强者计算，越小越好。次级比较采用0.25／0.25／0.5的域权重，避免公开48例重复计权。',
      '固定树warm8在三个域均不如纯NNwarm8，不支持用该树替换当前更好的预测方案。warm8的改进包含启动策略收益，不能全部归因神经网络。','']
    recommendation={'uses_final':False,'fixed_tree_recommended':False,'fixed_best':'nn_warm8',
      'cross_evidence':'results/cross_validation.json','no_rtl_deployment_claim':True}
    if dagger:
        t=dagger['training']
        lines += ['## 2. 一轮有限状态聚合','',
          f"已选warm8树重新访问原192个训练案例，采样{t['sampled_student_states']}条状态，与原{t['original_states']}条去重合并为{t['unique_merged_states']}条；新增唯一状态{t['new_unique_states']}条。实际64秒动作分支回放{t['rollouts']}次。",
          '只强制下一秒合法结束／继续动作，之后每秒统一使用MA8-MPC重新规划。未来需求仅用于训练成本标签。仍用原深度3/4、最小叶64/128四项有限网格；去NN树用同状态池、共同25维特征重新训练。没有再开第二轮。','',
          '| 控制器 | 原合成36面积 | 新合成96面积 | 公开日3面积 | 最差域比值 |',
          '| --- | ---: | ---: | ---: | ---: |']
        robust=dagger['robust'];b={r['name']:r for r in robust}
        no_nn=next(r for r in robust if r['name'].startswith('dagger_no_nn_'))
        rows=[b['current_native'],b['ma8_native'],dagger['best_pure_neural'],dagger['best_dagger_tree'],no_nn]
        for r in rows:
            values=[r['groups'][g]['queue_area'] for g in ['original_synthetic','expanded_synthetic','public_day3']]
            lines.append('| '+r['name']+' | '+' | '.join(map(str,values))+f" | {r['worst_ratio']:.6f} |")
        better=dagger['tree_beats_best_neural_robust_objective']
        tree=dagger['best_dagger_tree'];neural=dagger['best_pure_neural']
        tree_total=sum(s['queue_area'] for s in tree['groups'].values())
        neural_total=sum(s['queue_area'] for s in neural['groups'].values())
        lines += ['',('按预先列明的“最差域先”规则，单轮聚合树的minimax比值略优于纯神经候选。' if better else
          '单轮聚合树仍未超过纯NN候选的跨域闭环目标，因此不建议将树加入当前部署；该负结果保留。'),
          f"但整体队列需单独检查：树三域面积合计{tree_total}，纯NN为{neural_total}；树变化{100*(tree_total-neural_total)/neural_total:+.3f}%。次级加权比值分别为{tree['weighted_ratio']:.6f}与{neural['weighted_ratio']:.6f}。不能把minimax小幅优胜写成整体排队改善。",
          ('以整体队列和公开差距为主线，本分支建议采用纯NNwarm8；若选择严格minimax，则应如实记录它牺牲了原合成组和公开组的面积。' if tree_total>=neural_total else '整体面积也有改善，供主线与其他有限方案比较。'),
          '这不代表已满足独立最终测试或硬件准入。全部候选、逐例负收益、完成量、峰值、末队列、内部溢出及独立安全监测记录在原始JSON中。','']
        recommendation.update(dagger_tree_recommended_for_total_queue=tree_total<neural_total,minimax_tree_better=better,
          tree_union_total_area=tree_total,neural_union_total_area=neural_total,
          tree_weighted_ratio_better=tree['weighted_ratio']<neural['weighted_ratio'],
          best_tree=dagger['best_dagger_tree'],best_pure_neural=dagger['best_pure_neural'],
          best_no_nn=no_nn,dagger_evidence='results/dagger_once/report.json',rounds=1,further_rounds=False)
        lines += ['## 3. 主线取舍','',
          '在独立最终测试准入前，主线已选择纯asymNN＋MA8 warm8，不部署树。两候选均在三组验证优于自然启动的当前值与MA8基线；有限状态聚合树的最差域改善很小，整体面积和公开面积却更差，且增加了门控与长均值特征硬件。最终取舍优先整体排队、公开差距与简单实现。',
          '原始report.json中的tree_beats_best_neural_robust_objective=true保持不变，表示早期严格minimax排序。它与最终按整体队列作出的取舍分别记录，没有重算旧分数、修改标签或重训。','']
        recommendation.update(mainline_decision='pure asymNN + MA8 warm8; no tree deployment',
          decision_before_fresh_final_admission=True,original_minimax_report_unchanged=True)
    lines += ['## 4. 流式参考与复现','',
      '`stream_gate.GateStream`只读取当前流量、当前神经输出及ready，保存最多128个过去统计秒；`observe`发布整数特征包和资格，`choose`根据相位、elapsed与已发布8位队列选择一套预测。实例可读导出的JSON树；相关`.sv`仅为整数比较器门控原型。',
      '本机900帧、28800个包字段已与原批式参考一致，覆盖两次flow>15同时清资格；该测试不冒称神经模型或整机RTL验证。',
      '首启状态聚合wrapper遗漏只读MPC库初始化，已在标签生成前退出；补入初始化后重新执行。真实失败日志保留为dagger_once_initial_failure.log，重跑不改变训练网格、标签规则或数据角色。','']
    (HERE/'FOLLOWUP_RESULTS.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')
    (HERE/'results/deployment_recommendation.json').write_text(json.dumps(recommendation,indent=2)+'\n',encoding='utf-8')
    print(json.dumps({'fixed_tree_recommended':False,'dagger_complete':bool(dagger),
      'dagger_tree_recommended_for_total_queue':recommendation.get('dagger_tree_recommended_for_total_queue')}))

if __name__=='__main__':main()
