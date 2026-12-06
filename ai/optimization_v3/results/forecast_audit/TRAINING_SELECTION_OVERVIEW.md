# V3训练与选型总表

| 阶段 | PTQ候选 | QAT候选 | 总候选 | 训练场景 | 验证场景 | 训练窗口 | 验证窗口 | 阶段wall秒数 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| synthetic | 48 | 12 | 60 | 96 | 36 | 274368 | 102888 | 603.465 |
| public_mixed | 8 | 4 | 12 | 192 | 84 | 548736 | 240072 | 110.740 |

72表示V3实际候选数60+12，不把两个基础教师或早期V2重复计入。候选预测误差用于筛候选，最终选择依据mixed队列验证及硬件可实现性，不能称最低预测MAE自动等于最佳控制。

| 公开来源 | 日期 | 角色 |
| --- | --- | --- |
| Jinan/anon_3_4_jinan_real.json | not provided by the benchmark filename; variants are not asserted independent days | external_city_holdout |
| Jinan/anon_3_4_jinan_real_2000.json | not provided by the benchmark filename; variants are not asserted independent days | external_city_holdout |
| Jinan/anon_3_4_jinan_real_2500.json | not provided by the benchmark filename; variants are not asserted independent days | external_city_holdout |
| Hangzhou/anon_4_4_hangzhou_real.json | not provided by the benchmark filename; variants are not asserted independent days | external_city_holdout |
| Hangzhou/anon_4_4_hangzhou_real_5734.json | not provided by the benchmark filename; variants are not asserted independent days | external_city_holdout |
| Hangzhou/anon_4_4_hangzhou_real_5816.json | not provided by the benchmark filename; variants are not asserted independent days | external_city_holdout |
| Xuancheng/data_2023_04_01_type_filtered.json | 2023-04-01 | train |
| Xuancheng/data_2023_04_02_type_filtered.json | 2023-04-02 | train |
| Xuancheng/data_2023_04_03_type_filtered.json | 2023-04-03 | validation |
| Xuancheng/data_2023_04_04_type_filtered.json | 2023-04-04 | temporal_holdout |

Xuancheng4月1/2日用于训练，4月3日用于验证，4月4日仅冻结后时间留出测试；Jinan/Hangzhou6文件仅外部城市测试，不假定变体是独立日。原始连续到达文件保存不变，训练适配窗口和外部追加drain方案分别由其清单定义。

| 基础教师 | 实际运行 | 同3240验证任务积分均值Q4 MAE |
| --- | --- | ---: |
| amazon/chronos-2 | True | 0.22536530671296295 |
| amazon/chronos-3-small | True | 0.25021339699074074 |

Chronos2/C3未超过预设教师门槛，没有启动蒸馏；C3官方fit接口不支持微调的核对另有记录。教师结果和本次最终预测审计的样本范围不同，不把它们放在同一误差排序中混比。
