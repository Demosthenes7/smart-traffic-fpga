# V3参数化预测器硬件方案与实际烟测

## 1. 已实现架构

采用神经元并行的单隐藏层网络，INPUTS可选16/32/64/128，HIDDEN可选32/64/128/256，LANES可选16/32/64/128。EW/NS共享同一组权重和计算引擎，串行计算。四个输出对应未来8/16/32/64秒平均到达率。

文件为 `rtl/smart_flow_predictor_v3.v` 和 `tb/smart_flow_predictor_v3_tb.sv`。默认INPUTS=64、HIDDEN=128、LANES=32。V2活跃实现保持独立。该架构每lane同时处理一个神经元，每拍广播一个输入feature，独立累加该神经元点积，不需要跨lane加法树。

器件任务基线为32,070 ALM、87可变精度DSP、397 M10K，既有整机约675 ALM、1 DSP、1 M10K。更大网络扩大历史和预测容量，最终模型按独立验证闭环队列效果选择；综合资源须由Quartus17.1完整编译确认。

## 2. 同步ROM精确布局

设B=ceil(HIDDEN/LANES)。权重ROM深度为 `B*(INPUTS+1)+(HIDDEN+1)`，字宽为 `LANES*12`。lane0位于最低12bit，lane1位于bit23:12，以此类推。每个hex行恰为LANES*3个字符，signed12系数以补码拼接。

隐藏层第block块的feature行地址为 `block*(INPUTS+1)+feature`，feature范围0..INPUTS-1；lane存W1[block*LANES+lane][feature]。该块bias地址为 `block*(INPUTS+1)+INPUTS`。超出HIDDEN的补齐lane写0。

输出层基址为 `B*(INPUTS+1)`。feature范围0..HIDDEN-1，第feature行lane0..3分别存四个输出的W2[o][feature]，其余lane写0；输出bias位于基址+HIDDEN，lane0..3为b2，其他0。

ROM为一份同步宽只读存储，使用 `$readmemh` 初始化，读输出寄存器不复位，Quartus自动切分M10K。默认文件 `ai/model/weights_v3.hex`。默认64/128/32配置为389行、384bit，每行96个hex字符；最大128/256/128为515行、1536bit，每行384个hex字符。权重总参数分别为8836与34052，宽ROM末层lane填零带来物理存储开销。

