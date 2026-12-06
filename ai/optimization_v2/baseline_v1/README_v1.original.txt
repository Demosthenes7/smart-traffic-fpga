# 第一轮历史技术说明快照

同期源码、参数和报告以旧交付包traffic_smart_AI_2026-12-06.zip为准。当前版本见optimization_v2/README.md；下文相对链接为当时工程路径。

# 智能交通灯的定点车流预测扩展

本扩展根据最近 8 个完整秒的到达流量，预测未来 8 秒的平均到达率，并将预测用于普通车辆绿灯预算。离线训练在 GPU 上完成，FPGA 端执行参数 ROM 读取、定点乘加、ReLU 和结果量化，不使用 HPS、操作系统或外部存储。

模型已经完成离线训练、参数导出、2563 个窗口的 RTL 逐位核对、六套 TB、NativeLink 和最终完整编译。最终留出集上，8 个无内部溢出场景的总队列面积增加 0.2112%，两侧完成量相同；东西车团等部分场景有改善。预测误差、控制效果和硬件实现分别评价，当前尚未进行实板下载或板级测量。

## 1. 预测任务与数据构造

### 1.1 输入与标签

设 `flow[t]` 为第 `t` 个完整秒内的车辆到达数。模型输入按时间先后排列为：

```text
x = [flow[t-7], flow[t-6], ..., flow[t]]
y = (flow[t+1] + flow[t+2] + ... + flow[t+8]) / 8
```

输出单位为辆/秒，表示未来 8 秒的平均到达率。东西、南北方向各自形成窗口，使用同一个模型分别推理。输入与标签均除以 4 后参与训练；统计模块的原始到达计数仍保持整数单位。

### 1.2 合成轨迹

输入来自拨码和按键模拟条件，因此训练数据采用可复现的合成轨迹。七类轨迹覆盖不同的短时变化：

| 类别 | 构造方式 | 主要检验内容 |
| --- | --- | --- |
| 稳定随机 `stationary` | 固定概率的二项到达，0—3 辆/秒 | 稳定平均流量中的随机波动 |
| 平台突变 `steps` | 不同长度的平台及随机非整数均值 | 增流、减流后的响应 |
| 缓慢升降 `ramp` | 三角变化的到达率 | 持续上升和下降趋势 |
| 周期变化 `periodic` | 正弦到达率与离散采样 | 有噪声的周期趋势 |
| 车团 `platoon` | 周期性集中到达并叠加少量扰动 | 短时车团及间歇空流 |
| 稀疏脉冲 `sparse` | 低概率的单次到达事件 | 大量零流量和偶发车辆 |
| 扩展输入 `extended` | 较高幅值的平滑流量 | 超过自动拨码 0—3 辆/秒的输入 |

每条轨迹长 512 秒，先生成并划分完整轨迹，再构造长度 16 的滑动窗口，前 8 秒作为特征、后 8 秒作为标签。每条轨迹产生 497 个窗口，窗口不跨越轨迹边界。

| 集合 | 独立轨迹数 | 窗口数 | 生成种子 |
| --- | ---: | ---: | ---: |
| 训练集 | 384 | 190848 | 100001 |
| 验证集 | 64 | 31808 | 9000001 |
| 预测测试集 | 64 | 31808 | 19000001 |

模型选择只使用训练集和验证集。预测测试集在选择冻结后评价；同一轨迹的重叠窗口不会同时出现在训练和测试集合中。各轨迹窗口数相同，因此总体窗口 MAE 与按轨迹等权的宏平均 MAE 基本一致。

本次监督数据的最大观测流量为 11 辆/秒。硬件接受 0—15 辆/秒，12—15 的输入用于整数运算与边界验证，预测精度属于外推范围；超过 15 则按第 4 节退回逻辑自适应。数据清单见 [dataset_manifest.json](data/dataset_manifest.json)。

## 2. 模型结构与离线选择

### 2.1 共享小型 MLP

网络采用 `8 → 16 ReLU → 1`，参数数目为：

```text
隐藏层：8×16 个权重 + 16 个偏置 = 144
输出层：16 个权重 + 1 个偏置 = 17
合计：161 个参数
```

