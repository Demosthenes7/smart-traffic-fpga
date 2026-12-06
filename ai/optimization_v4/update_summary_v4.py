"""Admit the frozen V4 implementation from real tool evidence, without digests."""
import csv,importlib.util,json,math,re,shutil
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2];V4=ROOT/'ai/optimization_v4';BUILD=Path('D:/EDA-work/traffic_smart')
spec=importlib.util.spec_from_file_location('existing_report_parsers',ROOT/'ai/optimization_v3/update_summary_v3.py')
e=importlib.util.module_from_spec(spec);spec.loader.exec_module(e)
def load(p):return json.loads(Path(p).read_text(encoding='utf-8-sig'))
def write(p,v):Path(p).write_text(json.dumps(v,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
def lines(p):
    with Path(p).open('rb') as f:return sum(b.count(b'\n') for b in iter(lambda:f.read(1024*1024),b''))-1
def main():
    frozen=load(V4/'FINAL_SELECTION.json');assert frozen['frozen_for_fresh_final']
    ai=e.resource('output_files');logic=e.resource('ai/results/logic_reference')
    assert ai['WorstSetupSlackNs']>0 and ai['WorstHoldSlackNs']>0 and ai['IO']==67
    compiled=load(ROOT/'logs/compile_result.json');log=e.text(ROOT/'logs/full_compile.log')
    m=re.search(r'Full Compilation was successful\.\s*(\d+) errors?,\s*(\d+) warnings?',log)
    assert m and int(m[1])==0 and compiled['ExitCode']==0
    assert not re.search(r'^\s*Critical Warning',log,re.M)
    assert (ROOT/'output_files/traffic_smart.sof').read_bytes()==(BUILD/'output_files/traffic_smart.sof').read_bytes()
    for source in (ROOT/'rtl').glob('*.v'):assert source.read_bytes()==(BUILD/'rtl'/source.name).read_bytes()
    assert (ROOT/'traffic_smart.qsf').read_bytes()==(BUILD/'traffic_smart.qsf').read_bytes()
    assert (ROOT/'ai/model/weights_v4.hex').read_bytes()==(BUILD/'simulation/modelsim/ai/model/weights_v4.hex').read_bytes()
    sims=load(ROOT/'logs/simulation_results_v4.json');assert len(sims)==9 and all(s['ExitCode']==0 for s in sims)
    neural=e.text(ROOT/'logs/smart_flow_predictor_v4_tb.log');assert 'weights_v4.hex' in neural and 'vectors=2563' in neural and 'SMART_FLOW_PREDICTOR_V3_PASS' in neural
    for s in sims:assert 'PASS' in e.text(ROOT/'logs'/Path(s['Log']).name)
    native=e.text(ROOT/'logs/nativelink.log');assert 'TRAFFIC_SMART_BOARD_PASS' in native and 'NativeLink simulation flow was successful' in native
    cov=load(ROOT/'logs/ai_v4_coverage_runs.json');cross=load(V4/'results/coverage_verification.json');pre=load(V4/'results/precheck_verification.json')
    assert cov['passed'] and cross['passed'] and pre['passed'] and cov['case_count']==19
    tc,mc=cross['trace_comparison'],cross['metrics_comparison']
    assert tc['rows']==60800 and tc['field_checks']==1945600 and tc['mismatch_count']==mc['mismatch_count']==0
    assert mc['case_sides']==152 and mc['field_checks']==3800
    assert lines(ROOT/cov['trace'])==60800 and lines(ROOT/cov['metrics'])==152
    sims.append({'TestBench':'smart_ai_v4_comparison_tb','ExitCode':0,'PassLine':'SMART_AI_V4_COMPARISON_PASS cases19 rows60800 arms8',
      'Log':'logs/ai_v4_coverage_runs.json','IndependentCrosscheck':'ai/optimization_v4/results/coverage_verification.json'})
    selected=load(V4/frozen['selected_model']);assert selected==load(ROOT/'ai/model/model_v4.json')
    q=lambda x:min(2047,max(-2048,math.floor(float(x)*256+.5)))
    n,h,l=128,256,128;rows=[]
    for block in range(2):
        for feature in range(n+1):rows.append([q(selected['b1'][block*l+j] if feature==n else selected['w1'][block*l+j][feature]) for j in range(l)])
    for feature in range(h+1):rows.append([q(selected['b2'][j] if feature==h else selected['w2'][j][feature]) if j<4 else 0 for j in range(l)])
    packed=[sum((v&4095)<<(12*j) for j,v in enumerate(row)) for row in rows]
    assert packed==[int(v,16) for v in (ROOT/'ai/model/weights_v4.hex').read_text().split()]
    assert (ROOT/'ai/model/weights_v4.hex').read_bytes()==(BUILD/'ai/model/weights_v4.hex').read_bytes()
    mif_paths=[BUILD/Path(p.replace('\\','/')) for p in dict.fromkeys(re.findall(r'(db[\\/][^\s";]*smart_flow_predictor_v3[^\s";]*\.hdl\.mif)',log))]
    assert mif_paths
    for p in mif_paths:
        width,depth,actual=e.parse_mif(p);assert (width,depth)==(1536,515) and actual==packed
    mif=V4/'results/compiled_weights_v4.mif';shutil.copyfile(mif_paths[0],mif)
    run=load(V4/'results/final_reference/evaluation_run.json');assert len(run['datasets'])==4
    assert run['frozen_selection']['selected_model']==frozen['selected_model']
    assert run['frozen_selection']['selected_control']==frozen['selected_control']
    reference=[]
    for name in ['fresh_synthetic','fresh_public','seen_v3_synthetic','seen_v3_public']:
        p=V4/'results/final_reference';meta=load(p/(name+'_metadata.json'))
        assert lines(p/(name+'_trace.csv'))==meta['trace_rows']
        assert lines(p/(name+'_metrics.csv'))==meta['metric_rows']
        assert (p/(name+'_metrics.csv')).read_bytes()==(V4/'results/analysis_inputs'/(name+'_metrics.csv')).read_bytes()
        reference.append(meta)
    assert sum(r['trace_rows'] for r in reference[:2])==3682800 and sum(r['trace_rows'] for r in reference[2:])==2106000
    audit=load(V4/'results/forecast_audit/audit.json');assert audit['frozen_before_audit'] and not audit['model_or_precision_selected_here']
    training=[load(V4/p/'training_results.json') for p in ['training','augmented_training']]
    assert all(t['complete'] and not t['new_final_read'] for t in training) and sum(len(t['candidates']) for t in training)==24
    analyses={name:load(V4/'results/analysis'/(name+'.json')) for name in ['fresh_synthetic','fresh_public','seen_v3_synthetic','seen_v3_public']}
    for value in analyses.values():assert all(value['checks'].values())
    baseline=load(V4/'baseline_v3/verification_summary.json')['Resources']['AI']
    resources={'AI':ai,'LogicReference':logic,'FrozenV3':baseline,'DeltaVersusV3':{k:ai[k]-baseline[k] for k in ['ALM','CombinationalALUT','Registers','M10K','DSP','BlockMemoryBits']}}
    summary={'Date':'2026-12-06','Version':'AI v4: queue-focused asymmetric NN + causal MA8 bootstrap','Project':'traffic_smart',
      'SourceRoot':str(ROOT),'BuildRoot':str(BUILD),'Target':'5CSEMA5F31C6','Quartus':'Standard17.1.0.590','ModelSim':'Starter10.5b','ClockMHz':50,
      'Build':compiled,'CompileErrors':0,'CompileWarnings':int(m[2]),'CriticalWarnings':0,'Resources':resources,
      'ResourceALM':ai['ALM'],'CombinationalALUT':ai['CombinationalALUT'],'Registers':ai['Registers'],'DSP':ai['DSP'],'M10K':ai['M10K'],
      'BlockMemoryBits':ai['BlockMemoryBits'],'WorstSetupSlackNs':ai['WorstSetupSlackNs'],'WorstHoldSlackNs':ai['WorstHoldSlackNs'],'PinCount':67,
      'Simulations':sims,'NativeLinkPassed':True,'NativeLinkRealTbPass':True,'AIModelImplemented':True,'PredictionEnabledInBoard':True,
      'HardwareDownloadPerformed':False,'FinalReportCompleted':False,
      'ModelAndROMDirectComparison':{'Passed':True,'ModelJSONExactlyEqual':True,'IndependentModelToHEXAllWordsEqual':True,'InferredMIFAllWordsEqual':True,
         'ComparedROMWords':515,'ROMWidthBits':1536,'RawParameterWords':34052,'EffectiveParameterBits':408624,'ROMContentBits':791040,
         'CompiledMIFArtifact':'ai/optimization_v4/results/compiled_weights_v4.mif','BitstreamROMDecodedClaimed':False},
      'AI':{'Architecture':'128-256-4 ReLU MLP,128 MAC lanes','Stage':'PTQ; asymmetric squared loss with1.5x underprediction cost',
         'WeightBits':12,'WeightFractionBits':8,'ActivationBits':12,'PredictionBits':8,'PredictionFractionBits':4,
         'InferenceCyclesBothDirections':1054,'LatencyUsAt50MHz':21.08,'MpcCycles':83,'Bootstrap':'valid samples8..127 MA8, from128 actual NN publication',
         'NewTrainingCandidateStages':24,'V3HistoricalCandidateStages':72,'ForecastAudit':'ai/optimization_v4/results/forecast_audit/audit.json'},
      'ActualRTLCoverage':{'Passed':True,'Scenarios':19,'Arms':8,'LogicalSecondsPerArm':7600,'TraceRows':60800,'MetricsRows':152,
         'IndependentCrosscheck':{'Status':'passed','TraceFieldComparisons':1945600,'TraceMismatches':0,'MetricsFunctionalComparisons':3800,'MetricsMismatches':0},
         'Evidence':'ai/optimization_v4/results/coverage_verification.json','TrainingPrecheckRows':19200,'FullFinalRTLRunClaimed':False},
      'FullReferencePerformance':{'FreshHoldoutCases':195,'FreshIndependentRandomSyntheticMainCases':96,'FreshPublicBlocks':96,'FreshPublicCalendarDays':2,
         'FreshTraceRows':3682800,'SeenRegressionCases':111,'SeenRegressionTraceRows':2106000,'Arms':10,'Datasets':reference,'ActualFullRTLClaimed':False},
      'QueueOutcome':{name:{'IndependentForV4':v['independent_for_V4'],'PrimaryCases':v['primary']['case_count'],
         'V4Area':v['primary']['arms']['1']['queue_area'],'Comparisons':v['primary']['comparisons']} for name,v in analyses.items()},
      'EvidenceSeparation':'Full195 fresh cases plus111 seen regressions use an event-reference. Actual RTL coverage is19 prefixes, independently crosschecked; no board measurement.',
      'FrozenSelection':'ai/optimization_v4/FINAL_SELECTION.json'}
    frozen['deployment_admitted']=True;frozen['deployment_evidence']='../../verification_summary.json';write(V4/'FINAL_SELECTION.json',frozen)
    write(ROOT/'verification_summary.json',summary);write(V4/'results/resource_comparison.json',resources);write(ROOT/'ai/results/resource_comparison.json',resources)
    print(json.dumps({'version':summary['Version'],'resources':ai,'coverage_fields':tc['field_checks'],'fresh_cases':195,'admitted':True},ensure_ascii=False,indent=2))
if __name__=='__main__':main()
