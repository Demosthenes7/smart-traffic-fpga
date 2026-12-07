# GitHub 发布：VGA V5 与独立 AI V4

本次发布并列包含已交付的 **VGA V5 纯逻辑工程与新版动画界面**，以及继续冻结的 **独立 AI V4 模型、推理和控制实现**。VGA V5 使用 `traffic_smart_vga.qpf` / `traffic_smart_vga`，明确 `ENABLE_AI=0`、`VGA_MODE=1`；原 AI 工程 `traffic_smart.qpf` 保持默认 `ENABLE_AI=1`、`AI_GENERATION=4`、`VGA_MODE=0`。

main 为当前 VGA V5 发布入口；`vga-v5` 保留同版发布分支，`vga-animation-v2` 保留历史动画工作。独立 AI V4 的模型、技术说明和位流继续在仓库中保留。

## VGA V5：工程、位流与真实 RTL 动画

- [最新 VGA V5 位流](output_files/traffic_smart_vga.sof)
- [完整交付包 VGA_V5.zip](deliverables/VGA_V5.zip)
- [新版板上操作说明](VGA_V5_操作说明.txt)
- [故障修正、仿真、资源与时序验证记录](VGA_V5_验证记录.txt)
- [真实 RTL 连续动画查看器](preview/vga-v5.html)：下载仓库后用浏览器打开；四车辆相位及两行人组的动画和帧证据来自实际RTL导出。

![VGA V5：连续圆弧左转的实际 RTL 动画](evidence/revision_20261207_175328/motion/vehicle_phase1_arc_slow.gif)

![VGA V5：南北左转相位与侧栏](evidence/revision_20261207_175328/motion/vehicle_phase3_f57.png)

VGA V5 生成640×480、25.2MHz、60Hz视频；保留已确认的道路、车道箭头和中文侧栏。动画使用32个可见车辆槽和8个行人对象，候车及在途对象保持自己的路线与进度，R72连续圆弧连接左转目标道路。队列按实际越过停止线的事件扣减。普通相位入口锁存15—45秒车辆绿灯预算，运行中SW9改变从下一普通车辆相位生效。

横道按所在位置命名：东西行人是西/东竖向横道，实际南北向走；南北行人是北/南横向横道，实际东西向走。直行车辆与平行行人联动。左转额外先执行8秒行人/清空前缀，再执行车辆绿灯；独立8秒行人服务、公平请求、紧急优先及黄灯/全红/夜间安全过渡继续执行。全部四键消抖，SW0—3选组，KEY0仅在默认组复位；具体映射以V5操作表为准。

完整帧握手的前向数据为69位交通状态加32位控制/请求/确认字段，返回36位对象占用、实际发车和行人服务回执。最终资源为4816 ALM、2671寄存器、96 I/O、362/397 M10K、1 PLL、0 DSP。最终四角TimeQuest最差setup+1.234ns、hold+0.168ns，TNS=0且无未约束路径；800×525时序、640×480有效区的两帧840000采样检查通过。

本轮已交付软件验证和新位流；实板下载与现场观察由用户后续开展。`compile_vga.cmd` 与 `run_vga_sim.cmd` 为V5编译/验证入口。旧 `preview/intersection.html` 继续保留为原电脑预览源码；当前V5动画入口为 `preview/vga-v5.html`。

两版为独立位流：VGA V5 使用362/397 M10K，独立 AI V4 使用154/397 M10K。AI与VGA联合启用尚未实现，联合方案需要另行评估存储结构与资源；本次没有训练、重新选型或改写冻结AI参数。

## 独立 AI V4：冻结发布范围

本次发布冻结的AI V4：128→256→4、34052个参数、12位定点ROM，以及训练、导出、FPGA推理、MA8因果启动和MPC控制实现。模型及控制参数与本地已验证交付版一致，没有追加训练或重新选型。

## 独立 AI V4：模型入口

- `ai/model/model_v4.json`：当前浮点参数与模型约定。
- `ai/model/weights_v4.hex`：实际FPGA宽ROM参数，515×1536bit。
- `ai/optimization_v4/training/candidates/n128_h256_asym15_s619/`：选中模型与checkpoint。
- `ai/optimization_v4/train_queue_predictor.py`、`export_neural.py`：训练与ROM导出。
- `rtl/smart_flow_predictor_v3.v`：通用推理引擎，V4通过WEIGHTS_FILE加载新权重。
- `rtl/smart_forecast_bootstrap_v4.v`：第8—127有效样本使用MA8，第128样本起使用实际NN结果。
- `ai/requirements-training.txt`：训练依赖；实际训练环境Python3.12、Torch2.8.0+cu128。

模型数值与ROM导出只需NumPy；完整训练需要PyTorch和CUDA环境。所有软件性能参考、实际RTL范围和负例见V4 README及verification_summary.json，实板下载和最终报告尚未完成。

最小推理演示，在仓库根目录运行：

```bash
python -m pip install numpy==2.3.2
python ai/optimization_v4/predict_demo.py
```

默认读取两条已冻结RTL参考窗口并逐项核对预测；也可使用`--history arrivals.csv`输入至少128行`EW,NS`整数秒计数。该演示仅加载网络进行数值推理，不运行交通灯控制或训练。

## 独立 AI V4：数据和大型证据

仓库保留训练/验证输入、数据生成和提取代码、来源清单、模型候选结果、完整指标、图表及有限RTL交叉核对CSV。原始上游大JSON、全量性能逐秒trace、预测缓存和大型研究数组保留在本地完整交付包`traffic_smart_AI_V4_queue_2026-12-06.zip`，未直接加入Git历史。指标与实际验证记录不因发布裁剪而重算或筛选。

V3旧接口和数据依赖一并保留。重新筛选V4候选时，`screen_queue.py`应显式传入`--data ../optimization_v3/public_data/mixed_v3_data`，使V3基线按模型重新计算，而非依赖本地未附带的旧forecast缓存。新独立测试的派生输入保存在V4的`quarantine/fresh_*_data`；本轮测试已见，不再作为后续版本的新独立测试。