```mermaid
flowchart LR
    S[每秒东西、南北到达统计] --> H[两方向各8秒历史]
    H --> M[共享8→16→1定点MLP]
    R[161字参数ROM] --> M
    M --> P[两方向Q4预测与有效状态]
    P --> B[普通车辆绿灯预算]
    Q[已发布队列与当前流量] --> B
    B --> F[安全状态机]
    F --> L[车辆与行人灯态]
```

两方向共享参数和运算单元，只分别保存历史输入。每秒一次的输入频率允许顺序复用乘法器，因此选择小型网络即可满足实时性；不需要为每个神经元配置独立乘法器。

### 2.2 搜索、PTQ 与 QAT

训练使用 AdamW，批量大小 4096，每次搜索 1000 步，每 200 步按浮点验证 MAE 保存该次搜索的最佳状态。搜索组合为隐藏宽度 8、16、32，随机种子 11、29，学习率 0.003、0.01，共 12 组。部署宽度在训练前冻结为 16；其他宽度用于比较模型规模，最终在 16 单元候选中按定点 Q4 验证 MAE 选择。

选中模型为隐藏宽度 16、种子 11、学习率 0.01，验证集浮点 MAE 为 0.333267，12 位参数量化及 Q4 输出后的 MAE 为 0.331823。32 单元候选的最佳验证 MAE 为 0.330426，略低于所选模型，但不满足本次冻结的运算规模；16 单元模型不是全部 12 组中误差最低的模型。

在选中模型上继续尝试 600 步量化感知训练（QAT），每 100 步验证一次。六次 QAT 验证中的最佳值为第 400 步约 0.333165，未超过初始训练后量化（PTQ）的 0.331823，因此最终使用 PTQ 权重。该结论由原始训练日志和 `selected_stage="PTQ"` 共同记录。

训练环境为 Python 3.12.3、NumPy 2.3.2、PyTorch 2.8.0+cu128、NVIDIA GeForce RTX 4080 SUPER。12 次搜索计时合计 27.892 秒；包含数据生成、搜索、QAT 尝试、测试评估与模型导出的阶段计时为 30.342 秒，不包含远程连接和文件回传。详细记录见 [training_results.json](results/training_results.json)、[search.csv](results/search.csv) 和 [remote_training.log](results/remote_training.log)。

## 3. 定点表示、参数 ROM 与延迟

### 3.1 量化公式

权重与偏置为 12 位有符号数，具有 8 位小数；激活为 12 位无符号数，同样具有 8 位小数。所有最近舍入均采用“中点向正无穷”，即 `floor(value+0.5)`。

| 运算 | 整数公式或位宽 |
| --- | --- |
| 参数量化 | `clip(floor(parameter×256+0.5), -2048, 2047)` |
| 输入缩放 | `input_q = flow << 6`，表示 `flow/4` 的 Q8 数 |
| 偏置装载 | `acc = bias_q << 8` |
| 乘法 | 无符号激活补 0 后，以 signed 13 bit × signed 12 bit 相乘 |
| 累加 | signed 32 bit，保留 16 位小数 |
| 隐藏层及输出层量化 | `clip((acc+128) >>> 8, 0, 4095)` |
| 板级输出 | `predicted_q4 = clip((out_q+2) >> 2, 0, 255)` |
| 板级输出的物理量 | `predicted_q4/16` 辆/秒 |

偏置先左移 8 位才能与乘积使用相同的小数位。隐藏激活可能超过 2047，因此乘法前补 0，避免把非负激活误作负数。累加上界满足 `16×4095×2048 + 2048×256 < 2^28`，32 位有符号累加器能够容纳最坏情况。

输出网络训练的是 `flow/4`。恢复到以 1/16 辆/秒为单位的 Q4 接口时，换算为 `out_q×4×16/256=out_q/4`；因此使用右移 2 位，不能仅按 Q8 与 Q4 的小数位差右移 4 位。

### 3.2 ROM 布局

[weights.hex](model/weights.hex) 包含 161 个 12 位补码字，每行三个十六进制字符。隐藏神经元 `j` 的 8 个权重位于 `9*j+0..7`，偏置位于 `9*j+8`；输出权重位于 144—159，输出偏置位于 160。有效参数存储量为 1932 bit。

