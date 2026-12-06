# 智能交通灯控制系统（V4整体排队优化）

当前冻结版本为V4“非对称预测训练＋MA8因果启动＋约束队列MPC”。目标DE1-SoC 5CSEMA5F31C6，50MHz。2026-12-06真实完成Quartus Standard17.1整机编译、ModelSim组件/边界/板级与八臂闭环、NativeLink和独立参考交叉核对。实板下载与最终报告尚未完成。

默认ENABLE_AI=1、AI_GENERATION=4；AI位流为output_files/traffic_smart.sof。[V4技术说明](ai/optimization_v4/README.md)、[教师要求覆盖](ai/optimization_v4/REQUIREMENT_COVERAGE.md)、[最终机器汇总](verification_summary.json)。V1/V2/V3目录与旧交付包作为历史保留。

## VGA路口界面（保留的纯逻辑变体）

新增独立工程 `traffic_smart_vga.qpf`，顶层 `traffic_smart_vga`。双击 `compile_vga.cmd` 完整编译，生成 `output_files/traffic_smart_vga.sof`；`run_vga_sim.cmd` 运行画面、VGA 时序和跨时钟快照自检。原 `traffic_smart.qpf` 和全部 KEY/SW/LED/HEX 操作保持兼容。

板端输出 640×480、25.2 MHz 像素时钟（60 Hz），由 FPGA 自己生成 VGA 信号，不需要电脑向板子发送视频。使用 DE1-SoC VGA 口和支持该时序的有源 VGA→HDMI 转换器。新界面尚未实板验收，不能把编译/仿真结果当成显示器接线和转换器兼容性的验证。

画面取自确认后的路口：等宽车道、按参考 SVG 原始轮廓等比缩放的路面箭头、远端机动车灯、独立行人灯；东西左转绿箭头分别朝下/朝上，南北机动车灯位于各自驶入车道的正对面。道路及中文标签存储为 RGB332 图形 ROM，灯态、剩余秒数、相位/方案编号和队列直接读取原控制器。50 MHz 到像素域使用请求/应答握手，每帧垂直消隐时取得一致快照。右侧待处理值为 `{pending_priority[3:0],pending_ped[1:0]}` 的十进制位图值。

车辆是队列驱动的示意动画：有队列时在对应车道显示最多两辆车，绿灯时运动，左转路径折向出路；原统计只有东西/南北聚合队列，不能表示每条车道的真实车辆数量。底部六段指示相位 0–5（东西直行、东西左转、南北直行、南北左转、东西行人、南北行人）。640×480 板端采用紧凑布局与有限色深，电脑浏览器预览保留原布局与抗锯齿效果。

- `rtl/traffic_scene.v`：同步图形 ROM、灯态合成、数字、车辆动画。
- `rtl/traffic_smart_vga.v`：PLL、完整状态快照、VGA 输出连接。
- `assets/intersection.hex` / `panel.hex`：可直接用于综合的 ROM 内容。
- `assets/road-arrows-reference.svg`：用户指定的路面箭头尺寸和位置参考。
- `preview/intersection.html`：确认后的电脑预览源码（内嵌 ModelSim 历史轨迹，不是实时上板数据）。
- `scripts/export_scene.cjs`：用 Playwright 和 Edge 从确认版界面重建图形 ROM；需安装 Playwright 或设置 `PLAYWRIGHT_MODULE`。
- `scripts/make_panel.py`：使用 Pillow 和微软雅黑重建中文面板 ROM。
- `evidence/board-left-turn.png`：由真实 RTL 仿真逐像素导出的板端画面。

本节的VGA位流与资源属于2026-12-02历史记录；当前AI V4使用独立主工程，VGA包装器保持ENABLE_AI=0，联合AI与VGA尚未实现，详见PUBLICATION.md。

## 打开和复现

- open_quartus.cmd：准备到D:/EDA-work/traffic_smart短路径并打开工程。
- compile.cmd：完整编译并检查新SOF。
- run_sim.cmd：当前V4组件、安全边界、板级及19例八臂RTL覆盖。
- run_nativelink.cmd：Quartus自动启动真实板级TB。
- open_wave.cmd：打开核心自检波形，首次先运行仿真。

本目录是权威工程，D盘仅工具副本。入口逐个运行，仿真前关闭旧波形窗口以释放WLF。QPF为traffic_smart.qpf，顶层traffic_smart，设计Verilog-2001、TB为SystemVerilog。[训练与验证复现](ai/optimization_v4/REPRODUCE.md)。

