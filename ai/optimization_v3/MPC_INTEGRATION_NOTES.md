# MODE5 MPC预算与交通核心集成验证

日期：2026-12-06。新增 `tb/smart_mpc_integration_tb.sv`，实例化当前 `smart_traffic_core` 的MODE5，并连接真实 `smart_green_mpc`（HORIZON=32、TERMINAL_WEIGHT=8、LANES=8）。大部分场景手工注入预算以独立检验接收契约，最后一场景切换到真实MPC输出；不需要运行大预测模型。

## 1. 接口与判断范围

明确连接四个新输入：`adaptive_budget_valid`、`adaptive_budget_available`、`adaptive_budget[5:0]`、`adaptive_budget_phase[1:0]`。旧标量预测与`forecast_ew/ns[31:0]`显式接0；旧预测的valid/available可以产生事件，以检查它们不能替代或刷新MPC预算资格。

测试通过公共状态、灯态、倒计时和`green_budget`判断行为，不复制完整MPC代价函数。相位标记、可用状态、新统计失效与两秒寿命分别验证。只有普通车辆、自适应打开时应用MPC预算；一般／紧急优先、行人、黄灯、全红与夜间仍由原FSM负责。

## 2. 14个定向场景

| 场景 | 主要性质与具体预期 |
| --- | --- |
| 1 | 四个车辆相位逐一先输入错误tag的63秒，再输入匹配tag的27秒；错误tag保持原逻辑，匹配值正确接收 |
| 2 | 输入0／63分别限幅15／45，持续刷新下分别在15／45个逻辑秒结束，并经历完整黄3秒、全红1秒 |
| 3 | valid但available=0不接收；只恢复available而无新valid不能使被拒数据复活；raw预算与tag改变不能替换快照；available下降立即回退 |
| 4 | 新stats_valid作废旧MPC；stats与budget同拍时统计优先；队列4、流量1回退预算24；未发布raw高队列不能改变快照或触发容量守护 |
| 5 | 单独的旧forecast-valid不能产生MPC预算、替换已经接受的29秒预算或复活被撤销的结果 |
| 6 | 首个后续秒沿保持预算，第二秒沿恢复原逻辑；elapsed20且旧预算45时，过期当秒进入黄灯，旧forecast-valid不能延寿一秒 |
| 7 | elapsed20时接受15秒预算，倒计时显示0但不异步变灯，下一sec_tick才进入完整安全过渡 |
| 8 | adapt_enable=0时，即使队列255/255和MPC63也保持固定20秒直行、15秒左转 |
| 9 | (224,223)及(223,224)均不触发容量守护，MPC15仍有效；双方已发布224时强制45；raw未发布升降不能改变守护状态 |
| 10 | 双高水位下紧急请求仍在普通车辆满足15秒后仲裁；紧急服务固定15秒，不受高水位或MPC0/63影响 |
| 11 | 双高水位下行人请求仍在普通车辆满足15秒后仲裁；行人完整8秒，其相位低2位碰巧匹配tag也不能应用MPC；期间紧急等待行人完成 |
| 12 | 一般优先保持30秒，双高水位和MPC0/63均不能改成15或45秒 |
| 13 | 黄灯、全红、夜间状态不接受普通MPC预算影响，夜间退出仍走黄3秒／全红1秒 |
| 14 | 真实MPC在零队列、零预测时所有候选成本相同，按最短值15秒决胜；第83拍发布、核心下一拍接收，只改预算、不异步改状态；规划器失效后恢复20秒逻辑预算 |

容量守护的检查只证明“双方已发布队列≥224、普通adaptive车辆服务时保留45秒”的接口规则，没有把它等同于改变放行速率、消除饱和或增加真实道路容量。MPC、当前值和均值各分支必须继续共用同一MODE5规则，实际闭环收益由对应配对回放另外评价。

## 3. 独立安全监测

每个时钟检查公共信号无未知值、车辆绿互斥、单灯头颜色唯一、行人时车辆全红、夜间灯态；任何阶段／相位／服务变化必须发生在sec_tick。对实际完整退出的阶段检查车辆绿15—45秒、紧急15秒、行人8秒、黄灯3秒、全红1秒。

最终运行观察到19次完整车辆绿退出、2次紧急退出、1次行人退出、20次黄灯退出、41次全红退出。不同场景之间允许复位，复位中断的阶段不伪算成完整时序样本。

## 4. 实际ModelSim结果

使用ModelSim Intel FPGA Starter10.5b，在独立目录`%TEMP%/traffic_smart_mpc_integration_check`创建`work`与`modelsim.ini`，编译当前核心、MPC RTL和新TB；没有使用或修改主工作库。

```text
SMART_MPC_INTEGRATION_PASS checks=16019 scenarios=14
vehicle_exits=19 urgent_exits=2 pedestrian_exits=1
yellow_exits=20 red_exits=41 real_mpc_latency=83
Errors: 0, Warnings: 0
```

三个源文件编译以及最终仿真均为0错误0警告。完整日志为`C:/Users/YonglinBao/AppData/Local/Temp/traffic_smart_mpc_integration_check/integration.log`，宏为同目录`run_integration.do`。16019是断言和逐时钟检查次数，独立命名场景为14个。

本次未发现需要修改核心的失败，未改活动RTL或主仿真库，未进行任何SHA校验。本测试验证预算集成与安全边界；MPC内部候选成本的2048状态／32768成本检查、重预测模型整数验证和最终完整闭环实验各有独立职责。
