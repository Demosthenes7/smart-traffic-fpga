# 智能交通灯AI扩展入口

当前为V4：128→256→4风险加权平方损失网络，12位ROM、FPGA推理、MA8有效8秒启动，128秒后使用实际NN结果，MPC32/8保持不变。

- [V4技术与完整对比](optimization_v4/README.md)
- [教师要求覆盖](optimization_v4/REQUIREMENT_COVERAGE.md)
- [新独立合成结果](optimization_v4/results/analysis/fresh_synthetic.md)与[两新日期结果](optimization_v4/results/analysis/fresh_public.md)
- [独立协议](optimization_v4/EVALUATION_PROTOCOL.json)与[冻结记录](optimization_v4/FINAL_SELECTION.json)
- [因果规则验证](optimization_v4/policy_research/CROSS_VALIDATION.md)与[成本树取舍](optimization_v4/decision_research/FOLLOWUP_RESULTS.md)
- [复现入口](optimization_v4/REPRODUCE.md)、[板级比较准备](BOARD_COMPARISON.md)

新合成96主例对自然current/MA8总排队面积改善2.802%/5.468%；新公开两日96块改善13.963%/2.795%。这些为全量冻结事件参考，19例八臂实际RTL另有逐字段验证；合成对current区间跨0，负例和方向差异保留。

硬件9493ALM、13854寄存器、87/87DSP、154M10K，50MHz setup+5.088ns、hold+0.120ns。实板下载和最终报告仍待完成。V3及更早说明仅描述对应历史实现，当前参数为model/model_v4.json及weights_v4.hex。
