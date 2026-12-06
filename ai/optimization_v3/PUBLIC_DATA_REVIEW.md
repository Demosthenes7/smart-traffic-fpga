# 公开交通需求数据适配与训练输入依据

## 1. 已采用的数据

本轮使用原作者公开的CityFlow需求文件，先按实际路网筛选虚拟边界入口，再构造秒级上游外生需求。Xuancheng提供跨日训练与验证，济南、杭州整城保留作外部检验。所有时间序列都保持一秒一bin，不把速度当流量，不通过插值、复制或时间压缩制造秒级记录。

| 数据 | 实际可用内容 | 对本作业的适配判断 |
| --- | --- | --- |
| CoLight济南3×4、杭州4×4 | 已下载每城3份flow及roadnet，共8个JSON；需求时刻为整数秒 | 数据规模较小，但可完整核对入口和几何，适合跨城外部检验；文件变体不当作独立采集日 |
| Xuancheng，Scientific Data 2026，Figshare v5 | 已下载2023-04-01至04-04四天需求及roadnet；原始数据约831.4MB存于D盘 | 多日、可保持时间顺序，作为新增公开需求训练主来源；只采用可证实的边界子集 |
| Caltrans PeMS | 官方常用5分钟flow、occupancy、speed，另有30秒格式说明 | flow单位为辆/5分钟，speed单位mph；不适合作为本课原生秒级到达监督，不把其升采样为“逐秒实测” |