## GitHub模型入口

当前模型、checkpoint、ROM、训练/导出和推理代码见[发布说明](PUBLICATION.md)；大型原件、全量性能trace和预测缓存保留本地，GitHub提供指标与可复现代码。

## 总体结构与控制接口

```mermaid
flowchart LR
    I[KEY消抖与SW同步] --> F[每秒到达/队列统计]
    F --> N[128→256→4 定点MLP与ROM]
    F --> A[MA8]
    N --> P[因果启动与资格发布]
    A --> P
    P --> M[32秒整数MPC]
    F --> M
    I --> S[安全FSM与优先仲裁]
    M -->|普通绿灯预算| S
    S --> O[灯态 LED HEX]
    S -->|放行反馈| F
```

34052个signed12 Q8参数，128逻辑MAC通道复用双方向，1054拍（21.08μs）；MPC8lane比较16个预算需83拍（1.66μs），另有启动/接口寄存器边界。

前7个连续有效统计秒采用原逻辑；样本8—127采用MA8启动MPC；第128起等待真实NN valid/ready。任向flow>15或统计忙重入清双方向历史且违规样本不seed；历史已满但NN失效时不授预算，核心原有失效/过期回退继续生效。

MPC在15、17、…、45秒中最小化未来32秒双向队列面积＋8倍终端最大队列，同成本取较短预算。双published queue同时≥224时普通自适应预算取45秒；安全FSM最终执行最小绿、黄灯/全红、优先与行人规则。

## 必做功能、配时与仲裁

|功能|实现|
|---|---|
|车辆相位|0东西直行→1东西左转→2南北直行→3南北左转|
|车辆过渡|绿灯15—45秒，黄灯3秒，全红1秒|
|两级优先|KEY1锁存请求；紧急高于一般；紧急绿15秒，一般服务30秒；一般服务满足最小绿后可被紧急抢占|
|行人|双方向pending与轮询；独立8秒，车辆全红；白天两次行人服务间插入车辆相位|
|三套方案|高峰、平峰、夜间黄闪；仅在全红结束安全点提交|
|流量统计|每秒flow/queue/stats_valid；同拍边界到达不丢失，饱和并防止下溢|
|板级|按键20ms消抖、开关两级同步、单时钟使能、67I/O完整分配|

|方案|东西直行|东西左转|南北直行|南北左转|
|---|---:|---:|---:|---:|
|0高峰|30s|20s|20s|15s|
|1平峰|20s|15s|20s|15s|
|2夜间|四组黄灯同步亮1s/灭1s|同左|同左|同左|

SW1:0=3映射平峰。SW9关闭时使用固定配时；自适应打开且无合格MPC结果时使用`clamp(base+floor(queue/2)+2×flow,15,45)`。统计与MPC结果必须有效、未过期且相位匹配；秒使能决定相位结束，原始开关变化不直接切灯。

```mermaid
stateDiagram-v2
    [*] --> ALL_RED: 复位
    ALL_RED --> GREEN: 满1秒 按待处理优先级选择
    GREEN --> YELLOW: 车辆满足最小绿且结束或被抢占
    YELLOW --> ALL_RED: 完整3秒
    GREEN --> ALL_RED: 行人完整8秒
    ALL_RED --> NIGHT: 夜间且无待服务请求
    NIGHT --> YELLOW: 退出夜间或出现请求
```

|当前服务|遇紧急|遇一般|遇行人|
|---|---|---|---|
|普通车辆|满最小绿后黄灯/全红|满最小绿后黄灯/全红|满最小绿后黄灯/全红|
|一般优先|满最小绿后可抢占|等本次一般服务完成|等本次一般服务完成|
|紧急优先|等本次15秒完成|等本次15秒完成|等本次15秒完成|
|行人|等本次8秒完成|等本次8秒完成|另一方向排队|

全红结束按紧急→一般→可服务行人→普通车辆或夜间选择，同级方向轮询。黄灯、全红期间继续锁存请求。额外服务不改变保存的下一个普通相位。pending合并同向请求，持键只形成一次事件；当前行人绿同向新请求视为本次服务，另一方向继续排队。夜间两次行人间至少插入1秒黄闪。行人相位4/5为东西/南北；阶段0/1/2/3为绿/黄/全红/夜间。

## 上板映射

KEY低有效，SW向上为1。

