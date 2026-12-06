# FPGA 车流预测器实现契约

本记录描述 `rtl/smart_flow_predictor.v` 的实现接口，属于内部设计记录。模型训练与导出的真实精度、资源和时序结果另以实际运行记录为准。

## 1. 模型与特征

- 结构为 8 输入、16 个 ReLU 隐藏单元、1 个回归输出；东西与南北分别推理，共用同一组 161 个参数和同一个顺序乘法器。
- 每次 `stats_valid` 是完整的一个逻辑秒的两方向到达统计。输入窗口依次为 `flow[t-7] ... flow[t]`，特征按最旧到最新排列。
- 标签为 `(flow[t+1]+...+flow[t+8])/8`，单位辆/秒。网络输入、输出均除以 4；不能将预测标签误写成后 8 秒总车数。
- 支持域为每方向每秒 0—15 辆；任一方向超过 15 时，两方向共同退回逻辑自适应，并重新积累连续 8 个有效样本。

## 2. 整数算术

| 对象 | 整数表示 | 实数解释与运算 |
| --- | --- | --- |
| 权重与偏置 | signed 12 bit | 整数除以 256；偏置进入累加器前左移 8 位 |
| 输入激活 | unsigned 12 bit | `flow << 6`，表示 `flow/4` 的 Q8 值 |
| 隐藏激活 | unsigned 12 bit | `clip((acc+128) >>> 8, 0, 4095)` |
| 乘法操作数 | signed 13 bit × signed 12 bit | 非负激活补 0 再解释为有符号数，避免 2048—4095 被误判为负数 |
| 乘积 | signed 25 bit | 16 位小数，先符号扩展到 32 位再累加 |
| 累加器 | signed 32 bit | 16 位小数；本结构最坏 `16*4095*2048 + 2048*256 < 2^28`，不会溢出 |
| 输出激活 | unsigned 12 bit | 与隐藏层相同的舍入、零下限和 4095 上限 |
| 板级预测 | unsigned 8 bit，4 位小数 | `clip((out_q+2)>>2,0,255)`，实际辆/秒为该整数除以 16 |

各层移位均使用“最近舍入，中点向正无穷”规则。Python 整数参考必须逐层复现，不能使用默认的银行家舍入替代。隐藏层饱和与最终输出饱和分别执行；不能先截断累加器再检查上下限。

## 3. ROM 与工程路径

- 默认 `WEIGHTS_FILE="ai/model/weights.hex"`；每行一个 3 位十六进制数，负数为 12 位二进制补码。
- 隐藏单元 `j` 的权重位于 `9*j + 0..7`，偏置位于 `9*j+8`；输出层 16 个权重位于 144—159，输出偏置位于 160。
- ROM 为 161×12=1932 个有效存储位，通过 `$readmemh` 初始化、单端口同步读取；`ramstyle/romstyle="M10K"` 请求块存储实现。
- ROM 文件是 `$readmemh` 文本格式，不是 Intel HEX 记录格式；不能把文件扩展名相同当作格式相同。
- 工程准备脚本必须把 `ai/model` 文件复制到短路径工程，仿真向量复制到 `ai/data`；只复制 `rtl` 不足以运行推理。
- 普通仿真从工程根目录运行，NativeLink 也必须保证上述相对路径可解析，或通过参数传入已存在的路径。发布包必须包括 ROM。

## 4. 握手与失效

- `prediction_valid` 为一拍结果事件；两方向结果在同一拍更新。
- `prediction_ready` 是当前两方向预测是否可使用的持续状态。每次新 `stats_valid` 到来立即拉低，直到本次两方向推理共同完成。
- 冷启动前 7 个有效样本不启动推理；第 8 个样本加入窗口后启动。之后每个正常样本滚动更新窗口并重新推理。
- 任一方向流量大于 15、或 `busy=1` 时收到 `stats_valid`，均中止当前结果、清空两方向历史、清除 `ready`。该异常样本不计入新的 8 秒窗口。
- 忙时输入与完成同拍时，输入异常处理优先，不能发布旧结果。复位同样清历史和结果资格。
- 无效期间输出数值可以维持前值，核心必须用 `prediction_available=prediction_ready` 限定使用。核心另设两秒超时，防止统计源停止后旧预测无限保留。

