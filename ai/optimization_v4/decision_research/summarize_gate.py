"""Summarize this prototype's own completed train/validation evidence only."""
import json
from pathlib import Path

HERE=Path(__file__).resolve().parent
data=json.loads((HERE/'results/summary.json').read_text())
assert data['complete'] and not data['uses_final']
lines=['# 成本监督浅树：实际训练与分组验证结果','',
       '以下为训练和策略验证的事件等价参考结果；未使用最终测试，不是整机RTL或实板性能。','',
       f"总运行时间：{data['seconds']:.1f}秒。候选范围和选择规则在运行前写入 `results/config.json`。",'']
brief={}
for model,report in data['models'].items():
    training=report['training'];by={r['name']:r for r in report['results']}
    lines += [f'## {model}','',
              f"训练状态{training['samples']}条，实际64秒分支回放{training['rollouts']}次；三专家下一步动作全同{training['all_experts_same_action']}条，成本有差异的状态{training['informative_cost_states']}条。",
              f"固定专家事件一致性核对{training['audit']['fixed_expert_frames_compared']}帧通过；未来修改不影响前缀特征／资格。",'',
              '| 控制器 | 资格 | 合成队列面积 | 公开队列面积 | 合成峰值 | 公开峰值 |',
              '| --- | --- | ---: | ---: | ---: | ---: |']
    three=report['selected']['three_expert'];no=report['selected']['no_nn']
    names=['current_common','ma8_common','nn_common',three,no,'current_native','ma8_native',no+'_native']
    for name in names:
        r=by[name]
        lines.append(f"| {name} | {r['qualification']} | {r['synthetic']['queue_area']} | {r['public']['queue_area']} | {r['synthetic']['maxq']} | {r['public']['maxq']} |")
    lines += ['',f'按预先固定的分组闭环规则，三专家候选选择 `{three}`，去NN候选选择 `{no}`。','',
              '| 域 | 三专家对当前值 | 三专家对MA8 | 三专家对去NN树 | 三专家对自然当前值 | 三专家对自然MA8 |','| --- | ---: | ---: | ---: | ---: | ---: |']
    effects={}
    for domain in ('synthetic','public'):
        area=by[three][domain]['queue_area'];keys=['current_common','ma8_common',no,'current_native','ma8_native']
        val=[100*(by[k][domain]['queue_area']-area)/by[k][domain]['queue_area'] for k in keys]
        effects[domain]=dict(zip(keys,val))
        lines.append('| '+domain+' | '+' | '.join(f'{v:+.3f}%' for v in val)+' |')
    lines += ['','正值表示队列面积下降，负值表示变差。','',
              '| 家族 | 三专家面积 | 同MPC当前值 | 同MPC MA8 | 去NN树 |','| --- | ---: | ---: | ---: | ---: |']
    for family,area in by[three]['family_areas'].items():
        lines.append(f"| {family} | {area} | {by['current_common']['family_areas'][family]} | {by['ma8_common']['family_areas'][family]} | {by[no]['family_areas'][family]} |")
    lines += ['','逐例配对（面积严格较小／相同／较大）：','']
    pairings={}
    for name in ['current_common','ma8_common',no]:
        diffs=[(int(k),v['queue_area']-by[name]['case_metrics'][k]['queue_area'],by[name]['case_metrics'][k]['queue_area']) for k,v in by[three]['case_metrics'].items()]
        wins=sum(d<0 for _,d,_ in diffs);ties=sum(d==0 for _,d,_ in diffs);losses=sum(d>0 for _,d,_ in diffs)
        worst=max(diffs,key=lambda x:x[1]/max(1,x[2]))
        pairings[name]={'wins':wins,'ties':ties,'losses':losses,'worst_case':worst[0],'worst_area_increase_percent':100*worst[1]/max(1,worst[2])}
        lines.append(f'- 对{name}：{wins}／{ties}／{losses}；最差相对变化为case {worst[0]}的{100*worst[1]/max(1,worst[2]):+.3f}%。')
    lines += ['',f"三专家树规模：{by[three]['tree_size']}；在可用普通绿帧选择current／MA8／NN的计数为{by[three]['expert_use_seconds']}（不是独立测试场景数）。",'']
    check=sum(r[d]['safety_errors'] for r in report['results'] for d in ('synthetic','public'))
    lines.append(f'全部候选的逐秒安全错误合计：{check}。所有候选完整指标和不利案例均保存在 `{model}_validation.json`。')
    lines.append('')
    brief[model]={'selected':report['selected'],'effects':effects,'pairings':pairings,'training_states':training['samples'],
                  'informative_states':training['informative_cost_states'],'selected_size':by[three]['tree_size']}
(HERE/'RESULTS.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')
(HERE/'results/brief.json').write_text(json.dumps(brief,indent=2)+'\n')
print(json.dumps(brief,indent=2))
