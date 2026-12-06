# MPC独立RTL原型接口与验证

## 1. 状态与适用范围

新增 `rtl/smart_green_mpc.v` 和 `tb/smart_green_mpc_tb.sv`。主集成已增加core MODE5预算接口并连接板级顶层；本文件记录独立模块验证与五臂闭环预检。固定候选为公开混合训练的n128_h256_mae_s101、预测域8/16/32/64秒、控制优化HORIZON=32、TERMINAL_WEIGHT=8。

混合84案例验证中该组合总队列面积1095318，比冻结V2的1200656减少8.773%；synthetic36减少6.760%，public48减少11.829%；最大队列分别从115到103、从69到63。与同MPC的当前流量、MA8对照相比，MLP额外减少9.660%和4.670%。个别配对案例退化仍完整记录。这些是训练/验证上的离线结果，不是最终留出或已上板效果；完整raw JSON为mpc_experiment/mixed_validation_results.json。

## 2. 端口契约

| 端口 | 位宽 | 含义 |
| --- | ---: | --- |
| clk、rst | 1 | 同一系统时钟、同步高有效复位 |
| invalidate | 1 | 最高协议优先级，清ready、取消busy；同拍start或publish也不能发布 |
| start | 1 | 一拍请求，idle时快照所有输入；busy重入取消在途并拒绝该次start，需后续fresh start |
| phase | 2 | 当前普通车辆相位0..3 |
| elapsed | 6 | 当前普通绿已经经过的控制秒数 |
| queue_ew/ns | 各8 | 本次统计快照的两方向队列 |
| forecast_ew/ns | 各32 | 每byte为Q4到达率，低到高依次8/16/32/64秒均值 |
| budget_valid | 1 | 原子发布脉冲，仅一拍 |
| budget_ready | 1 | 结果可接受电平，直到invalidate或下一start |
| budget | 6 | 绝对普通绿预算L，候选15,17,…,45；不是剩余时间 |
| budget_phase | 2 | 与budget同拍发布的相位标签 |
| busy | 1 | 正在计算 |

复位数值budget=15、budget_phase=0、ready=0。invalidate只撤资格、保持旧数值；消费端必须检查ready，不能仅看数字。MPC的LANES固定8，与神经预测器的LANES64/128不是同一配置项，顶层不得把两者混用。

## 3. 算术与未来灯序

Q4分段率为r0=q8，r1=max(0,2q16−q8)，r2=max(0,2q32−q16)，r3=max(0,2q64−q32)。差分可能达510，使用10bit存储。初始队列为queue<<4，未来每步先按当前阶段服务，计算q′=max(0,q+r−32×serve)，把新队列EW+NS累加到成本，再推进该步后的阶段倒计时。

当前绿剩余为max(1,L−elapsed)，之后车辆相位按0→1→2→3循环，黄灯3步、全红1步、后续普通绿15步。最后一步加入8×终端最大队列。每个候选的32bit无符号成本与Python/C++参考完全一致；并列选择较短L。

队列16bit对HORIZON≤64足够：上界255×16+64×510=36720。eta≤8时64步总成本的保守上界2937600，32bit充分。选定32步的上界更低。真实优先/行人/绿互锁、安全时间及恢复序列仍由外部FSM执行，本模块不产生灯信号。

## 4. 流水时间

状态为IDLE→SETUP→RUN→REDUCE，第二组再执行SETUP→RUN→REDUCE，最后PUBLISH。8个lane同时模拟8个L，每拍各推进一个未来秒。每组先setup1拍，RUN32拍，再逐项reduce8拍；两个组共享一个32bit最佳成本比较器，避免8级组合比较链。

从start被接受的上升沿到budget_valid置位：

`2×(1+HORIZON+LANES)+1 = 2×41+1 = 83拍`

ModelSim实际观测为83拍。32步/8lane配置满足120拍约束；若改48步为115拍，64步为147拍，后者不属于当前120拍TB配置。50MHz下83拍为1.66µs。

如果128→256神经预测器用64lane，预测时延1586拍；增加预测输出采样1拍、MPC83拍及控制器采样1拍，预算链约1671拍，可放进2000拍仿真秒。最终集成仍须真实编译与时序核对。

## 5. 集成时序要求

start应来自有效新预测结果，输入队列、相位与elapsed取同一帧内快照。新stats或预测资格撤销时先invalidate，MPC完成前由既有纯逻辑预算兜底。budget只用于普通车辆服务，须同时满足budget_ready和budget_phase与当前车辆相位一致；紧急、一般优先、行人及夜间不被MPC预算改写。