## 5. 调度与验证

每个神经元偏置同步读取用 2 拍；每个乘积按读等待、乘法寄存、累加共 3 拍。隐藏层每方向 `16*(2+8*3)=416` 拍，输出层 `2+16*3=50` 拍，两方向共 `2*(416+50)=932` 拍。最后一次累加直接舍入并发布，不另占转换拍。

在 50 MHz 下，计算延迟为 18.64 微秒；现有板级 TB `CLK_HZ=1000` 的一个逻辑秒为 1000 拍，932 拍仍能在下一个样本到来前完成。

`tb/smart_flow_predictor_tb.sv` 从 `ai/data/predictor_vectors.txt` 读取整数参考。每行包含最旧到最新的 8 个输入整数和一个 `expected_q4`，共 9 个十进制整数；每两行分别输入东西和南北。语料至少 2048 行，检查逐位一致、932 拍延迟、冷启动、输出原子性、越界退化、忙时中止及复位恢复。断言监测次数与输入窗口数分别报告。

## 6. 接入旧核心时的注意事项

旧核心采用 `max(当前一秒flow, 最后预测)`，且 `prediction_seen` 只在复位清除。这会阻止预测在车流下降时缩短估计，并让过期大预测长期延长绿灯。它适合作为只增不减的保守需求上界，但不能据此宣称 AI 对平均延迟或排队有改善。

新预测端口为 Q4 辆/秒，旧端口为整数辆/秒，核心必须显式区分。预测只影响普通车辆阶段的需求估计；15—45 秒约束、黄灯、全红、紧急服务与行人硬约束继续由状态机执行。准确率改善和交通控制改善应分别在相同测试流量、相同初始状态下比较。

## 7. 官方依据

Terasic 的 [DE1-SoC 官方规格](https://www.terasic.com.tw/cgi-bin/page/archive.pl?CategoryNo=200&Language=Taiwan&No=869&PartNo=2) 明确使用 5CSEMA5F31C6。Altera 的 [Cyclone V 官方产品表](https://docs.altera.com/api/khub/documents/s60vJiu_kjIh2yag_Ea_yg/content) 列出该 A5 容量档的 32,070 ALM、397 个 M10K 和 87 个可变精度 DSP 块；174 个 18×18 乘法器是其乘法模式容量，不能写成 174 个物理 DSP 块。

官方 [Cyclone V 器件手册](https://docs.altera.com/r/docs/683375/current/cyclone-v-device-handbook-volume-1-device-interfaces-and-integration/x-18-or-18-x-19-independent-multiplier?contentId=N432GFq2FkMpVlkvMPEw6A) 说明每个 DSP 块支持两个 18×18 或 18×19 独立乘法器。这里的 13×12 单乘法器在尺寸上适合该硬件，最终是否映射及占用数量以本工程编译报告为准。

官方 Standard Edition 文档说明 [存储初始化支持 `$readmemh`](https://docs.altera.com/r/docs/683323/18.1/intel-quartus-prime-standard-edition-user-guide-design-recommendations/specifying-initial-memory-contents-at-power-up)、[ROM 类型可指定 M10K](https://docs.altera.com/r/docs/683283/18.1/design-compilation-user-guide-quartus-prime-standard-edition/ram-style-and-rom-style-for-inferred-memory?contentId=16I4qLH2hnc75AmUQ7rc9g)。在线可查版本是 18.1；本机 17.1 随附帮助 `common/help/webhelp/hdl/vlog/vlog_file_dir_multstyle.htm` 已核对支持 `multstyle="dsp"`，`vlog_file_dir_romstyle.htm` 已核对 ROM 样式推断。目标工具最终支持情况由 17.1 实际综合与 ModelSim 10.5b 实际仿真确认，不能把新版网页版本写成本次工具版本。

本次未执行或新增任何 SHA 校验。
