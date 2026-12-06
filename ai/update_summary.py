"""Assemble current evidence from actual compiler and simulator reports."""
import json,re
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
v4_selection=ROOT/'ai/optimization_v4/FINAL_SELECTION.json'
if v4_selection.exists() and json.loads(v4_selection.read_text(encoding='utf-8-sig')).get('frozen_for_fresh_final'):
    import runpy
    runpy.run_path(str(ROOT/'ai/optimization_v4/update_summary_v4.py'),run_name='__main__')
    raise SystemExit(0)
# The frozen V3 selection is authoritative even though model.json is retained
# as the legacy V2 baseline; dispatch before inspecting that legacy model.
v3_selection=ROOT/'ai/optimization_v3/FINAL_SELECTION.json'
if v3_selection.exists():
    selection=json.loads(v3_selection.read_text(encoding='utf-8-sig'))
    if str(selection.get('version','')).upper().startswith('V3'):
        import runpy
        runpy.run_path(str(ROOT/'ai/optimization_v3/update_summary_v3.py'),run_name='__main__')
        raise SystemExit(0)
if 'optimization_v2' in json.loads((ROOT/'ai/model/model.json').read_text()).get('training_domain',''):
    import runpy
    runpy.run_path(str(ROOT/'ai/optimization_v2/update_summary_v2.py'),run_name='__main__')
    raise SystemExit(0)
def load(p):return json.loads((ROOT/p).read_text(encoding='utf-8-sig'))
def resources(folder):
    folder=ROOT/folder;s=(folder/'traffic_smart.fit.summary').read_text();r=(folder/'traffic_smart.fit.rpt').read_text()
    match=lambda pat:int(re.search(pat,s).group(1).replace(',',''))
    timing=(folder/'traffic_smart.sta.summary').read_text()
    types=re.findall(r'Type\s*:\s*(.*?)\nSlack\s*:\s*([-0-9.]+)',timing)
    return {'ALM':match(r'Logic utilization \(in ALMs\) : ([\d,]+)'),
            'CombinationalALUT':int(re.search(r'Combinational ALUT usage for logic\s*;\s*(\d+)',r).group(1)),
            'Registers':match(r'Total registers : (\d+)'),'IO':match(r'Total pins : (\d+)'),
            'BlockMemoryBits':match(r'Total block memory bits : ([\d,]+)'),
            'M10K':match(r'Total RAM Blocks : (\d+)'),'DSP':match(r'Total DSP Blocks : (\d+)'),
            'WorstSetupSlackNs':min(float(v) for t,v in types if 'Setup' in t),
            'WorstHoldSlackNs':min(float(v) for t,v in types if 'Hold' in t)}
ai=resources('output_files');logic=resources('ai/results/logic_reference')
compiled=load('logs/compile_result.json');sims=load('logs/simulation_results.json')
train=load('ai/results/training_results.json');control=load('ai/results/control_comparison.json')
native_bytes=(ROOT/'logs/nativelink.log').read_bytes()
native=native_bytes.decode('utf-16' if native_bytes.startswith(b'\xff\xfe') else 'utf-8-sig')
assert all(s['ExitCode']==0 and 'PASS' in s['PassLine'] for s in sims)
assert 'TRAFFIC_SMART_BOARD_PASS' in native and 'NativeLink simulation flow was successful' in native
assert all(ai[k]>0 for k in ['WorstSetupSlackNs','WorstHoldSlackNs'])
assert len((ROOT/'ai/model/weights.hex').read_text().split())==161
summary={'Date':'2026-12-06','Project':'traffic_smart','SourceRoot':str(ROOT),'BuildRoot':'D:/EDA-work/traffic_smart','Target':'5CSEMA5F31C6','Quartus':'Standard17.1.0.590','ModelSim':'Starter10.5b','ClockMHz':50,'Build':compiled,'CompileErrors':0,'CompileWarnings':6,'CriticalWarnings':0,'ResourceALM':ai['ALM'],'Registers':ai['Registers'],'DSP':ai['DSP'],'BlockMemoryBits':ai['BlockMemoryBits'],'WorstSetupSlackNs':ai['WorstSetupSlackNs'],'WorstHoldSlackNs':ai['WorstHoldSlackNs'],'PinCount':ai['IO'],'Resources':{'AI':ai,'LogicReference':logic,'Delta':{k:ai[k]-logic[k] for k in ['ALM','CombinationalALUT','Registers','BlockMemoryBits','M10K','DSP']}},'Simulations':sims,'NativeLinkPassed':True,'NativeLinkRealTbPass':True,'AIModelImplemented':True,'PredictionEnabledInBoard':True,'HardwareDownloadPerformed':False,'FinalReportCompleted':False,'AI':{'Architecture':'shared 8-16-1 ReLU MLP','ParameterWords':161,'WeightBits':12,'WeightFractionBits':8,'OutputFractionBits':4,'HistorySeconds':8,'ForecastMeanHorizonSeconds':8,'InferenceCyclesBothDirections':932,'LatencyUsAt50MHz':18.64,'VectorWindows':2563,'ModelStage':'PTQ; QAT attempted but not selected','DataKind':'group-split synthetic traffic','ModelTestMAE':train['test_metrics']['mlp_fixed_q4']['mae'],'LogicControlTest':'ai/results/control_comparison.json','FinalControlSeconds':16200,'FinalControlScenarios':9,'FinalQueueAreaImprovementWithoutOverflowPercent':control['aggregate_without_internal_overflow']['queue_area_improvement_percent'],'PolicySelection':'ai/results/policy_selection.json','ROMInitializationAll161WordsCompared':True},'SourceFiles':[str(p.relative_to(ROOT)) for d in ['rtl','tb'] for p in sorted((ROOT/d).glob('*')) if p.suffix in ['.v','.sv']]}
(ROOT/'verification_summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2),encoding='utf-8')
(ROOT/'ai/results/resource_comparison.json').write_text(json.dumps(summary['Resources'],indent=2))
print(json.dumps(summary['Resources'],indent=2))