原作者来源：[CoLight数据目录](https://github.com/wingsweihua/colight/tree/master/data)、[Xuancheng论文](https://doi.org/10.1038/s41597-026-06892-2)、[Figshare数据v5](https://doi.org/10.6084/m9.figshare.29925824.v5)、[PeMS官方字段](https://pems.dot.ca.gov/?dnode=pass)。Xuancheng论文说明需求源自AVI记录及路径重建，本轮实际取得的是其CityFlow处理结果，未把它等同于AVI原始逐路段入/出记录。

## 2. 时间和空间语义

CityFlow的startTime/endTime是计划生成时刻，interval单位秒，结束时刻包含在生成区间中。入口堵塞时实际入路可以延后，因此本提取结果称“公开真实交通基准派生的仿真需求”或“scheduled上游外生需求”，不称实际停止线逐秒过车测量。[CityFlow官方格式](https://cityflow.readthedocs.io/en/latest/flow.html)

每条需求只检查route[0]。它必须从virtual交点进入路网，且首段终点直接为有有效信号相位的受控路口。首段以外的所有route道路都不在原生成时刻重复计数，避免忽略中间行驶与信号等待。Xuancheng存在大量内部起始路段，这些记录在严格边界方案中明确排除。

EW/NS依据首段最后一个非零road.points向量的局部x/y方向，优势轴长度至少为另一轴的2倍；斜向不明确者排除。这个坐标映射服务于板上横纵方向，不声称已知真实地理坐标系。每条入口保留起终点、dx/dy、道路ID、首个受控路口、长度和速度元数据，便于复核。

另提供明确标为DERIVED的恒速首段投影：将生成时刻加上polyline长度/min(车道限速,车辆maxSpeed)，再按秒分bin。它没有插入阻塞、加速或排队延迟，不能表述为实现的到达轨迹。训练主线当前采用原scheduled时标；这份投影只作独立适配选项。

## 3. 实际质量与保留范围

| 城市/日期 | 源需求条数 | 严格边界保留条数 | 合格入口 | 聚合EW均值 | 聚合NS均值 | 每方向最大秒数 |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| 济南基础文件 | 6295 | 6295 | 14 | 0.774 | 0.975 | 6/8 |
| 杭州基础文件 | 2983 | 2983 | 16 | 0.667 | 0.161 | 6/3 |
| Xuancheng04-01 | 353923 | 34879 | 46 | 0.235 | 0.169 | 6/5 |
| Xuancheng04-02 | 348951 | 35918 | 46 | 0.239 | 0.177 | 6/5 |
| Xuancheng04-03 | 377322 | 33210 | 46 | 0.234 | 0.151 | 6/4 |
| Xuancheng04-04 | 376841 | 32013 | 46 | 0.231 | 0.139 | 5/5 |

表中均值单位为辆/秒，最大值为EW/NS计数。其余济南、杭州文件的逐项结果见extraction_manifest.json与aggregate_manifest.json。实际所有需求条目都是startTime=endTime、interval=1，startTime为整数秒；只按原记录逐条计数。Xuancheng原文件部分内部起始记录时标可超过86400秒，严格保留的边界子集在四天中均为86400个秒bin，没有跨日尾段混入训练。

逐入口Xuancheng数据约99.3%的秒bin为0，单入口均值约0.008—0.009辆/秒，直接堆积零窗口会夸大样本量。为匹配课程单路口服务容量，进一步在每一原秒内将所有合格边界入口按EW/NS求和，得到约0.37—0.42辆/秒的双方向总需求。这个过程是“公开城市边界需求聚合后用于单路口模拟”的适配，不是原单路口实测。逐入口原数组仍保留，聚合前后总计数守恒。

四天聚合每方向最大值为6，没有任何超过15的协议异常。计数4—6原样保留，未削顶到拨码的0—3主域，也没有再做thinning。所有CoLight聚合最大值为8，亦在现有预测器支持域内。逐文件完整直方图和入口零率已写入元数据。

## 4. 已固定的数据角色

在读取模型或控制效果前固定日期：Xuancheng04-01、04-02为train；04-03为validation；04-04为temporal holdout。济南、杭州全部文件变体作为external city holdout。整个network/date/entrance及其衍生版本继承同一角色，不随机把重叠窗口分到训练和测试。

原始完整24h聚合为 `public_data/aggregates/Xuancheng/*.npz`，数组 `arrivals[second,axis]` 为uint32。逐入口为 `public_data/traces/`，保留原秒计数、道路映射和观测方向mask。没有被选中的方向为“没有选中边界入口”，不等于该路口完整车流确实为0。

闭环评估另按固定的非重叠1800秒区间构造衍生case：前1620秒逐值保留，末180秒人为置零作为排空段。完整24h源数组不改。每case原末180秒车辆数、保留秒区间和人工排空区间均在evaluation_edits.json逐项列出；不能把排空段说成真实无车时段。预测训练读取器应只在有效前1620秒内构造窗口和未来标签。

## 5. 混合训练输入

可直接给现有train_v3.read_split使用的目录为 `public_data/mixed_v3_data/`：

- train：原synthetic96 case＋公开日1/2的96 case，共192 case、345600行。
- validation：原synthetic36 case＋公开日3的48 case，共84 case、151200行。
- 共七类，新增family为public_xuancheng_boundary_aggregate；maximum_input=15，实际最大6。
- 公共case的seed为独立唯一身份号，注明不参与生成原需求；paired_group、日期、秒区间和source URL完整记录。原synthetic的四个非ID列逐项完全一致。

使用现有train_v3.py中实际read_split函数核对，192/84 case、7类、行数、到达总数、零排空、无请求和输入范围检查均通过。未混入日4、济南、杭州或任何既有synthetic final数据；本轮数据工作没有训练模型或读取最终模型效果。

## 6. 复现入口与溯源

1. `public_data/fetch_sources.py`：下载作者文件；大原件存D:/EDA-work/traffic_public_data/Xuancheng，不塞入工程交付。
2. `public_data/extract_public_arrivals.py`：流式读取大JSON，筛几何明确的边界入口，导出逐入口原计数和明确建模的首段投影。
3. `public_data/aggregate_public_arrivals.py`：同秒方向求和并检查守恒；保存原24h数组，另导出train/validation闭环case与排空修改记录。
4. `public_data/mix_v3_training.py`：导出与现有V3读取器兼容的混合训练集；保持原synthetic数值。

source_manifest.json记录源URL、下载日期2026-12-06、实际文件长度、单位、原件位置和许可字段；Figshare API本次license字段为null，CoLight仓库根目录未列出LICENSE/COPYING，按实际状态记录，没有推定为某种许可证。大原件实际831405488字节，另有两城小原件11268448字节。过程未进行任何SHA校验。
