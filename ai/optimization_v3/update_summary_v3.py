"""Assemble frozen V3 evidence using actual reports and direct word comparisons.

No compiler/simulator is launched. No cryptographic digest is calculated.
Full event-reference performance and actual ModelSim coverage remain distinct.
"""
from __future__ import annotations
import collections
import csv
import json
import math
from pathlib import Path
import re
import shutil

ROOT=Path(__file__).resolve().parents[2]
V3=ROOT/'ai/optimization_v3'
BUILD=Path('D:/EDA-work/traffic_smart')


def load(path):
    path=Path(path);path=path if path.is_absolute() else ROOT/path
    return json.loads(path.read_text(encoding='utf-8-sig'))


def text(path):
    path=Path(path);path=path if path.is_absolute() else ROOT/path
    raw=path.read_bytes()
    if raw.startswith((b'\xff\xfe',b'\xfe\xff')):return raw.decode('utf-16')
    if b'\x00' in raw[:200]:return raw.decode('utf-16-le')
    return raw.decode('utf-8-sig',errors='replace')


def write(path,value):
    path=Path(path);path.parent.mkdir(parents=True,exist_ok=True)
    path.write_text(json.dumps(value,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')


def resource(folder):
    folder=Path(folder);folder=folder if folder.is_absolute() else ROOT/folder
    summary=text(folder/'traffic_smart.fit.summary');report=text(folder/'traffic_smart.fit.rpt')
    timing=text(folder/'traffic_smart.sta.summary')
    def number(label):
        match=re.search(r'^'+re.escape(label)+r'\s*:\s*([\d,]+)',summary,re.M)
        if not match:raise ValueError('Missing resource: '+label)
        return int(match.group(1).replace(',',''))
    slacks=re.findall(r'Type\s*:\s*([^\n]+)\nSlack\s*:\s*([-+\d.]+)',timing)
    alut=re.search(r'Combinational ALUT usage for logic\s*;\s*([\d,]+)',report)
    assert alut and 'Fitter Status : Successful' in summary
    return {'ALM':number('Logic utilization (in ALMs)'),'CombinationalALUT':int(alut.group(1).replace(',','')),
        'Registers':number('Total registers'),'IO':number('Total pins'),'BlockMemoryBits':number('Total block memory bits'),
        'M10K':number('Total RAM Blocks'),'DSP':number('Total DSP Blocks'),
        'WorstSetupSlackNs':min(float(v) for kind,v in slacks if 'Setup' in kind),
        'WorstHoldSlackNs':min(float(v) for kind,v in slacks if 'Hold' in kind),
        'EvidenceFolder':str(folder)}


def parse_mif(path):
    value=re.sub(r'%.*?%','',text(path),flags=re.S)
    value=re.sub(r'--[^\n]*','',value)
    field=lambda name:re.search(r'\b'+name+r'\s*=\s*([^;]+);',value,re.I).group(1).strip().upper()
    width,depth=int(field('WIDTH')),int(field('DEPTH'))
    radix={'BIN':2,'HEX':16,'UNS':10,'DEC':10,'OCT':8}
    ar,dr=radix[field('ADDRESS_RADIX')],radix[field('DATA_RADIX')]
    body=re.search(r'CONTENT\s+BEGIN(.*?)END\s*;',value,re.I|re.S).group(1)
    words={}
    for address,data in re.findall(r'(\[[^\]]+\]|[\w]+)\s*:\s*([^;]+);',body):
        data=data.strip().replace('_','')
        if len(data.split())!=1:raise ValueError('Unsupported multiword MIF assignment')
        number=int(data,dr)
        if address.startswith('['):
            first,last=address.strip('[]').split('..');addresses=range(int(first,ar),int(last,ar)+1)
        else:addresses=[int(address,ar)]
        for index in addresses:
            if index in words:raise ValueError('Duplicate MIF address')
            words[index]=number
    if set(words)!=set(range(depth)):raise ValueError('MIF addresses are incomplete')
    return width,depth,[words[index] for index in range(depth)]


def rom_audit(selection,export,compile_log):
    selected_path=V3/selection['selected_model']
    selected=load(selected_path);deployed=load('ai/model/model_v3.json')
    assert deployed==selected,'Deployed model JSON differs from frozen selected model'
    n,h,lanes=(selection['architecture'][key] for key in ('inputs','hidden','lanes'))
    def q(value):return min(2047,max(-2048,math.floor(float(value)*256+.5)))
    w1=[[q(v) for v in row] for row in selected['w1']];b1=[q(v) for v in selected['b1']]
    w2=[[q(v) for v in row] for row in selected['w2']];b2=[q(v) for v in selected['b2']]
    assert len(w1)==h and all(len(row)==n for row in w1) and len(w2)==4 and all(len(row)==h for row in w2)
    rows=[]
    for block in range((h+lanes-1)//lanes):
        for feature in range(n):rows.append([w1[block*lanes+lane][feature] if block*lanes+lane<h else 0 for lane in range(lanes)])
        rows.append([b1[block*lanes+lane] if block*lanes+lane<h else 0 for lane in range(lanes)])
    for feature in range(h):rows.append([w2[lane][feature] if lane<4 else 0 for lane in range(lanes)])
    rows.append([b2[lane] if lane<4 else 0 for lane in range(lanes)])
    rebuilt=[sum((v&4095)<<(12*lane) for lane,v in enumerate(row)) for row in rows]
    exported=[int(word,16) for word in text('ai/model/weights_v3.hex').split()]
    build_hex=[int(word,16) for word in text(BUILD/'ai/model/weights_v3.hex').split()]
    assert rebuilt==exported==build_hex,'Frozen model, source HEX and build HEX words differ'
    assert len(rows)==export['rom_depth']==515 and lanes*12==export['rom_width_bits']==1536
    found=re.findall(r'(db[\\/][^\s";]*smart_flow_predictor_v3[^\s";]*\.hdl\.mif)',compile_log)
    candidates=[BUILD/Path(name.replace('\\','/')) for name in dict.fromkeys(found)]
    if not candidates:candidates=sorted(p for p in (BUILD/'db').glob('*smart_flow_predictor_v3*.hdl.mif') if '_old' not in p.name)
    matched=[]
    for candidate in candidates:
        width,depth,actual=parse_mif(candidate)
        if width==lanes*12 and depth==len(rebuilt):
            assert actual==rebuilt,'Actual inferred ROM MIF words differ from exported trained model'
            matched.append(str(candidate))
    assert matched,'No current compiled V3 MIF with correct width/depth was found'
    included_mif=V3/'results/compiled_weights_v3.mif'
    included_mif.parent.mkdir(parents=True,exist_ok=True)
    shutil.copyfile(matched[0],included_mif)
    assert included_mif.read_bytes()==Path(matched[0]).read_bytes()
    return {'Passed':True,'Method':'Direct parsed JSON equality, independent Q8 packing and every integer ROM word comparison',
        'SelectedModel':str(selected_path),'DeployedModelJSON':'ai/model/model_v3.json','ModelJSONExactlyEqual':True,
        'IndependentModelToHEXAllWordsEqual':True,'ProjectHEXToBuildHEXAllWordsEqual':True,'InferredMIFAllWordsEqual':True,
        'ROMDepth':len(rebuilt),'ROMWidthBits':lanes*12,'ComparedROMWords':len(rebuilt),'ComparedROMBits':len(rebuilt)*lanes*12,
        'RawParameterWords':h*n+h+4*h+4,'MIFPaths':matched,
        'CompiledMIFArtifact':'ai/optimization_v3/results/compiled_weights_v3.mif',
        'CompiledMIFArtifactBytes':included_mif.stat().st_size,'IncludedMIFByteIdenticalToBuild':True,
        'BitstreamROMDecodedClaimed':False}


def count_csv(path):
    with Path(path).open('rb') as stream:lines=sum(block.count(b'\n') for block in iter(lambda:stream.read(1024*1024),b''))
    return lines-1


def coverage():
    runs=load('logs/ai_v3_rtl_runs.json')
    assert runs['passed'] and runs['case_count']==19 and all(w['exit_code']==0 for w in runs['workers'])
    assert count_csv(ROOT/'logs/ai_v3_rtl_trace.csv')==runs['trace_rows']==38000
    assert count_csv(ROOT/'logs/ai_v3_rtl_metrics.csv')==runs['metrics_rows']==95
    cross_path=V3/'results/rtl_coverage_verification.json'
    cross={'Status':'pending','Evidence':str(cross_path)}
    if cross_path.exists():
        audit=load(cross_path);t=audit['trace_comparison'];m=audit['metrics_comparison']
        assert audit['passed'] and t['passed'] and m['passed'] and t['mismatch_count']==m['mismatch_count']==0
        assert t['rows']==38000 and len(t['cases'])==19 and m['case_sides']==95
        cross={'Status':'passed','Evidence':str(cross_path),'TraceFieldComparisons':t['field_checks'],
               'TraceMismatches':0,'MetricsFunctionalComparisons':m['field_checks'],'MetricsMismatches':0,
               'Scope':t['scope']}
    actual={'EvidenceKind':'actual ModelSim RTL','Scope':runs['scope'],'Scenarios':19,'LogicalSecondsPerArm':runs['logical_seconds'],
        'TraceRows':38000,'MetricsRows':95,'Arms':5,'Passed':True,'RunsEvidence':'logs/ai_v3_rtl_runs.json',
        'Trace':'logs/ai_v3_rtl_trace.csv','Metrics':'logs/ai_v3_rtl_metrics.csv','IndependentCrosscheck':cross}
    reference=[]
    for label in ('synthetic','public'):
        metadata=load(V3/f'results/final_reference/{label}_metadata.json')
        folder=V3/'results/final_reference';trace=folder/f'{label}_trace.csv';metrics=folder/f'{label}_metrics.csv'
        rows=metadata['logical_seconds_per_side']*len(metadata['sides'])
        assert count_csv(trace)==rows and count_csv(metrics)==metadata['case_count']*5
        reference.append({'Dataset':label,'EvidenceKind':'independently checked event model plus C++ MPC; not actual RTL',
            'Scenarios':metadata['case_count'],'LogicalSecondsPerArm':metadata['logical_seconds_per_side'],'TraceRows':rows,
            'MetricsRows':metadata['case_count']*5,'Role':metadata['role'],'Metadata':str(folder/f'{label}_metadata.json'),
            'Trace':str(trace),'Metrics':str(metrics)})
    full={'EvidenceKind':'full independently checked reference performance, not full ModelSim or board validation',
        'Scenarios':sum(v['Scenarios'] for v in reference),'LogicalSecondsPerArm':sum(v['LogicalSecondsPerArm'] for v in reference),
        'TraceRows':sum(v['TraceRows'] for v in reference),'MetricsRows':sum(v['MetricsRows'] for v in reference),'Arms':5,
        'Datasets':reference,'FullFinalRTLRunClaimed':False}
    assert full['Scenarios']==111 and full['TraceRows']==1053000
    return actual,full


def main():
    selection=load(V3/'FINAL_SELECTION.json');assert selection['frozen_before_final_holdout']
    architecture=selection['architecture'];compiled=load('logs/compile_result.json')
    log=text('logs/full_compile.log')
    completion=re.search(r'Full Compilation was successful\.\s*(\d+) errors?,\s*(\d+) warnings?',log)
    assert completion and int(completion.group(1))==0 and compiled['ExitCode']==0
    critical=len(re.findall(r'^\s*Critical Warning\s*\(',log,re.M))
    assert critical==0
    ai=resource('output_files');logic=resource('ai/results/logic_reference')
    assert ai['WorstSetupSlackNs']>=0 and ai['WorstHoldSlackNs']>=0 and ai['IO']==67
    assert (ROOT/'output_files/traffic_smart.sof').read_bytes()==(BUILD/'output_files/traffic_smart.sof').read_bytes()
    simulations=load('logs/simulation_results.json')
    assert len(simulations)==9 and all(v['ExitCode']==0 and 'PASS' in v['PassLine'] for v in simulations)
    for simulation in simulations:
        filename=Path(simulation['Log']).name
        assert 'PASS' in text(ROOT/'logs'/filename),'Missing actual PASS log: '+filename
    native=text('logs/nativelink.log')
    board=re.search(r'TRAFFIC_SMART_BOARD_PASS[^\r\n]*',native)
    assert board and 'NativeLink simulation flow was successful' in native
    native_outer=re.findall(r'Quartus Prime Shell was successful\.\s*(\d+) errors?,\s*(\d+) warnings?',native)
    native_sim=re.findall(r'#\s*Errors:\s*(\d+),\s*Warnings:\s*(\d+)',native)
    native_result={'Passed':True,'RealBoardTBPass':True,'Log':'logs/nativelink.log','BoardTBPassLine':board.group(0),
        'FlowSuccessMarker':'NativeLink simulation flow was successful',
        'OuterQuartusErrors':int(native_outer[-1][0]) if native_outer else None,
        'OuterQuartusWarnings':int(native_outer[-1][1]) if native_outer else None,
        'SimulatorErrors':int(native_sim[-1][0]) if native_sim else None,
        'SimulatorWarnings':int(native_sim[-1][1]) if native_sim else None}
    assert native_result['SimulatorErrors']==0 and native_result['SimulatorWarnings']==0
    export=load('ai/model/v3_export.json');rom=rom_audit(selection,export,log)
    top=text('rtl/traffic_smart.v')
    params={k:int(v) for k,v in re.findall(r'parameter integer\s+(\w+)\s*=\s*(-?\d+)',top)}
    expected={'ENABLE_AI':1,'AI_GENERATION':3,'AI_INPUTS':architecture['inputs'],'AI_HIDDEN':architecture['hidden'],
              'AI_LANES':architecture['lanes'],'AI_MPC_ENABLE':1,'AI_MPC_HORIZON':selection['control']['horizon'],
              'AI_MPC_TERMINAL_WEIGHT':selection['control']['terminal_weight']}
    assert all(params[k]==v for k,v in expected.items()),'Board defaults differ from frozen selection'
    actual,full=coverage()
    training=[];total=0
    for stage,path in [('synthetic',V3/'model_training/training_results.json'),('public_mixed',V3/'public_training/training_results.json')]:
        record=load(path);assert record['complete'] and not record.get('final_holdout_read',False)
        count=len(record['candidates']);total+=count
        training.append({'Stage':stage,'CandidateSnapshots':count,'PTQ':len(record['ptq_candidates']),'QAT':len(record['qat_candidates']),
                         'FinalHoldoutUsedForSelection':False,'Evidence':str(path)})
    assert total==72
    candidate=load((V3/selection['selected_model']).parent/'candidate_result.json')
    analysis=load(V3/'results/final_reference/analysis_metadata.json')
    overview=load(V3/'results/forecast_audit/training_selection_overview.json')
    audit=load(V3/'results/forecast_audit/audit.json')
    v2=load(V3/'baseline_v2/verification_summary.json')['Resources']['AI']
    keys=['ALM','CombinationalALUT','Registers','BlockMemoryBits','M10K','DSP']
    resources={'AI':ai,'LogicReference':logic,'FrozenV2Reference':v2,
        'Delta':{k:ai[k]-logic[k] for k in keys},'DeltaVersusFrozenV2':{k:ai[k]-v2[k] for k in keys},
        'Scope':'Actual full traffic_smart board top with frozen V3 MLP and MPC, not structural capacity profile'}
    summary={'Date':compiled['Finished'][:10],'Version':'AI v3: public-demand trained multi-horizon MLP + queue MPC',
        'Project':'traffic_smart','SourceRoot':str(ROOT),'BuildRoot':str(BUILD),'Target':'5CSEMA5F31C6',
        'Quartus':'Standard17.1.0.590','ModelSim':'Starter10.5b','ClockMHz':50,'Build':compiled,
        'CompileErrors':int(completion.group(1)),'CompileWarnings':int(completion.group(2)),'CriticalWarnings':critical,
        'CompileWarningIDs':dict(collections.Counter(re.findall(r'Warning \((\d+)\)',log))),
        'ResourceALM':ai['ALM'],'CombinationalALUT':ai['CombinationalALUT'],'Registers':ai['Registers'],'DSP':ai['DSP'],
        'M10K':ai['M10K'],'BlockMemoryBits':ai['BlockMemoryBits'],'WorstSetupSlackNs':ai['WorstSetupSlackNs'],
        'WorstHoldSlackNs':ai['WorstHoldSlackNs'],'PinCount':ai['IO'],'Resources':resources,'Simulations':simulations,
        'AssertionChecksAreNotIndependentTestCases':True,'NativeLinkPassed':True,'NativeLinkRealTbPass':True,'NativeLink':native_result,
        'AIModelImplemented':True,'PredictionEnabledInBoard':True,'HardwareDownloadPerformed':False,'FinalReportCompleted':False,
        'ModelAndROMDirectComparison':rom,'ProjectSOFMatchesBuildBytes':True,
        'AI':{'Architecture':'shared128-256-4 ReLU MLP, neuron-parallel128 lanes, EW/NS shared weights',
            'SelectedModel':candidate['name'],'SelectedModelPath':selection['selected_model'],'ModelStage':candidate['stage'],
            'TrainingLoss':candidate['loss'],'TrainingSeed':candidate['seed'],'SelectedCheckpointStep':candidate['best_step'],
            'HistorySeconds':architecture['inputs'],'ForecastMeanHorizonsSeconds':architecture['horizons'],
            'ParameterWords':export['raw_parameter_words'],'WeightBits':12,'WeightFractionBits':8,'ActivationBits':12,'OutputFractionBits':4,
            'ROMDepth':export['rom_depth'],'ROMWidthBits':export['rom_width_bits'],'ROMInitializationAll515WordsCompared':True,
            'InferenceCyclesBothDirections':architecture['forecast_cycles'],'LatencyUsAt50MHz':architecture['forecast_cycles']/50,
            'VectorWindows':export['vector_windows'],'ControlPolicy':selection['control'],'MPCInferenceCycles':83,'MPCVectors':2048,
            'MPCCandidateCostsCompared':32768,'TrainingCandidateSnapshots':72,'TrainingStages':training,
            'CandidateCountDefinition':overview['candidate_count_definition'],'FoundationTeachers':overview['foundation_teachers'],
            'SelectedModelValidationQ4MAE':candidate['validation_q4']['mean_mae'],
            'ForecastAudit':'ai/optimization_v3/results/forecast_audit/audit.json',
            'ForecastArithmeticAuditPassed':audit['arithmetic_audit']['passed'],
            'ModelOrPrecisionSelectedUsingFinalAudit':audit['model_or_precision_selected_by_audit'],
            'FrozenSelection':'ai/optimization_v3/FINAL_SELECTION.json','FrozenBeforeFinal':True,
            'DataKind':'synthetic plus same-second aggregated scheduled boundary demand derived from public real-traffic simulation benchmarks',
            'HardwareDownloadOrBoardMeasurementClaimed':False},
        'ActualRTLCoverage':actual,'FullReferencePerformance':full,'FinalReferenceComparisons':analysis,
        'FullFinalRTLRunClaimed':False,
        'EvidenceSeparation':'111-case full performance is checked event-reference output; actual ModelSim coverage is19 predeclared400s cases, separately crosschecked.',
        'SourceFiles':[str(p.relative_to(ROOT)) for folder in ('rtl','tb') for p in sorted((ROOT/folder).glob('*')) if p.suffix in ('.v','.sv')]}
    write(ROOT/'verification_summary.json',summary)
    write(V3/'results/resource_comparison.json',resources)
    write(ROOT/'ai/results/resource_comparison.json',resources)
    print(json.dumps({'Version':summary['Version'],'Resources':ai,'NativeLink':native_result,
        'ROMComparedWords':rom['ComparedROMWords'],'ActualRTLCoverage':actual,'FullReference':{k:full[k] for k in ['Scenarios','TraceRows','MetricsRows']},
        'TrainingCandidateSnapshots':72},ensure_ascii=False,indent=2))


if __name__=='__main__':main()