M10K支持256×40和512×20等单端口ROM形状，因此资源不能只按有效参数总bit数估算，应包含带宽与padding。[官方M10K配置表](https://docs.altera.com/r/docs/683375/current/cyclone-v-device-handbook-volume-1-device-interfaces-and-integration/embedded-memory-configurations)

## 3. 流水及精确延迟

每块执行BIAS_PRIME一拍、BIAS_LOAD一拍、FEED输入长度K拍、FLUSH三拍。同步ROM读在FEED第k拍产生weight[k]，同拍寄存activation[k]；下一拍寄存product[k]，再下一拍加入累加器。最后一条feature经过两级乘积/累加排空后，第三个FLUSH拍量化并写回，故每块严格K+5拍。

单方向执行B个隐藏块和一个输出块，双方向从最后历史样本被接受到prediction_valid的延迟为：

`LATENCY = 2 * (B*(INPUTS+5) + (HIDDEN+5))`

| INPUTS | HIDDEN | LANES | 双方向实际/公式拍数 | 50MHz时间 | 备注 |
| ---: | ---: | ---: | ---: | ---: | --- |
| 16 | 32 | 16 | 158 | 3.16µs | 已实际烟测 |
| 64 | 128 | 32 | 818 | 16.36µs | 已实际烟测，模块默认 |
| 128 | 128 | 64 | 798 | 15.96µs | 公式，未在本轮烟测 |
| 128 | 256 | 64 | 1586 | 31.72µs | 公式，适合2000拍仿真秒 |
| 128 | 256 | 128 | 1054 | 21.08µs | 已实际烟测 |

大版无需硬挤进1000拍；五臂TB默认每秒2000拍，全部控制秒数保持15/45/3/1/8。真实板级50MHz每秒50,000,000拍，推理吞吐充足。若板级时间基参数也改为2000，20ms消抖须相应变为40拍。

## 4. 定点位宽与溢出边界

流量输入按flow/4归一化，raw flow左移6位得到Q8激活。权重/bias为signed12bit Q8，ReLU激活为unsigned12bit。激活补0变成signed13bit，与signed12bit权重形成25bit乘积。乘积先符号扩展到32bit，bias符号扩展后左移8位，累加器统一为signed32bit、16个小数位。

对最大fan-in256，极端负和下界为 `-256*4095*2048-2048*256=-2147483648`，恰为signed32最小值。极端正和上界为 `256*4095*2047+2047*256=2146435072`，加量化舍入128后仍小于signed32最大值。因此限定HIDDEN≤256、activation≤4095及signed12系数时32bit可容纳全部中间同号部分和，超过这些范围须重新证明。

量化为 `(acc+128)>>>8` 后饱和到0..4095，保留半整数向正无穷舍入。输出是预测mean(flow)/4的Q8，公开Q4到达率为 `(output_q8+2)>>2` 后饱和到255。四时域打包输出 `forecast_ew/ns[31:0]`，最低byte为8秒，再依次16、32、64秒；legacy `predicted_ew/ns` 始终等于最低byte。

## 5. 资源取舍

每lane有一个13×12乘法器和独立signed32累加器。Cyclone V的一个可变精度DSP支持两路18×19独立乘法；32lane具备16块DSP打包条件，64lane具备32块条件，128lane具备64块条件。最终打包与累加映射须实际编译验证，128lane若每lane各占一DSP会超过87块容量。[官方乘法配置](https://docs.altera.com/r/docs/683375/current/cyclone-v-device-handbook-volume-1-device-interfaces-and-integration/multipliers)、[SE A5 DSP资源](https://docs.altera.com/r/docs/683375/current/cyclone-v-device-handbook-volume-1-device-interfaces-and-integration/resources)

初步ROM形状估算：64/128/32约20 M10K；128/128/64约39块；128/256/64约78—80块；128/256/128约117—154块。实际系数常量、零padding及映射形状会影响结果。最终使用大模型但LANES=64，可在2000拍内完成128/256并降低DSP/ROM带宽压力；增加LANES只改变推理时延，不改变预测精度。

ALM包含历史缓存、隐藏激活、乘积/累加寄存器、输入广播多路器及FSM。本文不把估算当作综合数字；最终必须报告完整编译的ALM、寄存器、DSP、M10K与50MHz setup/hold。

## 6. 协议与实际烟测

需收满INPUTS个有效完整秒窗口才推理。任一方向flow>15或busy时收到新stats会清双方历史与ready，取消所有在途结果；普通运行回退纯逻辑。最终八个数值算完后原子提交一次valid，ready保持有效，数值在无新结果时保持。复位清所有结果、历史和流水valid。

隔离ModelSim10.5b工作库位于 `C:/Users/YonglinBao/AppData/Local/Temp/traffic_v3_predictor_20261206`，没有改主work。RTL按Verilog编译、TB按SystemVerilog编译，静态结果均0错误0警告。每个配置使用2048条单独构造的整数参考窗口、EW/NS相邻配对为1024次双方向推理，八个Q4输出逐位比较。

- 16/32/16：SMART_FLOW_PREDICTOR_V3_PASS，431154次监测检查，158拍。
- 64/128/32：PASS，2036985次监测检查，818拍；有效日志为 `default_run/smoke_n64_h128_l32.log`。
- 128/256/128：PASS，2851473次监测检查，1054拍；日志为 `smoke_n128_h256_l128.log`。最大配置的自建系数还覆盖signed32负边界、正边界和输出饱和。

以上是数据路径和协议烟测，系数不是最终训练模型。四个场景包括窗口参考、超范围清历史与重新冷启动、恰在完成拍收到busy输入的优先取消、busy中复位。监测次数不等于独立用例数。根目录早期同名default日志因测试夹具被覆盖而作废，默认配置的有效PASS以default_run子目录为准。

TB参数WEIGHTS_FILE/VECTORS_FILE可覆盖；默认向量为 `ai/data/predictor_v3_vectors.txt`，每行INPUTS个最旧到最新整数feature，随后四个Q4参考输出。默认至少2048行，允许末尾单条复制到另一方向配对。最终训练模型导出后必须再跑这份真实TB，不能用本次自建系数PASS代替训练ROM验证。

## 7. 五臂闭环接口

新增 `tb/smart_ai_v3_comparison_tb.sv`：side0原纯逻辑；side1 V3四时域+mode4；side2同新策略当前流量四head复制；side3同新策略MA8四head复制；side4真正旧V2预测器、8秒冷启动及冻结压力参数[-8,8,0,16,12]。两预测器共享stats0到达流量，队列/控制器各自独立。side1—3共用V3资格，side4保持独立资格。

默认CLK_PER_SECOND=2000。INPUTS/HIDDEN/LANES、五个PRESSURE参数、OWN_HEAD/OTHER_EVEN_HEAD/OTHER_ODD_HEAD均可-g覆盖；side4压力参数始终冻结。输入默认 `ai/optimization_v3/data/final_holdout_traces.txt`；输出 `logs/ai_v3_metrics.csv`（旧26列，side0..4）与 `logs/ai_v3_trace.csv`（旧22列加两个packed unsigned32字段及own_head/opponent_head，共26列）。旧scalar预测列仍为head0，实际选择由packed字段及head元数据说明。

该TB已在隔离库静态编译0错误0警告，待core新增packed接口及mode4后完整elaborate与闭环运行。入口脚本必须对其禁用全量 `log -r /*`。成功标记为SMART_AI_V3_COMPARISON_PASS。
