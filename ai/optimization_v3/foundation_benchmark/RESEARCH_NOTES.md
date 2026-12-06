# Chronos离线教师基准的来源与方法

## 1. 官方发布与实际获取

截至2026-12-06，Amazon Science官方仓库README已列出当天发布的Chronos-3，不能将Chronos-2称为当前最新模型。本次使用官方公开ID`amazon/chronos-2`和`amazon/chronos-3-small`，后者对应官方156M档；两模型官方Hugging Face API记录许可均为Apache-2.0。Chronos-2扩展报告为arXiv:2610.41956，早期技术报告为arXiv:2510.15821。

来源：[官方README](https://raw.githubusercontent.com/amazon-science/chronos-forecasting/main/README.md)、[Chronos-2原报告](https://arxiv.org/abs/2510.15821)、[Chronos-2扩展报告](https://arxiv.org/abs/2610.41956)、[Chronos-2模型页](https://huggingface.co/amazon/chronos-2)、[Chronos-3 small模型页](https://huggingface.co/amazon/chronos-3-small)。下载与GPU实际可用性另以`model_availability.json`及运行日志记录。

服务器创建独立`foundation_benchmark/venv --system-site-packages`，从官方PyPI安装`chronos-forecasting==3.0.0`。约束保留系统torch2.8.0+cu128及numpy2.3.2。初始默认阿里云pip索引没有该包，切换官方PyPI解决。服务器直连huggingface.co报网络不可达，保存错误日志后改用hf-mirror.com作公开模型传输镜像；本机已从官方模型API核对模型ID、公开状态与许可。镜像仅改变下载路由，方法身份仍按实际加载的官方ID和参数规模记录。没有主动计算或比对摘要。

## 2. 相同前缀、相同标签

仅使用V3策略验证集36条轨迹。每条轨迹的每个方向，从第128个观测起每32秒取一个128秒前缀；0基锚点为127、159、…、1535。每方向45个前缀，总计3240个预测任务。窗口可重叠，统计重采样单位为完整轨迹，不把3240窗口称为独立交通试验。未来64秒全部位于前1620秒有效输入段，末180秒drain不进入基准标签。

基础模型预测未来64个逐秒到达量，分别计算前8、16、32、64步均值，与相同锚点的真实未来均值比较。大MLP采用60候选中验证预测平均MAE最小者，小MLP为控制选中的`n16_h32_mae_s47_qat`；它们按自身历史长度读取同一前缀的末尾。另列最近值和8秒移动均值。所有误差单位均为辆/秒，提供每跨度MAE/RMSE及家族/轨迹指标。

## 3. 跨窗口泄漏隔离

官方Chronos-3默认启用cross-learning，会让一个batch内不同任务相互传递信息；Chronos-2也支持该选项。较晚锚点的前缀包含较早锚点的未来，因此不能把不同锚点当作可共享上下文的同组任务。

本次输入为`[batch,1,128]`，每个样本一个独立单变量任务，显式`cross_learning=False`。不传未来协变量，也不将不同锚点合组。除源码核对外，先运行一个前缀单独推理、与同方向下一重叠锚点合批、以及反转合批顺序的数值独立性probe；超出浮点容差的合批模式不作为有效基准。实际C3合批数值未满足该严格容差，故有效C3结果固定每次只处理一个前缀（batch_size=1），再核对同一singleton模式下的重复及顺序独立性；首轮失败与诊断均另存。此处理没有根据准确率挑选权重。

依据：[Chronos-2官方pipeline](https://raw.githubusercontent.com/amazon-science/chronos-forecasting/main/src/chronos/chronos2/pipeline.py)、[Chronos-3官方pipeline](https://raw.githubusercontent.com/amazon-science/chronos-forecasting/main/src/chronos/chronos3/pipeline.py)。

## 4. Median与期望的区别

两个官方`predict_quantiles`接口中名为`mean`的返回项实际均取0.5分位，不是算术期望。零膨胀流量的逐秒median可能为0；逐秒median再取时间均值，也不等于未来时间均值的最优median预测。

因此并列评价两种点预测：原生逐步0.5分位，以及原生全部quantile沿概率轴的梯形积分近似期望。积分在0到最小原生分位、最大原生分位到1之间使用常数端点延拓，明确其为近似而非完整分布解析期望。随后按四个跨度取时间平均。原始quantiles及两种原始点预测均保存；物理非负版本将原生分位裁到0后积分，另给8bit Q4接口舍入结果。不会把接口的`mean`字段直接解释为数学期望。

## 5. 蒸馏条件与结果边界

本轮在教师评分前固定蒸馏门槛：教师Q4平均MAE至少优于预测最好的学生5%，并且按家族分层、完整配对轨迹种子bootstrap的95%改善区间下界为正。仅当门槛通过时，才用固定种子2026120699从训练轨迹生成最多16000个前缀教师标签；该步骤不读取最终集，也不等于蒸馏学生已训练完成。未通过则保留教师负结果，不自动进行无收益蒸馏。

这些基础模型只在服务器作离线对照或教师。是否采用其标签、是否降低闭环队列，需后续训练/验证及真实RTL证据决定；基础模型的模型规模和公开榜单成绩不能替代本项目的控制对比，也不声称基础模型直接部署到FPGA。

## 6. 官方微调可用性

用户要求进一步判断一次有上限的C3任务微调。已核对服务器实际安装的3.0.0源码，`Chronos3Pipeline.fit`直接抛出NotImplementedError，明确不支持fine-tuning；记录在`chronos3_fit_availability.json`。因此没有启动该微调，没有修改库补造接口，也不将本次零样本数字表述为微调结果。
