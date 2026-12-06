# AI扩展调研与训练前方案（2026-12-06）

## 1. 要求与资源约束

教师要求离线训练短时车流预测、8—12bit定点参数ROM、FPGA推理、量化误差和LUT/DSP/BRAM资源、与纯逻辑自适应对比。模型只调整普通车辆绿灯预算，15—45秒、黄3秒、全红1秒、行人8秒、紧急15秒仍由原状态机强制执行。

板卡为DE1-SoC的5CSEMA5F31C6。Terasic标明85K逻辑单元、4450Kbit嵌入式存储；Intel产品表列87个可变精度DSP、3970Kbit M10K（4450包括其他存储资源，两者口径不同）。现有主体仅335 ALM、281寄存器、无DSP/块RAM，50MHz时钟。预测每秒才更新一次，适合复用单MAC而非并行大型阵列。无需HPS/Linux/外部内存。

来源：[Terasic规格](https://www.terasic.com.tw/cgi-bin/page/archive.pl?CategoryNo=139&Language=English&No=836&PartNo=2)、[Intel Cyclone V产品表](https://cdrdv2-public.intel.com/714207/cyclone-v-product-table.pdf)。最终资源和时序以本次Quartus完整编译结果为准。

## 2. 数据与方案选择

现有观测是每秒脉冲数；拨码自动输入0—3辆/秒，人工脉冲可增加流量。没有真实道路数据，因此采用明确标注的合成交通轨迹：稳定随机、平台突变、缓慢升降、周期车团、确定性车团、稀疏脉冲与扩展输入。独立轨迹先分训练/验证/测试，再截最近8秒→未来8秒均值窗口。任何窗口不跨轨迹边界，EW/NS同场景不跨集合，测试不用来挑超参数。

采用共享小MLP：8输入→16 ReLU→1输出，两方向各推理一次，161个参数。训练搜索8/16/32隐藏宽度、学习率与随机种子；部署16宽，兼顾可解释性、准确度和加速板级仿真1000拍/逻辑秒。最近值、8秒移动平均、线性回归作为同标签基线。没有图像输入，不采用识别网络；秒级小数据无需Transformer/大型循环模型。训练可在提供的RTX4080 SUPER上批量搜索，推理留在FPGA。

时间序列随机拆重叠窗口会泄漏相邻信息，依据：[scikit-learn时间序列拆分](https://scikit-learn.org/stable/modules/generated/sklearn.model_selection.TimeSeriesSplit.html)、[分组拆分](https://scikit-learn.org/stable/modules/generated/sklearn.model_selection.GroupShuffleSplit.html)。预测评价采用MAE/RMSE，避免零流量时MAPE失效，参见[Forecasting: Principles and Practice](https://otexts.com/fpp3/accuracy.html)。

## 3. 固定点与接口契约

- 输入按flow/4归一化，最近8个完整秒，顺序从最旧到最新。激活unsigned12 Q8，输入整数flow×64；支持flow≤15，超范围清空历史并回退纯逻辑。
- 权重和偏置signed12 Q8。每个隐藏神经元按8个权重、1偏置排列，16×9=144字；末层16权重+1偏置，共161字，ROM为ai/model/weights.hex。偏置在累加前左移8位。
- 两层均采用32bit有符号累加；每层(acc+128)算术右移8，夹到0—4095。输出转换Q4辆/秒：(out_q+2)>>2，夹到0—255。正好半LSB向正无穷舍入，Python与RTL逐位一致。
- prediction_valid为原子发布两方向结果的一拍；prediction_ready表示当前预测可用。新统计开工先清ready，满8样本后发布；异常/忙时输入清历史。core额外限制预测寿命2秒。板级普通配时保留max(最近流量,预测)策略，Q4接口减少整数精度损失。
- 对8/10/12bit量化作验证集比较，12bit部署，再以QAT适应部署舍入。QAT使用伪量化与直通梯度，依据[PyTorch官方QAT说明](https://pytorch.org/blog/quantization-aware-training/)。不依赖专用量化推理库，硬件实现显式整数运算。

## 4. 验证与接受标准

保存搜索表、训练环境、完整checkpoint、浮点与定点误差、按场景预测指标。RTL推理至少2048组整数参考向量，检查冷启动、范围、忙时、reset、valid和两方向。原三套TB回归；新增真实RTL两路闭环回放，同一到达与请求，比较纯逻辑和AI的队列面积、完成量、方向公平和溢出，所有负收益也保留。

主闭环平均输入0.2—0.7辆/秒/方向，持续3辆/秒另列过载；当前服务每绿秒2辆，单方向含清空长期容量低于1辆/秒，不能只测必然饱和的场景。外部未截断队列避免8bit饱和隐去积压。最后真实完整编译、NativeLink、资源时序核对并生成新的AI交付包。实板结果由后续真实下载采证确认。
