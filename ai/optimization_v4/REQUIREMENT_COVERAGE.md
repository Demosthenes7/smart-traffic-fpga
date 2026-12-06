# V4要求覆盖与证据

本表以工程requirements/assignment.docx原件及[逐段审计](../optimization_v3/REQUIREMENT_AUDIT.md)为依据。V4改动集中于AI预测训练与普通自适应预算的启动资格；必做安全FSM没有修改。

| 教师要求 | V4实现 | 实际证据 |
| --- | --- | --- |
| 离线训练短期车流模型 | 128→256→4，8/16/32/64秒标签，非对称平方损失，24个新PTQ候选及闭环选型 | train_queue_predictor.py、training/、augmented_training/、bridge_validation/ |
| 8—12位参数量化 | signed12 Q8权重/偏置，unsigned12 Q8激活，输出Q4接口独立说明 | ai/model/model_v4.json、v4_export.json、results/forecast_audit/audit.json |
| 参数ROM | 34052参数；有效408624bit，宽ROM515×1536=791040bit | weights_v4.hex与当前compiled_weights_v4.mif全部515宽字一致 |
| FPGA乘加、激活和输出推理 | 128逻辑MAC通道复用双方向，1054拍；ReLU/舍入/饱和 | 通用预测器TB加载V4参数，2563窗口逐位一致 |
| 结合预测动态配时 | 32秒MPC提出15—45秒预算；MA8有效8秒启动、NN128秒后接替 | smart_forecast_bootstrap_v4、smart_green_mpc、MODE5核心；板级和八臂RTL实跑 |
| 数据、模型和量化分析 | 日期/随机种子隔离；人工观察段排除标签；冻结后274368/308928窗口审计 | EVALUATION_PROTOCOL、fresh manifests、forecast audit |
| 与纯逻辑比较及资源报告 | 十臂参考含legacy、自然current/MA8、V3/V2、强无NN；同资格消融；真实Fitter/STA | results/analysis/、output_files、verification_summary.json |
| 完整仿真与安全 | 各组件/边界/板级/NativeLink，19×400秒八臂实际RTL，32列逐项相符 | logs/、results/coverage_verification.json |
| 四相位、优先级矩阵、配时表、状态图 | 原主体规则保持，普通绿15—45、黄3/全红1、一般30、紧急15、行人8 | 工程README与smart_traffic_core.v；核心/边界/板级TB |
| 实板操作与观察 | 尚未下载和现场采证 | HardwareDownloadPerformed=false |
| 五部分最终报告、组员及贡献 | 最终Word尚未完成，4—6人大作业完整名单未确认 | 当前技术说明不能代替最终提交报告 |

必做占90%、AI扩展占10%是评分组成；现有覆盖与真实软件证据不等于教师已授予相应分数。常规实验1—8及其报告不在V4修改范围。