RTL 使用 `$readmemh` 初始化同步 ROM，并指定 M10K 样式。该文件是 `$readmemh` 数据文本，不是带地址记录的 Intel HEX 格式。模型浮点参数、量化契约和训练检查点分别位于 [model.json](model/model.json) 与 [checkpoint.pt](model/checkpoint.pt)。

### 3.3 运算调度

每个神经元先用 2 拍读取并装载偏置，每个权重依次经过 ROM 读等待、乘法寄存和累加，共 3 拍。每方向隐藏层需要 `16×(2+8×3)=416` 拍，输出层需要 `2+16×3=50` 拍；两方向共 932 拍。

在 50 MHz 时钟下，推理延迟为 **18.64 μs**。板级加速仿真的一个逻辑秒为 1000 拍，仍能在下一份每秒统计发布前完成。最后一次累加后两方向结果同时发布，第一方向的中间完成值不会提前送入控制器。

## 4. 预测资格与安全配时

`prediction_valid` 为一拍结果事件，`prediction_ready` 表示当前结果可用于配时。前 7 个有效秒只积累历史，第 8 个有效样本进入窗口后开始推理。每次新统计到来先清除旧预测资格，完成两方向推理后再一起发布。

任一方向输入超过 15、忙时收到新统计、或发生复位，都会清空两方向历史并撤销预测资格；恢复后重新积累 8 个有效样本。核心只接收 `valid` 与 `available` 同时有效的数据，并在第二个后续秒沿撤销过期预测。预测无效时，普通车辆预算使用最近已发布的真实流量与队列。

板级使用 Q4 流率，当前选中的 mode 0 为：

```text
demand_q4 = max(flow×16, prediction_q4)       # 预测有效
demand_q4 = flow×16                         # 预测无效
green = clamp(base + floor(queue/2)
              + floor((2×demand_q4+8)/16), 15, 45)
```

预测只影响普通车辆预算。车辆最小/最大绿灯 15—45 秒、黄灯 3 秒、全红 1 秒、行人通行 8 秒、紧急服务 15 秒，以及优先级和行人公平仲裁，继续由既有状态机决定。关闭 SW9 后按固定方案运行；编译参数 `ENABLE_AI=0` 可用于纯逻辑集成对照。

## 5. 预测精度与量化误差

### 5.1 独立预测测试集

下表针对 64 条独立轨迹、31808 个未来 8 秒均值标签。MAE 与 RMSE 的单位均为辆/秒。线性回归与 MLP 使用相同训练数据；最近值和移动平均直接由输入窗口计算。

| 方法 | MAE | RMSE |
| --- | ---: | ---: |
| 最近一秒值 | 0.451592 | 0.686925 |
| 最近 8 秒移动平均 | 0.399683 | 0.619603 |
| 线性岭回归 | 0.371677 | 0.547379 |
| 浮点 MLP | 0.348137 | 0.493208 |
| 12 位 MLP，输出层 Q8 实数还原 | 0.347043 | 0.493697 |
| 12 位 MLP，实际 Q4 输出 | **0.346644** | **0.494051** |

定点模型的总体 MAE 最低，RMSE 则略高于浮点模型。不同流量形态的排序并不相同：稳定随机场景中移动平均 MAE 为 0.301836，低于 Q4 MLP 的 0.365631；扩展输入中最近值 MAE 为 0.379108，低于 Q4 MLP 的 0.472907。模型的优势主要体现在所测混合分布的整体误差，不能推定所有输入形态均改善。各类别完整指标位于 [training_results.json](results/training_results.json) 的 `test_by_family`。

### 5.2 位宽比较

位宽选择只使用验证集，权重与激活同步改变位宽和小数位，输出均转换为 Q4 辆/秒。

| 参数及激活位宽 | 小数位数 | 验证 Q4 MAE | 验证 Q4 RMSE |
| --- | ---: | ---: | ---: |
| 8 bit | 4 | 0.436329 | 0.593977 |
| 10 bit | 6 | 0.336332 | 0.460835 |
| 12 bit | 8 | **0.331823** | **0.456430** |

