# V4整体排队优化内部实验记录

本记录保留开发过程。当前方案已冻结、完成独立评价并通过整机准入；最终状态见FINAL_SELECTION.json与工程HANDOFF_AI_QUEUE_V4_20261206.md。

2026-12-06。当前任务由用户授权继续使用既有SSH服务器，针对合成主集不如同MPC当前值、公开需求对MA8优势过小继续优化。禁止SHA；不改普通实验报告。V3成品包与当前活动RTL基线已保存，未用V4覆盖。

## 1. 数据与独立性

原V3最终51合成/60公开已经用于诊断，对V4仅是已见回归，不能再称独立测试。新测试遵循EVALUATION_PROTOCOL.json：96新随机主例+3压力类型，seed_base1210010000；未用公开Apr05/06两日。新合成展开、公开解析/聚合及上传必须等V4 FINAL_SELECTION准入。两日原文件仅下载到quarantine/raw，未解析。原日1/2训练、日3验证；日3的48块在两套验证中相同，只计一次。

独立诊断表明V3的标准参数段比current差2.748%，legacy extended段反好0.483%，因此参数范围不是主要退化解释。扩增仅补覆盖，短突变下的决策与低估偏差仍是主线。

## 2. 已实际运行

服务器隔离目录：`/root/autodl-tmp/traffic_smart_v4_queue_20261206`；只读V3依赖根`/root/autodl-tmp/traffic_smart_v3_capacity_20261206`。认证沿用本机外部私钥，密码和私钥不写工程。

1. 初12网络：原mixed192train/84val，N128H256或N32H64，mse/asym15/segment三损失×seed307/619，2400步、4096batch。
2. 初52闭环：上12+冻结V3，各原输出、Q4+1、5/4尺度、5/4+1。MPC固定T32/eta8，最低128资格，未读final。
3. 扩增数据：384新合成+原公开96=480train，seed910010000；96新合成+原公开48=144val，seed920010000。半数非稳态覆盖V3 legacy extended参数区间；对V4不再称参数OOD。
4. 扩增12网络：N128H256或N256H256，同三损失×两seed，3000步；public/synthetic训练采样各50%，公共历史锚256。
5. 扩增52闭环：同尺度/偏置四项；N256计入256秒真实冷启动，current/MA8/V3仍保留128秒操作基线。
6. 两阶段优胜与扩增N256优胜共3个，跨原synthetic36、新synthetic96、单份public48验证。当前最稳：原训练`n128_h256_asym15_s619`，无输出校准。

## 3. 当前跨验证优胜（不是独立最终分数）

| 组 | 当前候选面积 | 比同MPC current改善 | 比同MPC MA8改善 | 比V3改善 |
| --- | ---: | ---: | ---: | ---: |
| 原synthetic36 | 657828 | 10.359% | 8.645% | 2.525% |
| 新synthetic96 | 2151591 | 4.896% | 3.601% | 2.149% |
| public日3 48 | 412804 | 13.745% | 3.752% | 1.819% |

完整结果分别在queue_screen、queue_screen_augmented、bridge_validation。当前候选不是靠最小MAE选择，N256没有因规模较大而优先部署。

## 4. 并行研究与下一步

- ai_evaluation负责policy_research：126小规则先按train queue筛选，再mixed84验证，含相同预算的强no-NN门控。已冻6条小规则给新优胜模型复用；初V3上3NN:1MA8固定融合略优于纯NN，不能转写为新模型或final结果。
- baseline_review负责decision_research：约10k训练状态、下一秒合法hold/end之后固定后续策略64秒真实需求回放成本，成本敏感浅树选择current/MA8/NN；不把J_roll当全局最优，不把L锁到结束，no-NN去掉全部NN信息重训。
- optimization_data负责协议、quarantine、受freeze保护的fresh合成/公开展开及独立守恒验证。
- root负责网络、跨验证、最终冻结/评估、实际RTL/Quartus/NativeLink、资源与交付更新。

在训练/验证选完后先冻结模型与控制，再开放新测试。所有不利结果保留；最终性能仍需分清全量事件参考、实际RTL、实板。实板下载和最终报告仍未完成。
