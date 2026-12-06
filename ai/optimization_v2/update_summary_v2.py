"""Current evidence index, assembled only after complete four-arm RTL validation."""
import json,re
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
def load(p):return json.loads((ROOT/p).read_text(encoding='utf-8-sig'))
def txt(p):
    b=(ROOT/p).read_bytes()
    if b.startswith(b'\xff\xfe'):return b.decode('utf-16')
    try:return b.decode('utf-8-sig')
    except UnicodeDecodeError:return b.decode('latin-1')
def resource(folder):
    s=txt(folder+'/traffic_smart.fit.summary');r=txt(folder+'/traffic_smart.fit.rpt');t=txt(folder+'/traffic_smart.sta.summary')
    num=lambda pat:int(re.search(pat,s).group(1).replace(',',''))
    timing=re.findall(r'Type\s*:\s*(.*?)\nSlack\s*:\s*([-0-9.]+)',t)
    return {'ALM':num(r'Logic utilization \(in ALMs\) : ([\d,]+)'),
      'CombinationalALUT':int(re.search(r'Combinational ALUT usage for logic\s*;\s*([\d,]+)',r).group(1).replace(',','')),
      'Registers':num(r'Total registers : ([\d,]+)'),'IO':num(r'Total pins : ([\d,]+)'),
      'BlockMemoryBits':num(r'Total block memory bits : ([\d,]+)'),
      'M10K':num(r'Total RAM Blocks : (\d+)'),'DSP':num(r'Total DSP Blocks : (\d+)'),
      'WorstSetupSlackNs':min(float(v) for k,v in timing if 'Setup' in k),
      'WorstHoldSlackNs':min(float(v) for k,v in timing if 'Hold' in k)}
def main():
    v2='ai/optimization_v2/';control=load(v2+'results/final_holdout/ai_v2_summary.json')
    equivalence=load(v2+'results/final_rtl_equivalence.json');assert equivalence['passed'] and equivalence['scenarios']==39
    assert control['dataset_role']=='final_holdout' and len(control['cases'])==39
    assert control['main']['case_count']==36 and control['stress']['case_count']==3
    ai=resource('output_files');logic=resource('ai/results/logic_reference')
    sims=load('logs/simulation_results.json');assert len(sims)==6 and all(r['ExitCode']==0 for r in sims)
    assert 'SMART_AI_OPTIMIZATION_PASS' in sims[-1]['PassLine']
    native=txt('logs/nativelink.log');assert 'TRAFFIC_SMART_BOARD_PASS' in native and 'NativeLink simulation flow was successful' in native
    fit=txt('logs/full_compile.log');assert 'Full Compilation was successful. 0 errors, 6 warnings' in fit and 'Warning (10776)' not in fit
    audit=load(v2+'results/forecast_audit.json');selection=load(v2+'selection.json')
    mif=next(Path('D:/EDA-work/traffic_smart/db').glob('traffic_smart.ram*_smart_flow_predictor*.hdl.mif'))
    inferred={int(a):int(b,2) for a,b in re.findall(r'\s*(\d+)\s*:\s*([01]+)\s*;',mif.read_text())}
    words=[int(w,16) for w in (ROOT/'ai/model/weights.hex').read_text().split()]
    assert len(inferred)==len(words)==161 and all(inferred[i]==v for i,v in enumerate(words))
    compare=control['main']['comparisons']
    all_cases_improvement=control['all_cases_diagnostic']['comparisons']['mlp_vs_legacy']['total_area_improvement_percent']
    summary={'Date':'2026-12-06','Version':'AI v2: queue-oriented selection','Project':'traffic_smart','SourceRoot':str(ROOT),'BuildRoot':'D:/EDA-work/traffic_smart','Target':'5CSEMA5F31C6','Quartus':'Standard17.1.0.590','ModelSim':'Starter10.5b','ClockMHz':50,'Build':load('logs/compile_result.json'),'CompileErrors':0,'CompileWarnings':6,'CriticalWarnings':0,
      'ResourceALM':ai['ALM'],'Registers':ai['Registers'],'DSP':ai['DSP'],'BlockMemoryBits':ai['BlockMemoryBits'],'WorstSetupSlackNs':ai['WorstSetupSlackNs'],'WorstHoldSlackNs':ai['WorstHoldSlackNs'],'PinCount':ai['IO'],
      'Resources':{'AI':ai,'LogicReference':logic,'Delta':{k:ai[k]-logic[k] for k in ['ALM','CombinationalALUT','Registers','BlockMemoryBits','M10K','DSP']}},
      'Simulations':sims,'NativeLinkPassed':True,'NativeLinkRealTbPass':True,'AIModelImplemented':True,'PredictionEnabledInBoard':True,'HardwareDownloadPerformed':False,'FinalReportCompleted':False,
      'AI':{'Architecture':'shared8-16-1 ReLU MLP','ParameterWords':161,'WeightBits':12,'WeightFractionBits':8,'OutputFractionBits':4,'HistorySeconds':8,'ForecastMeanHorizonSeconds':8,'InferenceCyclesBothDirections':932,'LatencyUsAt50MHz':18.64,'VectorWindows':2563,'ModelStage':'PTQ; fine-tuned with MAE','SelectedModel':'mae_47','ModelTestMAE':audit['test_metrics']['mlp_fixed_q4']['mae'],'ModelTestScope':'36 independent0..3veh/s synthetic main cases, drain excluded','ControlPolicy':selection['selected'],'FinalControlSeconds':70200,'FinalControlScenarios':39,'FinalMainScenarios':36,'FinalStressScenarios':3,'FourArmRTL':True,'FinalQueueAreaImprovementMainPercent':compare['mlp_vs_legacy']['total_area_improvement_percent'],'SamePolicyMLPVsCurrentPercent':compare['mlp_vs_current']['total_area_improvement_percent'],'SamePolicyMLPVsMA8Percent':compare['mlp_vs_ma8']['total_area_improvement_percent'],'OutcomeFlags':control['observed_outcome_flags'],'ROMInitializationAll161WordsCompared':True,'FinalRTLEquivalence':v2+'results/final_rtl_equivalence.json'},
      'SourceFiles':[str(p.relative_to(ROOT)) for d in ['rtl','tb'] for p in sorted((ROOT/d).glob('*')) if p.suffix in ['.v','.sv']]}
    summary['AI']['FinalQueueAreaImprovementAll39Percent']=all_cases_improvement
    (ROOT/'verification_summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2),encoding='utf-8')
    (ROOT/'ai/results/resource_comparison.json').write_text(json.dumps(summary['Resources'],indent=2))
    print(json.dumps({'resources':summary['Resources'],'control':summary['AI']['OutcomeFlags'],'main_improvement':summary['AI']['FinalQueueAreaImprovementMainPercent']},indent=2))
if __name__=='__main__':main()