12 位方案在本组验证中误差最低，参数量仍只有 1932 bit，因此采用该方案。独立测试集上的量化偏差如下；这里比较的是定点输出与同一模型浮点输出，区别于对未来真实标签的预测误差。

| 比较对象 | MAE | RMSE | 最大绝对误差 |
| --- | ---: | ---: | ---: |
| 输出层 Q8 实数还原与浮点输出 | 0.007169 | 0.008654 | — |
| 实际 Q4 输出与浮点输出 | 0.016103 | 0.019556 | 0.061975 |

## 6. RTL 验证与硬件资源

### 6.1 推理自检

`smart_flow_predictor_tb` 已通过 2563 个窗口的整数参考比较，实测延迟最小值和最大值均为 932 拍，ModelSim 编译与运行均为 0 错误、0 警告。参考窗口包括 2048 个 0—3 范围随机窗口、512 个 0—15 范围随机窗口，以及全 0、全 3、全 15 三个窗口。

四类场景检查逐位输出、冷启动和原子发布，两个方向的越界输入，忙时中止及历史重建，复位中止及恢复。日志中的 2469292 次检查含每拍状态监测，不能解释成同样数量的独立输入用例。对应入口为 [smart_flow_predictor_tb.log](../logs/smart_flow_predictor_tb.log)；普通控制、统计、板级输入、预测资格和闭环配对另有独立 TB。

### 6.2 最终完整编译与同版本对照

下表使用 2026-12-06 冻结版本的两次实际完整编译。纯逻辑参考使用同一版本 RTL 并设置 `ENABLE_AI=0`；AI 版本设置 `ENABLE_AI=1`，因此比较包含当前接口、定点和超时逻辑，区别于较早的主体基线。

| 指标 | 同版本纯逻辑参考 | 最终 AI 版本 | 增量或变化 |
| --- | ---: | ---: | ---: |
| ALM | 338 | 572 | +234 |
| 逻辑组合 ALUT | 607 | 953 | +346 |
| 寄存器 | 291 | 696 | +405 |
| DSP 块 | 0 | 1 | +1 |
| M10K 块 | 0 | 1 | +1 |
| 有效块存储位 | 0 | 1932 | +1932 |
| I/O 引脚 | 67 | 67 | 0 |
| 50 MHz 最差 setup 裕量 | +8.172 ns | +6.244 ns | 均为正 |
| 50 MHz 最差 hold 裕量 | +0.118 ns | +0.167 ns | 均为正 |

ALM 与逻辑组合 ALUT 是 Fitter 中不同的统计项，表中的 ALUT 不包含路由穿越用途。AI 版本映射到 1 个 DSP 块和 1 个 M10K，与顺序共享乘法器和参数 ROM 的结构一致。两版本全部已报告工作角的 setup、hold 裕量均为正，满足本次 50 MHz 约束。上述增量是集成设计启用预测功能的资源差值。

最终 AI 完整编译为 0 错误、6 警告：3 条涉及只读 ROM 的未使用写入端，2 条涉及既有 HEX3 常量输出，1 条为器件功能仿真网表提示。AI 证据为 [Fitter 摘要](../output_files/traffic_smart.fit.summary)、[TimeQuest 摘要](../output_files/traffic_smart.sta.summary) 和 [完整编译日志](../logs/full_compile.log)；纯逻辑对应结果位于 [logic_reference](results/logic_reference/traffic_smart.fit.summary)。

历史主体基线为 335 ALM、281 寄存器；首次 AI 编译为 570 ALM、714 寄存器、setup +6.308 ns、hold +0.151 ns。历史结果位于 `baseline_20261201` 和 `results/initial_max_build`，不作为最终版本的资源数字。

## 7. 闭环控制评价与策略选择

### 7.1 配对方法与指标

闭环 TB 同时执行两套真实 `smart_flow_stats + smart_traffic_core`，AI 侧另外连接实际定点预测器。两侧使用相同流量、请求、复位与平峰方案；每个车辆绿灯秒最多服务 2 辆。观察队列使用 64 位计数，不受核心 8 位队列上限影响，另行统计内部饱和丢弃数量并检查车辆守恒。

