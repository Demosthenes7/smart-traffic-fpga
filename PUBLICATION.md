# GitHub发布范围与复现

本次发布冻结的AI V4：128→256→4、34052个参数、12位定点ROM，以及训练、导出、FPGA推理、MA8因果启动和MPC控制实现。模型及控制参数与本地已验证交付版一致，没有追加训练或重新选型。

## 当前模型入口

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

## 数据和大型证据

仓库保留训练/验证输入、数据生成和提取代码、来源清单、模型候选结果、完整指标、图表及有限RTL交叉核对CSV。原始上游大JSON、全量性能逐秒trace、预测缓存和大型研究数组保留在本地完整交付包`traffic_smart_AI_V4_queue_2026-12-06.zip`，未直接加入Git历史。指标与实际验证记录不因发布裁剪而重算或筛选。

V3旧接口和数据依赖一并保留。重新筛选V4候选时，`screen_queue.py`应显式传入`--data ../optimization_v3/public_data/mixed_v3_data`，使V3基线按模型重新计算，而非依赖本地未附带的旧forecast缓存。新独立测试的派生输入保存在V4的`quarantine/fresh_*_data`；本轮测试已见，不再作为后续版本的新独立测试。

## VGA变体

远端已有的VGA界面、资产和历史编译记录继续保留。VGA包装器明确使用ENABLE_AI=0，维持原纯逻辑变体；主工程traffic_smart.qpf默认启用AI V4。VGA历史版本使用362/397个M10K，AI V4使用154/397，联合启用需要另行做存储结构与资源评估，本次不声称已完成AI+VGA联合实现。

本次仅补充条件状态端口以保持VGA兼容，并进行接口/仿真检查；VGA历史SOF和资源记录仍属于2026-12-02的对应版本。本机脚本保留既有D盘工具入口，VGA脚本提供两个已使用工具目录的回退选择。
