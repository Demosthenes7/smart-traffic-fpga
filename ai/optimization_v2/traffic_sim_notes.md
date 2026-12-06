# 逐秒事件精确模拟器

`traffic_sim.py` 直接复用 `ai/train.py` 的numpy定点参考 `fixed_predict`，不导入torch。模型预测按完整8窗口预计算，保留超过15时双方向历史清空、8窗口冷启动及ready失效时旧数字保持语义。

每个输入秒执行两个有意义的事件：首先在sec_tick用上一份有效统计与此前预测做控制决策，统计用沿前绿灯放行；随后stats_valid发布新统计，普通绿预算先回到纯逻辑值，932拍顺序MAC完成后再由新预测更新预算。跳过的中间时钟不能改变公开相位、阶段、累计流量或最终预算。16拍预发token是非负加法且中间不服务，逐拍饱和等价于先累计预发部分后饱和，再在秒沿加入剩余token并扣减旧绿服务。

状态机包含四车辆相位、紧急/一般请求、黄灯期间锁存、双方向轮询、行人吸收本方向请求、行人后车辆间隔、正常序列恢复、方案安全提交和夜间逻辑。原有9场景中实际覆盖优先、行人及外域回退；未声称这组轨迹覆盖所有可达夜间状态。

在现有最终9场景真实RTL轨迹上，两侧共32400行、648396个字段/指标比较全部一致，0 mismatch。核对包括阶段、相位、服务级别、倒计时、内部与未截断队列、预测Q4、ready、累计放行，以及CSV累计队列面积/溢出/峰值/末队列等指标。核对命令：

```text
python ai/optimization_v2/traffic_sim.py --verify-rtl
```

这证明模拟器可复现当前这组真实RTL轨迹，后续改变策略或RTL仍需对应真实回放确认。搜索阶段不改变安全状态机，仅通过普通绿预算回调试验候选。

## 搜索API

```python
import json
from pathlib import Path
import traffic_sim as sim

cases = sim.load_control_traces(Path('ai/data/policy_validation_traces.txt'))
model = json.loads(Path('ai/model/model.json').read_text())
predictions = {case: sim.predict_sequence(rows[:, :2], model) for case, rows in cases.items()}

def pressure(c):
    # Predictions are Q4. All final budgets are clamped15..45 by Controller.
    numerator = 16*c.own_queue - 8*c.opponent_queue + 8*c.own_prediction_q4 - 4*c.opponent_prediction_q4
    return 18 + ((numerator + 8) >> 4)

area = 0
for case, rows in cases.items():
    result = sim.run_scenario(rows, predictions=predictions[case], ai_enabled=True, policy=pressure)
    area += result['metrics']['queue_area']
```

`BudgetContext` 提供plan、phase、adaptive、queue/flow/prediction_q4双方向元组、prediction_valid、elapsed、mode；另外有own_queue、opponent_queue、own_flow、opponent_flow、own_prediction_q4和opponent_prediction_q4属性。只有普通绿且已有有效预测时使用候选回调；失效、冷启动、非自适应和特殊服务保持原逻辑。

也可传 `budget_callback=func` 使用kwargs形式，函数写成 `func(own_queue, opponent_queue, own_prediction, opponent_prediction, **other)`；同时提供queue_ew/ns、flow_ew/ns、pred_ew/ns、plan、phase、adapt、have_prediction、elapsed。所有预测值均为Q4。原生 `policy(context)` 避免反复构造kwargs，适合大量搜索。

纯逻辑基线用 `ai_enabled=False`，当前AI取大策略用 `mode=0`；已有replace/blend可用1/2。预测与纯逻辑基线可预计算一次，多个参数候选共享。`collect_trace=True` 返回逐秒状态，否则仅生成累计metrics以加快搜索。

## 四臂真实RTL归因对比

新增 `tb/smart_ai_optimization_tb.sv`，原比较TB保持独立。side0为原纯逻辑自适应；side1为pressure+实际MLP；side2为同一pressure+当前秒流量Q4；side3为同一pressure+最近8个完整流量窗口均值Q4。后三侧共用同一实际预测器的valid/ready资格和接受时刻，避免给简单基线额外的零延迟或冷启动优势。

最近8秒均值使用移入本次flow后的8点，Q4值为总和乘2，整数计算精确。任何方向flow>15时双方历史同时清零，重新收满8窗口；所有压力侧在预测不可用时回退既有纯逻辑。三种预测输入在相同normal_budget接口形成差异，队列、状态机、行人、优先和安全时序各侧由独立真实RTL执行。

顶层参数为PRESSURE_BASE_DELTA=-5、PRESSURE_OWN_QUEUE_Q4=16、PRESSURE_OTHER_QUEUE_Q4=16、PRESSURE_OWN_FORECAST=8、PRESSURE_OTHER_FORECAST=8，可用ModelSim `-g参数=值` 覆盖。后三侧指定core.PREDICTION_MODE=3，side0指定0。默认输入 `ai/optimization_v2/data/final_holdout_traces.txt`；`+INPUT`、`+METRICS`、`+TRACE` 可覆盖默认路径。输出 `logs/ai_v2_metrics.csv` 和 `logs/ai_v2_trace.csv`，沿用旧CSV列定义，side范围扩展为0—3。成功标记为SMART_AI_OPTIMIZATION_PASS。运行入口应禁用该TB的 `log -r /*`，TB自身没有波形转储。
