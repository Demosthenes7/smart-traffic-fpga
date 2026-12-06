# Chronos离线教师实际验证结果

本次在独立GPU环境执行公开预训练模型零样本推理，与相同验证前缀的学生和简单基线比较。仅使用V3策略验证集，未读取最终留出集。

验证窗口：36条独立场景轨迹产生3240个单变量预测任务，窗口可重叠；每个前缀128秒，标签为未来8/16/32/64秒平均到达率。学生预测最优候选为`n128_h256_mae_s29_qat`，本轮原控制选中候选为`n16_h32_mae_s47_qat`。

| 方法 | 四跨度平均MAE | 四跨度平均RMSE | MAE8 | MAE16 | MAE32 | MAE64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| mlp_n128_h256_mae_s29_qat | 0.161761 | 0.303878 | 0.183835 | 0.176948 | 0.166937 | 0.119324 |
| mlp_n16_h32_mae_s47_qat | 0.192514 | 0.344374 | 0.207292 | 0.199556 | 0.197454 | 0.165755 |
| persistence | 0.451786 | 0.656317 | 0.375077 | 0.425154 | 0.487539 | 0.519372 |
| moving_average8 | 0.302142 | 0.556648 | 0.269367 | 0.285571 | 0.320390 | 0.333242 |
| amazon/chronos-2/marginal_median_nonnegative_q4 | 0.309289 | 0.488555 | 0.272203 | 0.297782 | 0.332465 | 0.334708 |
| amazon/chronos-2/quantile_integral_nonnegative_q4 | 0.225365 | 0.406614 | 0.228453 | 0.228318 | 0.236420 | 0.208271 |
| amazon/chronos-3-small/marginal_median_nonnegative_q4 | 0.341829 | 0.512399 | 0.299498 | 0.328800 | 0.363252 | 0.375767 |
| amazon/chronos-3-small/quantile_integral_nonnegative_q4 | 0.250213 | 0.429076 | 0.229090 | 0.239680 | 0.263638 | 0.268446 |

单位均为辆/秒。表中的教师点均值按原生边际quantile作概率积分近似、非负截断、再按跨度取时间均值并转换Q4；median列是逐步0.5分位再作时间均值，不是未来均值的median。完整连续值、原生quantiles和各家族/轨迹指标另存JSON与NPZ。

## 实际环境与因果设置

包版本为`3.0.0`，GPU为`NVIDIA GeForce RTX 4080 SUPER`；系统Torch版本仍为`2.8.0+cu128`。公开模型下载传输端点为`https://hf-mirror.com`，模型身份与来源见RESEARCH_NOTES.md。

| 模型 | 参数数 | 参数dtype | 实际批大小 | 推理秒数 | 独立性检查 | 许可 |
| --- | ---: | --- | ---: | ---: | --- | --- |
| amazon/chronos-2 | 119477664 | torch.float32 | 64 | 1.041 | 通过 | apache-2.0 |
| amazon/chronos-3-small | 155645134 | torch.float32 | 1 | 233.645 | 通过 | apache-2.0 |

所有任务显式关闭cross-learning，不提供未来协变量。Chronos3曾出现单窗与合批输出数值差异，诊断和首轮失败保存在`independence_diagnosis.json`及`results_initial_batched_probe/`。有效C3结果采用每次仅一个前缀的canonical singleton运行，并检查重复及顺序独立性。两模型批大小不同，因此上表不是统一吞吐压力下的速度排名。

## 蒸馏决定

预先固定门槛为教师Q4平均MAE至少比预测最优学生低5%，且完整配对轨迹、按家族分层bootstrap的95%改善区间下界为正。

验证误差最小的有效教师方案为`amazon/chronos-2/quantile_integral_nonnegative_q4`，MAE=0.225365，相对预测最优学生改善-39.320%，配对95%区间下界-47.490%。

实际是否生成训练教师标签：否。

本次条件下，没有教师达到预设门槛，因此未启动蒸馏训练。该结论限定于这些秒级模拟车流验证前缀，不推定基础模型在其他数据或时间粒度下均无效。

## 官方微调接口核对

已核对服务器实际安装的Chronos3官方3.0.0实现：`Chronos3Pipeline.fit`直接抛出NotImplementedError，明确不支持fine-tuning。因此按限定停止该微调分支，没有修改库或把零样本结果冒称微调结果。源码与签名证据见`chronos3_fit_availability.json`。

基础模型在此作为离线研究对照/教师，不能替代FPGA上的12bit学生实现及闭环控制验收。