主指标为逐秒服务后两方向观察队列之和的累计值，单位辆·秒，记为队列面积 `A`。改善率为 `(A_logic-A_AI)/A_logic×100%`，负值表示 AI 变差。`A/到达数` 只表示有限观察窗内每次到达对应的累计队列时间，不能称为已完成车辆平均延误。直行与左转沿用现有方向级队列模型，不额外估计转向比例。

### 7.2 首轮结果与问题分析

首轮 max 规则测试包含 9 个场景、16200 个逻辑秒，其中 8 个无内部溢出场景的纯逻辑队列面积为 166701 辆·秒，AI 为 173872 辆·秒，改善率 **−4.3017%**。包含过载场景的全部面积改善率为 −0.1052%，总完成量相同。

max 规则只允许预测增大当前需求，对预期下降不作减小处理；低流量时较小的正预测也可能增加绿灯预算，从而把等待转移到另一方向。首轮结果说明，较低的预测 MAE 并不保证该配时映射改善队列。原始指标与逐秒轨迹见 [initial_max_policy](results/initial_max_policy/control_comparison.json)。

### 7.3 独立控制验证集选择

在首轮分析后，固定三个候选：mode 0 取实测与预测的较大值；mode 1 在预测有效时用预测替代；mode 2 取两者均值。独立控制验证集使用种子 2026120611，包含 6 个场景、每场景 900 秒，总计 5400 秒，末 180 秒为排空段。选择指标为全部六场景的未截断观察队列总面积，不按结果筛除场景。

| mode | 融合规则 | 纯逻辑面积 | AI 面积 | 改善率 |
| --- | --- | ---: | ---: | ---: |
| 0 | `max(实测,预测)` | 49058 | **47297** | **3.5896%** |
| 1 | 有效预测替代 | 49058 | 48257 | 1.6328% |
| 2 | 实测与预测均值 | 49058 | 48103 | 1.9467% |

因此冻结 mode 0。该选择在这六个验证场景上成立，不能抵消首轮负收益，也不表示所有交通条件下 max 都优于其他策略。[policy_selection.json](results/policy_selection.json) 记录选择依据；预测模型未利用最终控制留出集重新训练。

## 8. 最终独立验收

### 8.1 留出集与软件验证

最终控制留出集使用独立种子 2026120697，包含 9 个场景、每场景 1800 秒，共 16200 个逻辑秒，覆盖正常间歇流、车团、突增后下降、过载、优先与行人请求及超范围退化。每场景末 180 秒停止到达和新请求，用于观察排空。其参数在策略验证前生成，最终仅运行已选定的 mode 0。

最终六套自检均 PASS，NativeLink 自动调用板级 TB 也得到 PASS：

| 验证对象 | 场景或输入规模 | 结果 |
| --- | --- | --- |
| 支持模块 | 5 场景 | PASS |
| 交通核心 | 14 场景，含固定种子混合输入 | PASS |
| 板级输入及显示 | 5 场景 | PASS |
| 定点预测器 | 4 类场景、2563 个窗口 | PASS |
| AI 接口资格及退化 | 3 场景 | PASS |
| 最终闭环留出集 | 9 场景、16200 逻辑秒 | PASS |
| NativeLink | 实际板级 TB | PASS |

自检汇总为 [simulation_results.json](../logs/simulation_results.json)，NativeLink 记录为 [nativelink.log](../logs/nativelink.log)。闭环逐秒安全监测未发现灯态冲突、已完成相位的持续时间违规或车辆守恒错误。

### 8.2 各场景结果

| 场景 | 纯逻辑面积/辆·秒 | AI 面积/辆·秒 | 面积改善率 | 两侧各自完成量/辆 |
| --- | ---: | ---: | ---: | ---: |
| 稳定低流量 | 17230 | 17121 | +0.633% | 1080 |
| 东西车团 | 20980 | 17745 | +15.419% | 1050 |
| 南北车团 | 28995 | 28342 | +2.252% | 1263 |
| 交替车团 | 20214 | 20939 | −3.587% | 1053 |
| 随机突发 | 25847 | 25879 | −0.124% | 1460 |
| 突增后下降 | 9082 | 10782 | −18.718% | 596 |
| 持续过载 | 6647220 | 6647220 | 0.000% | 3310 |
| 优先与行人请求 | 26417 | 26141 | +1.045% | 1080 |
| 超范围输入与恢复 | 18366 | 20535 | −11.810% | 1014 |

