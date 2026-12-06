"""Describe retained real teacher metrics; no inference or new model selection."""
from __future__ import annotations
import argparse,csv,json
from pathlib import Path
ROOT=Path(__file__).resolve().parent


def main():
    parser=argparse.ArgumentParser();parser.add_argument('--plot',action='store_true');args=parser.parse_args()
    directory=ROOT/'results';r=json.loads((directory/'teacher_benchmark.json').read_text(encoding='utf-8-sig'))
    if not r.get('complete'):raise RuntimeError('Teacher benchmark is incomplete')
    rows=[]
    for name,m in r['baseline_models'].items():
        rows.append({'method':name,'kind':'student_or_simple_baseline','mean_mae':m['mean_mae'],'mean_rmse':m['mean_rmse'],
                     **{f'mae{h}':m['by_horizon'][str(h)]['mae'] for h in (8,16,32,64)}})
    for name,teacher in r['teachers'].items():
        if not teacher.get('ran'):continue
        for method in ('marginal_median_nonnegative_q4','quantile_integral_nonnegative_q4'):
            m=teacher['metrics'][method]
            rows.append({'method':name+'/'+method,'kind':'zero_shot_teacher_Q4','mean_mae':m['mean_mae'],'mean_rmse':m['mean_rmse'],
                         **{f'mae{h}':m['by_horizon'][str(h)]['mae'] for h in (8,16,32,64)}})
    with (directory/'comparison.csv').open('w',encoding='utf-8',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=list(rows[0]));writer.writeheader();writer.writerows(rows)
    lines=['# Chronos离线教师实际验证结果','',
           '本次在独立GPU环境执行公开预训练模型零样本推理，与相同验证前缀的学生和简单基线比较。仅使用V3策略验证集，未读取最终留出集。','',
           f"验证窗口：36条独立场景轨迹产生3240个单变量预测任务，窗口可重叠；每个前缀128秒，标签为未来8/16/32/64秒平均到达率。学生预测最优候选为`{r['best_forecast_student']}`，本轮原控制选中候选为`{r['control_selected_student']}`。",'',
           '| 方法 | 四跨度平均MAE | 四跨度平均RMSE | MAE8 | MAE16 | MAE32 | MAE64 |',
           '| --- | ---: | ---: | ---: | ---: | ---: | ---: |']
    for row in rows:
        lines.append('| '+row['method']+' | '+' | '.join(f"{row[key]:.6f}" for key in ('mean_mae','mean_rmse','mae8','mae16','mae32','mae64'))+' |')
    lines+=['','单位均为辆/秒。表中的教师点均值按原生边际quantile作概率积分近似、非负截断、再按跨度取时间均值并转换Q4；median列是逐步0.5分位再作时间均值，不是未来均值的median。完整连续值、原生quantiles和各家族/轨迹指标另存JSON与NPZ。','',
            '## 实际环境与因果设置','',
            f"包版本为`{r['environment'].get('chronos_version')}`，GPU为`{r['environment'].get('gpu')}`；系统Torch版本仍为`{r['environment'].get('packages',{}).get('torch')}`。公开模型下载传输端点为`{r.get('download_endpoint')}`，模型身份与来源见RESEARCH_NOTES.md。",'',
            '| 模型 | 参数数 | 参数dtype | 实际批大小 | 推理秒数 | 独立性检查 | 许可 |',
            '| --- | ---: | --- | ---: | ---: | --- | --- |']
    for name,teacher in r['teachers'].items():
        if not teacher.get('ran'):
            lines += [f"| {name} | — | — | — | — | 未跑成，错误见JSON和日志 | — |"]
            continue
        m=teacher['metadata'];t=teacher['timing']
        lines.append(f"| {name} | {m['parameter_count']} | {m.get('parameter_dtype')} | {t['batch_size']} | {t['inference_seconds']:.3f} | {'通过' if m['batch_isolation_probe']['passed'] else '失败'} | {m.get('license','未确认')} |")
    lines+=['','所有任务显式关闭cross-learning，不提供未来协变量。Chronos3曾出现单窗与合批输出数值差异，诊断和首轮失败保存在`independence_diagnosis.json`及`results_initial_batched_probe/`。有效C3结果采用每次仅一个前缀的canonical singleton运行，并检查重复及顺序独立性。两模型批大小不同，因此上表不是统一吞吐压力下的速度排名。','',
            '## 蒸馏决定','',
            '预先固定门槛为教师Q4平均MAE至少比预测最优学生低5%，且完整配对轨迹、按家族分层bootstrap的95%改善区间下界为正。','']
    decision=r['distillation_decision'];winner=decision.get('teacher_candidate')
    if winner:
        lines += [f"验证误差最小的有效教师方案为`{winner['model_id']}/{winner['method']}`，MAE={winner['mae']:.6f}，相对预测最优学生改善{winner['gain']:.3f}%，配对95%区间下界{winner['ci_lower']:.3f}%。",'']
    lines += [f"实际是否生成训练教师标签：{'是' if decision['labels_generated'] else '否'}。",'']
    if not decision['labels_generated']:
        lines += ['本次条件下，没有教师达到预设门槛，因此未启动蒸馏训练。该结论限定于这些秒级模拟车流验证前缀，不推定基础模型在其他数据或时间粒度下均无效。','']
    else:
        lines += [f"已生成{decision['training_label_count']}个训练前缀标签，未读取最终集；生成标签尚不等于蒸馏学生完成或闭环队列改善。",'']
    fit_path=ROOT/'chronos3_fit_availability.json'
    if fit_path.exists():
        fit=json.loads(fit_path.read_text(encoding='utf-8-sig'))
        if fit.get('official_finetuning_supported') is False:
            lines += ['## 官方微调接口核对','',
                      '已核对服务器实际安装的Chronos3官方3.0.0实现：`Chronos3Pipeline.fit`直接抛出NotImplementedError，明确不支持fine-tuning。因此按限定停止该微调分支，没有修改库或把零样本结果冒称微调结果。源码与签名证据见`chronos3_fit_availability.json`。','']
    lines += ['基础模型在此作为离线研究对照/教师，不能替代FPGA上的12bit学生实现及闭环控制验收。','']
    (directory/'RESULTS.md').write_text('\n'.join(lines),encoding='utf-8')
    if args.plot:
        import matplotlib;matplotlib.use('Agg')
        import matplotlib.pyplot as plt
        labels=[]
        for row in rows:
            n=row['method']
            if n.startswith('mlp_'):
                labels.append('Forecast-best MLP' if n=='mlp_'+r['best_forecast_student'] else 'Control-selected MLP')
            elif 'chronos-2/' in n:labels.append('Chronos2 median' if 'median' in n else 'Chronos2 integral mean')
            elif 'chronos-3' in n:labels.append('Chronos3 median' if 'median' in n else 'Chronos3 integral mean')
            else:labels.append(n.replace('_',' '))
        fig,ax=plt.subplots(figsize=(12,4.8),layout='constrained')
        bars=ax.bar(range(len(rows)),[x['mean_mae'] for x in rows],color=['#138a70' if x['method'].startswith('mlp_') else '#457b9d' if 'chronos-2/' in x['method'] else '#9467bd' if 'chronos-3' in x['method'] else '#aab4c0' for x in rows])
        for bar,row in zip(bars,rows):ax.text(bar.get_x()+bar.get_width()/2,row['mean_mae']+.007,f"{row['mean_mae']:.4f}",ha='center',fontsize=8)
        ax.set_xticks(range(len(labels)),labels,rotation=16,fontsize=8)
        ax.set_ylabel('Four-horizon mean MAE (vehicles/s)');ax.set_title('Zero-shot foundation teachers and trained students on identical validation prefixes')
        ax.set_ylim(0,max(x['mean_mae'] for x in rows)*1.18);ax.spines[['top','right']].set_visible(False)
        fig.savefig(directory/'teacher_comparison.png',dpi=180);plt.close(fig)
    print('TEACHER_RESULT_SUMMARY_CREATED')


if __name__=='__main__':main()