|资源|功能|
|---|---|
|KEY0|复位，异步断言、同步退出|
|KEY1|提交SW2方向优先请求；SW4=0一般、1紧急|
|KEY2|提交SW2方向行人请求|
|KEY3|按下增加1辆车，方向SW3=0东西/1南北；按住另可观察该方向64秒预测|
|SW1:0|0高峰、1平峰、2夜间、3平峰|
|SW2|优先/行人方向，0东西、1南北|
|SW6:5 / SW8:7|每秒自动到达东西/南北0—3辆|
|SW9|1自适应、0固定配时|
|LEDR3:0|四车辆相位绿灯|
|LEDR4|有车辆黄灯|
|LEDR5 / LEDR6|东西/南北行人绿|
|LEDR7 / LEDR8|优先服务/夜间阶段|
|LEDR9|SW9=1且预测就绪时常亮，否则秒心跳|
|HEX1:0|剩余秒数，十进制|
|HEX2 / HEX3|当前相位/生效方案|
|HEX4 / HEX5|常态东西/南北队列，十六进制、超过15显示F；按住KEY3时HEX5:4为所选方向64秒预测Q4字节，除16得辆/秒，未就绪显示“--”|

队列只估计双方向积压，不区分直行/左转；每个车辆绿秒最多服务2辆。核心保留全部红黄绿信号供仿真，板上用四路绿灯、共用黄灯和相位号观察。KEY3兼作到达输入，观察预测时仍会增加1辆，比较两版本须匹配操作。纯逻辑SOF为`ai/results/logic_reference/traffic_smart.sof`，两版均置SW9=1比较；SW9=0关闭整个自适应。[板级对比步骤](ai/BOARD_COMPARISON.md)。

## 当前真实验证

|检查|结果|
|---|---|
|完整编译|0错误6警告，当前SOF6690384字节|
|资源|9493ALM、14669逻辑ALUT、13854寄存器、67I/O、87/87DSP、154/397M10K|
|ROM|34052个有效12bit参数408624bit；515×1536宽ROM791040bit内容；全部宽字与实际编译MIF一致|
|50MHz|最差setup+5.088ns、hold+0.120ns，各分析角正裕量|
|预测器|2563个V4输入窗口双向四头逐位一致，4协议场景，1054拍|
|启动器|13命名场景，112298逐拍检查，1024独立Python帧向量；PASS|
|核心与边界|支持/核心/AI接口/MODE3、4边界/MODE5集成/MPC独立自检均PASS|
|板级TB/NativeLink|5场景，包含8秒MA8、128秒NN和实际MPC接入；均实际PASS|
|八臂RTL预检|8×300秒，19200行32列，与独立参考0差异|
|八臂RTL覆盖|19×400秒，60800行32列；1945600轨迹字段、3800功能字段0差异|
|新测试性能|99合成含3压力＋两新日期96块，十臂3682800行，来自冻结事件参考|
|已见回归|旧V3的111例十臂2106000行，单独标记为regression|

新独立96合成主例总排队面积比自然启动的同MPC当前值低2.802%、比MA8低5.468%；两个新公开日期96块分别低13.963%和2.795%。相对原纯逻辑减少16.573%/22.605%。合成对当前值的95%区间跨0，随机突发等家族、部分方向仍有退化；全部案例与区间保留于V4说明。全量性能参考与19例实际RTL范围分开，监测次数不当作独立案例数。

板级/闭环TB每逻辑秒2000拍，20ms消抖40拍，控制秒数未改；综合顶层仍50MHz。日志分别位于logs/simulation_results_v4.json、ai_v4_coverage_runs.json、nativelink.log，完整性能在ai/optimization_v4/results。

## 文件与待办

RTL包含时基/消抖/统计/显示、参数ROM并行MLP、V4因果启动器、整数MPC、安全核心及板级连接。引脚在board_pins.tcl，时序在SDC，器件/NativeLink在QSF。原始作业和历史合同保留于requirements，2026-12-01合同中的AI预留状态属于历史。

当前模型与ROM为ai/model/model_v4.json、weights_v4.hex；旧V3独立保存在optimization_v4/baseline_v3和旧包。纯逻辑SOF为ai/results/logic_reference/traffic_smart.sof，两版均置SW9=1进行自适应对照，SW9=0关闭整个自适应。[板级操作准备](ai/BOARD_COMPARISON.md)。

后续集中于真实DE1-SoC下载与操作采证、真实软件界面截图、最终五部分Word报告及4—6人完整名单/贡献系数确认。常规实验1—8报告未改动，现有覆盖不等于教师已给分。