| 汇总范围 | 纯逻辑面积/辆·秒 | AI 面积/辆·秒 | 面积改善率 | 两侧各自完成量/辆 |
| --- | ---: | ---: | ---: | ---: |
| 全部 9 场景 | 6814351 | 6814704 | −0.0052% | 11906 |
| 无内部溢出的 8 场景 | 167131 | 167484 | **−0.2112%** | 8596 |
| 有内部溢出的 1 个过载场景 | 6647220 | 6647220 | 0.0000% | 3310 |

8 个无溢出场景中，两侧均完成全部 8596 辆到达并最终排空；AI 的平均总观察队列由 11.6063 辆变为 11.6308 辆。持续过载场景共到达 9720 辆，两侧各完成 3310 辆，最终观察队列为东西 3170 辆、南北 3240 辆；内部 8 位队列各累计丢弃 6236 辆，该值没有从外部观察队列中删除。

### 8.3 结果解释与实板状态

预测辅助在本次东西车团中减少了 15.419% 的队列面积，但在突增后下降场景中增加了 18.718%。这与 max 融合只能增大需求、不能主动响应下降预测的机制一致；高峰后的历史窗口还包含较大流量时，延长当前方向绿灯会增加其他方向等待。超范围输入期间能够退回纯逻辑，但恢复后的预测配时仍会改变相位轨迹，所以该场景的完整运行结果不必与纯逻辑相同。

最终未溢出汇总略有变差，完成量没有变化。因此，本次结果支持“已实现并验证轻量定点预测链路，部分车团条件下有收益”，不支持“总体排队或通行能力得到改善”。过载场景两侧相同，说明预测没有消除既定放行能力形成的容量限制。最终统计与逐方向指标见 [control_comparison.json](results/control_comparison.json) 和 [control_comparison.md](results/control_comparison.md)。

当前已生成编译通过的 AI 位流，尚未完成大作业实板下载、现场操作与板照记录。上板时需按实际开关车流、冷启动、正常预测、越界退化及优先/行人请求逐项观察；上述性能数字均来自合成车流仿真。

## 9. 内部复现实验入口

### 9.1 运行目录与环境

以下 PowerShell 命令以权威工程根目录为起点。Quartus 与 ModelSim 在短路径工作副本运行，准备脚本复制 RTL、TB、ROM 和输入数据；工作副本不是源码维护位置。现有工具版本为 Quartus Standard 17.1.0.590 与 ModelSim Starter 10.5b。

```powershell
Set-Location 'C:\Users\YonglinBao\Desktop\subjects\3-1\EDA-exp\capstone\traffic_smart'
```

训练需要 NumPy 与 PyTorch；结果绘图另需 matplotlib。下列步骤应按目的分别执行，复核既有结果不需要重新训练。重新训练会更新 `ai/model`、`ai/data` 和 `ai/results` 中同名输出。

### 9.2 离线训练与参数导出

在已配置 Python 3.12、NumPy 和 PyTorch 的环境中执行：

```powershell
python .\ai\train.py --steps 1000
python .\ai\plot_results.py
```

训练脚本自动完成数据生成、12 组搜索、QAT 候选验证、PTQ/QAT 选择、独立预测测试、161 字 ROM 与整数参考窗口导出。已有远程训练连接配置可使用以下入口；它们复用本地配置的连接信息，不在工程中保存密码：

```powershell
python .\ai\remote_job.py start
python .\ai\remote_job.py status
python .\ai\remote_job.py pull
```

