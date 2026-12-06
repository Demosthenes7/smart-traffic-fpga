# V4复现入口

源码以traffic_smart目录为准，D:/EDA-work/traffic_smart为本机工具副本。使用既有Quartus17.1、ModelSim10.5b与5CSEMA5F31C6，不调整安装和许可证。

## 1. 已选版本与硬件检查

```powershell
./scripts/build.ps1
./scripts/verify_v4.ps1
./scripts/nativelink.ps1
```

verify_v4默认重跑基础/核心/接口/边界/MPC/板级、V4权重通用预测器、启动器及19例八臂覆盖。通用预测器TB模块名保留smart_flow_predictor_v3_tb，通过明确参数加载weights_v4.hex和predictor_v4_vectors.txt；日志smart_flow_predictor_v4_tb.log记录实际参数。

已完成的本轮组件与覆盖分开运行，源/模型未变时组合验证记录，未为收尾重复长单元。脚本的ReuseCompletedUnits仅用于这种已有明确PASS的情况；默认复现不使用缓存。

## 2. 无GPU的数值复核

在工程根运行；这一步直接比较已保留的实际RTL与独立参考CSV，无需Torch/NumPy：

```powershell
python ai/optimization_v3/verify_v3_trace.py --trace logs/ai_v4_coverage_trace.csv --metrics logs/ai_v4_coverage_metrics.csv --reference-trace ai/optimization_v4/results/coverage_reference/coverage_trace.csv --reference-metrics ai/optimization_v4/results/coverage_reference/coverage_metrics.csv --output ai/optimization_v4/results/coverage_local_verification.json
```

## 3. GPU训练复现

实际环境Python3.12.3、Torch2.8.0+cu128、NumPy2.3.2、RTX4080SUPER。以下以Linux GPU环境的ai/optimization_v4为当前目录，TRAFFIC_V3_ROOT指向同工程ai/optimization_v3。采用新输出目录，保留现有证据。

```bash
export TRAFFIC_V3_ROOT=/path/to/traffic_smart/ai/optimization_v3
python train_queue_predictor.py --output reproduction/initial --steps 2400 --architectures 128:256,32:64 --seeds 307,619 --losses mse,asym15,segment
python build_augmented_data.py
python train_queue_predictor.py --data augmented_data --output reproduction/expanded --architectures 128:256,256:256 --seeds 307,619 --losses mse,asym15,segment --public-fraction 0.5 --steps 3000
```

训练代码只接受train/validation角色，最终集不进入训练。初轮选中n128_h256_asym15_s619，PTQ、非QAT、非蒸馏。原/扩增训练日志、checkpoint、配置及所有候选均保留。

## 4. 冻结事件参考与数据

```bash
g++ -O3 -std=c++17 -shared -fPIC "$TRAFFIC_V3_ROOT/mpc_experiment/mpc_core.cpp" -o "$TRAFFIC_V3_ROOT/mpc_experiment/libmpc.so"
python evaluate_frozen.py --scope all --output reproduction/reference --device cuda
```

软件将优先使用服务器运输目录final_inputs，不存在时使用工程quarantine/fresh_*_data及V3原目录的同一trace/manifest，不替换数据。所有新测试仅在FINAL_SELECTION准入后展开；已有完整派生trace可直接复现，无需再解析大原件。

全量参考性能与实际RTL覆盖分开。参考诊断neural_ready/source/samples三列在前八臂定义，用于实际RTL比较；第8/9软件研究臂只解释其性能指标与预测资格，不将这三列当硬件状态。

大体积原始公开JSON保存在本机quarantine/raw，交付包保留来源URL、提取器、映射、逐入口/聚合数组、全部导出trace及守恒记录。公开输入是计划生成的上游需求适配，非单路口停止线实测。

本项目禁止一切SHA系列校验。文件通过直接内容、数值逐项比较、实际编译与功能验证核对。