相位不匹配应在消费端拒绝旧结果；不要把持续的phase mismatch直接作为invalidate电平，否则旧标签会阻止新start恢复。若相位在计算中改变，应采用相位变化脉冲取消，下一有效预测再start。当前FSM只在秒使能上换相位，83拍计算可在同一控制秒内完成。

## 6. 独立真实验证

隔离工作库为C:/Users/YonglinBao/AppData/Local/Temp/traffic_green_mpc_20261206，未占主work。ModelSim Intel FPGA Starter10.5b对Verilog RTL与SV TB静态编译均为0错误0警告；实际仿真PASS、0错误0警告。

成功原文：`SMART_GREEN_MPC_PASS checks=407077 scenarios=5 states=2048 candidate_costs=32768 HORIZON=32 ETA=8 latency_cycles=83`。

2048状态包括所有4相位、elapsed0..63、队列0/255、Q4 head0/255、正段差与负段差截0、零成本全并列。每状态同时比较最优L和全部16项候选成本；start后故意扰动live inputs验证快照。协议场景包括idle invalidate、invalidate与start同拍、busy重入取消、恰在publish拍invalidate，以及busy中复位和无陈旧输出。

向量为 `ai/data/mpc_vectors.txt`，每行23个十进制整数：phase elapsed qEW qNS packedEW packedNS expectedL cost_L15 … cost_L45。packed值为unsigned32，TB使用64bit无符号临时值读取。默认CHECK_COSTS=1；若外部文件只有前7列，须设置CHECK_COSTS=0。向量生成器和种子记录在mpc_experiment/generate_mpc_vectors.py与mpc_vectors_manifest.json，不含未来数据。

原始日志及机器汇总保存于mpc_experiment/rtl_verification/。监测次数含逐拍检查，不等于独立用例数。完整工程资源、最终留出测试和实板状态以主集成记录为准。

## 7. 五臂真实MPC闭环预检

`tb/smart_ai_v3_comparison_tb.sv` 默认CONTROL_MPC=1、MPC_HORIZON=32、MPC_TERMINAL_WEIGHT=8、INPUTS128、HIDDEN256、neural LANES128、CLK_PER_SECOND2000。side1/2/3分别实例化独立8lane MPC，读取各自实际队列/相位/elapsed；start为原始预测valid且ready且普通车辆绿，invalidate为新stats或原始预测资格失效。side0为纯逻辑MODE0，side4为冻结V2/MODE3，二者预算端口接0。CONTROL_MPC=0可回到MODE4仿射对照。

预检只取mixed训练源case0/16/32/48/64/80/96/144各前300秒，重编号0..7，共2400逻辑秒；包含六个synthetic家族及公开日1/日2片段，未读final。真实ModelSim运行约4分57秒，得到 `SMART_AI_V3_COMPARISON_PASS scenarios=8 logical_seconds=2400`，0错误0警告。所有五臂独立统计、外部未截断队列、内部饱和影子、车辆守恒、绿15—45秒/黄3秒/全红1秒与帧末MPC完成检查通过。训练源没有注入额外优先或行人请求，本预检不声称覆盖未发生的特殊服务操作。

完整trace为12000行、29列；metrics为40行、保持原26列。trace第27—29列新增adaptive_budget、budget_ready、budget_phase；前26列保持原顺序。active MPC侧own_head/opponent_head为-1，表示多时域规划；side4仍0。预测次数及ready秒数仍统计原始模型资格，不混为MPC事务数。另有actual_green_budget[0:4]层级wire可供调试，未增加CSV列。

在3386个“普通车辆绿且原始预测ready”的MPC帧，独立Python逐项重算当前队列/四head/phase/elapsed成本，最优预算与实际RTL adaptive_budget全部一致；所有ready相位标签一致，且core最终倒计时全部等于有效MPC预算减elapsed（含MODE5高水位守护的对应条件）。这核对了预算被实际控制器采用，而不只是模块产生了输出。

稳定证据目录为 `mpc_experiment/integration_precheck/`，包含precheck.log、ai_v3_trace.csv、ai_v3_metrics.csv、precheck_traces.txt、来源说明及verification_summary.json。隔离源/工作库保留在C:/Users/YonglinBao/AppData/Local/Temp/traffic_v3_mpc_integration_precheck_20261206，主work未占用。