### 9.3 ModelSim 回归、完整编译与 NativeLink

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\nativelink.ps1
```

`verify.ps1` 依次运行支持模块、核心、板级、预测器、AI 接口契约及闭环比较六套 TB；任一非零退出、缺少 PASS 或断言失败都会终止。当前默认闭环输入已固定为最终 `final_control_traces.txt`；下一节给出以独立文件名复现的命令。交互式入口分别为 `run_sim.cmd`、`compile.cmd`、`run_nativelink.cmd`。

### 9.4 控制验证与最终留出集回放

重新生成冻结种子的验证和留出输入，并运行三个验证候选：

```powershell
python .\ai\generate_control_sets.py
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\evaluate_policy.ps1
```

仅重放既有数据时省略生成步骤。策略汇总依据各候选 `logs/policy_validation_mode0.csv` 至 `mode2.csv` 的全部六场景面积；最终测试采用已经选定的 mode 0，不再用最终结果挑选策略。

以下命令以独立文件名保存一次最终留出集复现：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\prepare.ps1
Push-Location 'D:\EDA-work\traffic_smart'
& 'D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe' -c -l logs/final_holdout_replay.log -do 'set TB smart_ai_comparison_tb; set SIM_OPTIONS {-gAI_PREDICTION_MODE=0 +INPUT=ai/data/final_control_traces.txt +METRICS=logs/final_holdout_replay_metrics.csv +TRACE=logs/final_holdout_replay_trace.csv}; do scripts/run_tb.do'
Pop-Location
Copy-Item -LiteralPath 'D:\EDA-work\traffic_smart\logs\final_holdout_replay.log','D:\EDA-work\traffic_smart\logs\final_holdout_replay_metrics.csv','D:\EDA-work\traffic_smart\logs\final_holdout_replay_trace.csv' -Destination '.\logs\'
python .\ai\analyze_comparison.py --metrics .\logs\final_holdout_replay_metrics.csv --trace .\logs\final_holdout_replay_trace.csv --scenarios .\ai\data\final_control_manifest.json --policy max --output .\ai\results\final_holdout_replay --plot
```

成功标记为 `SMART_AI_COMPARISON_PASS`。比较场景、秒数与原始 CSV 均由实际回放生成；重复同一留出集只作复现，不构成新的独立测试样本。

### 9.5 证据入口

| 内容 | 文件或目录 |
| --- | --- |
| 训练数据划分 | `ai/data/dataset_manifest.json` |
| 模型参数、契约和检查点 | `ai/model/model.json`、`checkpoint.pt` |
| 参数 ROM | `ai/model/weights.hex` |
| 定点参考窗口 | `ai/data/predictor_vectors.txt` |
| 训练环境、搜索和各类误差 | `ai/results/training_results.json`、`search.csv`、`remote_training.log` |
| RTL 推理通过记录 | `logs/smart_flow_predictor_tb.log` |
| 核心资格和退化检查 | `tb/smart_ai_contract_tb.sv` 及对应日志 |
| 首轮负收益记录 | `ai/results/initial_max_policy/` |
| 三策略验证依据 | `logs/policy_validation_mode*.csv`、`ai/results/policy_selection.json` |
| 最终留出集定义 | `ai/data/final_control_manifest.json`、`final_control_traces.txt` |
| 最终留出集结果 | `ai/results/control_comparison.json`、`control_comparison.md`、`logs/ai_control_metrics.csv`、`ai_control_trace.csv` |
| 首编译资源及时序 | `ai/results/initial_max_build/` |
| 同版本纯逻辑完整编译参考 | `ai/results/logic_reference/` |
| 当前完整编译及仿真汇总 | `logs/compile_result.json`、`logs/simulation_results.json`、`output_files/` |
| 定点实现细节与实际修正 | `ai/rtl_notes.md`、`ai/DEVELOPMENT_RECORD.md` |

技术依据包括 [Terasic DE1-SoC 规格](https://www.terasic.com.tw/cgi-bin/page/archive.pl?CategoryNo=200&Language=Taiwan&No=869&PartNo=2)、[Cyclone V 官方资源表](https://docs.altera.com/api/khub/documents/s60vJiu_kjIh2yag_Ea_yg/content) 及 [Quartus Standard 存储初始化说明](https://docs.altera.com/r/docs/683323/18.1/intel-quartus-prime-standard-edition-user-guide-design-recommendations/specifying-initial-memory-contents-at-power-up)。具体工程行为以当前 RTL、ModelSim 日志和 Quartus 报告为依据。
