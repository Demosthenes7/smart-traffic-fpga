# AI闭环评估约定

## 1. 输入与配对

`ai/data/control_traces.txt` 每行五个十进制整数：`scenario_id ew ns priority ped`。每行对应一个完整逻辑秒；`ew/ns` 为该秒到达车辆数，范围0—255；`priority` 为4bit请求向量，`ped` 为2bit请求向量。文件不含表头或注释。同一场景须连续排列，场景号变化时两侧同时复位。每场景包含必要空流排空段，排空段同样计入观察时间和队列面积。

`tb/smart_ai_comparison_tb.sv` 同时运行两套真实 `smart_flow_stats + smart_traffic_core`。side0为纯逻辑自适应，side1为连接实际 `smart_flow_predictor` 的AI自适应。两侧同用平峰方案1、自适应开启、相同到达和请求；AI预测采用Q4单位，控制器参数 `PREDICTION_FRAC_BITS=4`。AI侧 `prediction_available` 接 `prediction_ready`，纯逻辑侧接0。

每个逻辑秒提供1000个时钟，控制秒数15/45/3/1/8不缩小。每帧固定16个前置时钟将超过15的到达量拆成至多15辆的多拍token，秒沿提交剩余至多15辆，使真实4bit到达接口可统计0—255辆/秒，并保持秒沿间隔恰为1000拍。16辆/秒外域场景因此会使预测器清历史并退回纯逻辑。没有VCD或波形转储，日志保存逐秒状态和指标。

## 2. 计数与队列定义

每个秒沿前按当时绿灯确定放行能力2辆，然后按 `available=previous_queue+arrival`、`departure=min(available,service)`、`queue=available-departure` 更新独立观察队列。此顺序与真实统计RTL相同：使用沿前灯态，同沿到达参与当秒统计和服务。

观察队列使用64bit计数，不受实际8bit队列255上限影响。`overflow` 根据逐拍token和秒沿服务另行累计实际内部队列饱和所丢弃的车辆数，内部影子队列在每次发布时与真实RTL队列核对。每方向有车辆守恒检查：总到达=总放行+末尾观察队列。方向级模型沿用既有统计的简化条件，不区分直行和左转比例。

`queue_area` 为逐秒服务后观察队列之和，单位辆·秒；总面积为两方向之和。`average_total_queue=queue_area/seconds`。`maxq` 为任一方向曾达到的最大队列，不是两个不同时刻方向峰值之和。`observed_queue_time_per_arrival=queue_area/arrivals` 只表示有限观察窗累计队列时间除以到达量，包含未完成车辆，不称已完成车辆平均延误。

原始结果为 `logs/ai_control_metrics.csv` 和 `logs/ai_control_trace.csv`。逐秒轨迹包括两侧未截断队列、内部队列、状态、相位、服务等级、倒计时、绿灯、预测Q4值、ready和累计放行。

## 3. 比较与安全检查

面积改善率定义为 `(纯逻辑面积-AI面积)/纯逻辑面积×100%`，负值表示AI变差；零基线且AI非零时不定义百分比。所有场景均列出，不省略负收益。脚本同时列全部场景、两侧内部队列均未溢出场景、存在内部队列溢出场景三组汇总，避免用饱和的8bit队列美化结果。

主场景使用可承载的间歇车流；持续高到达作为过载压力场景另列。首轮实际控制采用 `max(实测到达率,预测到达率)` 规则；三种候选策略均只影响普通车辆预算，最小/最大绿、黄灯、全红、行人与优先硬约束仍由状态机执行。

首轮max策略的全部CSV与汇总保存在 `ai/results/initial_max_policy/`。随后比较max、有效预测替代、实测与预测均值三种策略；TB参数 `AI_PREDICTION_MODE=0/1/2` 仅影响AI侧，纯逻辑侧恒为0。`ai/generate_control_sets.py` 在策略评估开始前生成并冻结独立验证流量与最终holdout流量：前者seed2026120611、6场景各900秒，后者seed2026120697、9场景各1800秒；每场景末180秒为零到达排空段。周期、相位、概率由各自独立种子确定，生成过程不读取模型预测或评分。只允许验证集选择策略，最终holdout仅运行选中策略，不用于调参。既有train.py导出数据保持不变。

TB对每逻辑秒检查灯态互斥和已发生转换的持续时间：车辆绿15—45秒、紧急绿15秒、行人绿8秒、黄灯3秒、全红1秒。两个方向行人不得同时绿，行人绿时全部车辆红。每时钟检测控制状态是否在秒沿外变化，并检查预测valid单拍及ready资格。现有核心定向TB仍需独立回归；闭环TB只检查观察窗内已发生的完整状态转换，末尾未结束相位不人为截成完整测试。

## 4. 运行

在工程根目录编译 `rtl/smart_support.v`、`rtl/smart_traffic_core.v`、`rtl/smart_flow_predictor.v` 及本TB，然后以 `smart_ai_comparison_tb` 为顶层运行。ROM默认使用 `ai/model/weights.hex`；输入数据、ROM和logs目录应在运行工作目录可见。可用 `+INPUT=... +METRICS=... +TRACE=...` 覆盖路径。成功标记为 `SMART_AI_COMPARISON_PASS`，任何断言、输入错误或超时均由 `$fatal` 失败退出。

运行 `python ai/analyze_comparison.py --plot` 从真实CSV生成 `ai/results/control_comparison.json`、中文结果说明和对比图。`--plot` 依赖matplotlib，省略时仅需Python标准库。`--scenarios path.json` 可提供场景名称列表或ID到名称映射。图为日志数据绘图，不是ModelSim界面截图。

汇总不同策略时传入 `--policy max/replace/blend`，必须对应实际TB的mode0/1/2；`--metrics`、`--trace` 与 `--output` 为各次运行分开指定，避免覆盖首轮及策略验证证据。清单分别为 `ai/data/policy_validation_manifest.json` 与 `ai/data/final_control_manifest.json`。

## 5. 预测准确度的独立评估

训练/验证/测试应先按完整轨迹分组，再截取最近8秒到未来8秒平均值的窗口，避免重叠窗口泄漏。相同情景下的EW/NS轨迹属于同组。模型、量化位宽与缩放只由训练及验证集决定；独立测试集比较persistence、8秒移动平均、浮点MLP及定点MLP的MAE/RMSE。零车流使MAPE不稳定，因此不作为主指标。闭环收益与预测MAE分别报告，二者不等同。

方法依据：[scikit-learn时间拆分](https://scikit-learn.org/stable/modules/generated/sklearn.model_selection.TimeSeriesSplit.html)、[按组拆分](https://scikit-learn.org/stable/modules/generated/sklearn.model_selection.GroupShuffleSplit.html)、[Forecasting: Principles and Practice](https://otexts.com/fpp3/toolbox.html)。

本次训练实际尝试QAT微调，但六次验证均未优于初始PTQ模型，因此最终部署采用验证集表现更好的PTQ权重。不能把“尝试QAT”写成“最终部署QAT模型”。
