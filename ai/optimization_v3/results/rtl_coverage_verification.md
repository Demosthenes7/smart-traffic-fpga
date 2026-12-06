# 最终19例实际RTL与冻结事件参考交叉核对

使用固定覆盖输入data/rtl_coverage_traces.txt，从相同复位初态独立重算五臂控制器、队列和预测。模型与控制保持FINAL_SELECTION.json不变，没有重新训练、修改参数或删去不利片段。事件参考使用GPU FP64整数等价预测和已独立核对的C++ MPC成本核；实际一侧来自已完成的ModelSim RTL日志。

| 检查 | 数量或结果 |
| --- | --- |
| 覆盖场景 | 19例，每例400个逻辑秒 |
| 五臂逐秒记录 | 38000行 |
| 实际RTL列 | 全部29列，无遗漏列 |
| 逐字段比较 | 1102000项，0差异 |
| 功能指标记录 | 95行 |
| 功能指标字段比较 | 2375项，0差异 |
| 交叉核对结论 | PASS |

逐秒核对包括输入与请求、控制阶段、相位、服务等级、倒计时、车辆/行人绿灯、内外队列、累计放行、两方向原生预测及全部四头总线、预测资格、MPC预算、ready与phase标签。当前流量及MA8在冷启动期间的数值更新与共享N128接受资格一并核对，旧V2保持独立8秒资格。

高水位规则仅作用于普通adaptive车辆绿灯：两个已发布队列均不小于224时预算45秒。参考轨迹中满足该条件的行数为{1: 242, 2: 242, 3: 242}，涉及场景[48]；这些行的预算45及倒计时45−elapsed均成立，实际RTL倒计时与参考完全一致。优先与行人时序继续由状态机决定。

功能指标中的safety_checks未强行要求相等，因为实际RTL按时钟监测、事件参考按逻辑秒监测。其余共同功能字段均逐项比较，双方safety_errors独立要求为0。字段监测次数不作为独立交通场景数。

## 无GPU主机的双CSV复核

本地已保存独立参考CSV，不需要Torch、GPU或C++动态库即可再次比较。以traffic_smart工程为当前目录执行：

```powershell
python ai/optimization_v3/verify_v3_trace.py --trace logs/ai_v3_rtl_trace.csv --metrics logs/ai_v3_rtl_metrics.csv --reference-trace ai/optimization_v3/results/rtl_coverage_reference/reference_trace.csv --reference-metrics ai/optimization_v3/results/rtl_coverage_reference/reference_metrics.csv --output ai/optimization_v3/results/rtl_coverage_local_verification.json
```

主验证JSON为results/rtl_coverage_verification.json；本地双CSV复核JSON为results/rtl_coverage_local_verification.json；独立参考原始CSV及元数据位于results/rtl_coverage_reference/，服务器运行日志和生成元数据位于results/rtl_coverage/。

这19例为预先确定的实际RTL覆盖。全部51例合成与60例公开数据的全量性能仍是独立事件模型参考，不将本次固定覆盖核对改称全111例RTL实跑，也不将软件验证表述为实板结果。
