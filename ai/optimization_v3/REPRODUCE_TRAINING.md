# V3训练与部署复现

当前部署模型和MPC已在最终评估前冻结。本文件给出重现实验入口；新实验使用另一个输出目录，不能用最终留出得分重新挑选本版参数。

## 1. 训练环境与数据

实际GPU环境：Python3.12.3、NumPy2.3.2、PyTorch2.8.0+cu128、RTX4080SUPER；环境完整记录在两组training_config.json。FP32训练，关闭TF32；定点评估采用FP64整数等价计算，并用CPU int64交叉核对。训练设置为AdamW、学习率0.001、weight_decay0.0001、batch4096、3000步，QAT延续500步。不是72个独立架构，计数为48PTQ+12QAT+8PTQ+4QAT。

以下在Linux GPU环境、`ai/optimization_v3`目录执行；使用已有data和public_data/mixed_v3_data即可，无需重新下载原始大文件。

```bash
# 合成60个候选/延续阶段
python -u train_v3.py --data data --output reproduction/synthetic --steps 3000 --qat-steps 500

# 公开混合12个候选/延续阶段
python -u train_v3.py --data public_data/mixed_v3_data --output reproduction/public --architectures 16:32,128:256 --seeds 101,211 --losses mae,huber --steps 3000 --qat-steps 500
```

训练脚本只接受train/validation角色，不读取final_holdout。原始运行配置、各步日志、每候选模型/最优状态与误差在model_training和public_training。绝对路径是当时运行位置；本地公开数据目录为public_data/mixed_v3_data，服务器运输副本名为public_mixed。

## 2. 选择与硬件导出

预测误差用于生成候选，最终部署由混合验证集的队列成本选择。早期仿射搜索未优于V2，不作为部署。实际MPC比较为3个模型×3个视野×3个终端权重，共27组，记录在mpc_experiment/mixed_validation_results.json；当前配置以FINAL_SELECTION.json为准。

实际选中public_training/candidates/n128_h256_mae_s101/model.json，是PTQ，未蒸馏。当前ROM已导出，复现导出可写入单独目录：

```bash
python export_v3.py --model public_training/candidates/n128_h256_mae_s101/model.json --lanes 128 --output reproduction/export --vectors reproduction/predictor_v3_vectors.txt
```

宽ROM是515×1536bit，lane0占最低12bit。原始34052个参数占408624bit，布局填充382416bit，总内容791040bit；物理M10K数以真实Fitter为准。

## 3. 最终验证分工

Linux上重建独立参考的成本核并复现冻结性能（默认CUDA，输出写另一个目录）：

```bash
g++ -O3 -std=c++17 -shared -fPIC mpc_experiment/mpc_core.cpp -o mpc_experiment/libmpc.so
python final_reference_eval.py --datasets both --output reproduction/final_reference --device cuda
```

`legacy_train.py`是当时上传服务器的ai/train.py内容副本；model_v2.json与mpc_experiment/model_v2_reference.json均来自baseline_v2/model/model.json，供历史对照依赖使用。当前部署仍以model_v3.json为准。

- 全量111例五臂性能：results/final_reference，独立事件等价参考，不是全111例ModelSim。
- 实际RTL：2563预测窗口、2048MPC状态、边界和板级TB，以及19×400秒五臂覆盖；入口为工程scripts/verify.ps1。
- NativeLink与完整器件编译：工程scripts/nativelink.ps1、scripts/build.ps1；实际50MHz约束，沿用既有工具。
- 基础模型研究在foundation_benchmark中独立运行；实际教师未通过预设门槛，未生成教师训练标签。
- 实板下载与最终报告仍待完成；原始输出及退化案例均保留。

本项目禁止一切SHA系列校验。复现通过数值逐项核对、直接文件内容与实际工具运行验证。
