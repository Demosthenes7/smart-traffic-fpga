"""Descriptive five-arm public holdout results; no pseudo-independent intervals.

Only a complete60-case export and all five arms are accepted. Xuancheng is one
held-out day; city variants and chunks are not independent days. This module
does not load synthetic final data, models, predictions or training scores.
"""
from __future__ import annotations
import argparse,csv,json,sys
from pathlib import Path

ROOT=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT.parent))
from analyze_v3 import SIDES,LABELS,COMPARISONS,aggregate,validate_rows,read_metrics,percent,fmt,evidence_metadata,EVIDENCE_KINDS

GROUPS=('Xday4','Jinan','Hangzhou')


def validate_manifest(manifest: dict) -> None:
    if manifest.get('dataset_role')!='frozen_external_public_test':raise ValueError('Only frozen external holdouts are accepted')
    for flag in ('used_for_training','used_for_model_selection','reads_model_scores','time_compression','clipping','duplication','bootstrap_permitted'):
        if manifest.get(flag) is not False:raise ValueError(f'External holdout flag must be false:{flag}')
    if manifest.get('seconds_per_case')!=1980 or manifest.get('original_seconds_per_case')!=1800 or manifest.get('drain_seconds')!=180 or manifest.get('drain_is_appended_not_replacement') is not True:
        raise ValueError('Expected1800original seconds followed by180appended zero seconds')
    if manifest.get('case_count')!=60 or manifest.get('rows')!=118800 or manifest.get('original_rows')!=108000:
        raise ValueError('Incomplete external export')
    cases=manifest['case_details']
    if len(cases)!=60 or {c['id'] for c in cases}!=set(range(100,160)):
        raise ValueError('External case IDs must be exactly100..159')
    sources={s['source_id']:s for s in manifest['sources']}
    if len(sources)!=7:raise ValueError('Expected7continuous raw source files')
    counts={g:0 for g in GROUPS}
    per_file={source_id:[] for source_id in sources}
    for case in cases:
        group=case.get('source_group')
        if group not in counts or case.get('family')!=group:raise ValueError('Unknown external source group')
        counts[group]+=1
        if case.get('original_seconds')!=1800 or case.get('artificial_drain_seconds')!=180 or case.get('simulation_seconds')!=1980 or case.get('drain_is_appended_not_replacement') is not True:
            raise ValueError('Case time/drain metadata mismatch')
        if case.get('seed_kind')!='deterministic_case_identity_not_random' or case.get('identity_seed')!=case['id'] or case.get('seed')!=case['id']:
            raise ValueError('External identity must not masquerade as a random replicate')
        if case.get('chunks_are_independent_days') is not False or case.get('variants_are_independent_days') is not False:
            raise ValueError('Chunk/variant independence incorrectly claimed')
        if group=='Xday4':
            if case.get('city')!='Xuancheng' or case.get('source_date')!='2023-04-04' or case.get('source_role')!='temporal_holdout' or case.get('cluster_identity')!='Xuancheng/2023-04-04':
                raise ValueError('Temporal test must be Xuancheng2023-04-04 only')
        elif case.get('city')!=group or case.get('source_role')!='external_city_holdout' or case.get('cluster_identity')!='city/'+group:
            raise ValueError('External city role/cluster mismatch')
        source_id=case.get('source_id')
        if source_id not in sources:raise ValueError('Case has no recorded continuous source')
        source=sources[source_id]
        for key in ('city','source_file','source_date'):
            if case[key]!=source[key]:raise ValueError('Case source identity mismatch')
        start,end=case['original_start_second_inclusive'],case['original_end_second_exclusive']
        if start<0 or end-start!=1800:raise ValueError('Bad original interval')
        per_file[source_id].append(case)
    if counts!={'Xday4':48,'Jinan':6,'Hangzhou':6}:raise ValueError('Source groups incomplete')
    for source_id,segments in per_file.items():
        source=sources[source_id]
        segments.sort(key=lambda c:c['original_start_second_inclusive'])
        if [c['original_start_second_inclusive'] for c in segments]!=list(range(0,source['original_seconds'],1800)):
            raise ValueError('Source coverage is missing, overlapping or reordered')
        for direction in ('ew','ns'):
            if sum(c['arrivals_'+direction] for c in segments)!=source['original_arrivals_'+direction]:
                raise ValueError('Raw-to-chunk source count mismatch')
    for direction in ('ew','ns'):
        if sum(c['arrivals_'+direction] for c in cases)!=manifest['original_arrivals_'+direction] or manifest['exported_arrivals_'+direction]!=manifest['original_arrivals_'+direction]:
            raise ValueError('External total count conservation failed')


def summarize_external(rows: list[dict[str,int]],manifest: dict,evidence_kind: str='event_model_reference') -> dict:
    validate_manifest(manifest)
    cases=validate_rows(rows,manifest)
    meta={c['id']:c for c in manifest['case_details']}
    for case in cases:
        detail=meta[case['scenario']]
        case.update({k:detail[k] for k in ('source_group','city','source_date','source_file','source_id',
                     'source_role','cluster_identity','original_start_second_inclusive','original_end_second_exclusive',
                     'original_seconds','artificial_drain_seconds','seed_kind')})
    groups={group:aggregate([c for c in cases if c['source_group']==group]) for group in GROUPS}
    files={source['source_id']:{'source':source,**aggregate([c for c in cases if c['source_id']==source['source_id']])}
           for source in manifest['sources']}
    return {
        'version':'v3_public_external_five_arm_descriptive',
        **evidence_metadata(evidence_kind),
        'dataset_role':'frozen_external_public_test','sides':{str(k):v for k,v in SIDES.items()},
        'checks':{'all60cases_and_five_arms_present':True,'all1980second_durations_matched':True,
                  'all_arrivals_match_manifest_and_between_arms':True,'all_directional_vehicle_conservation_passed':True,
                  'all_reported_safety_errors_zero':True,'all_original_source_seconds_and_count_totals_covered':True},
        'protocol':{'case_count':60,'first_case_id':100,'seconds_per_case':1980,'original_seconds_per_case':1800,
                    'appended_zero_seconds_per_case':180,'case_reset':'same reset state for every paired chunk',
                    'time_compression':False,'clipping':False,'dropped_source_seconds':0,
                    'used_for_training_or_selection':False,'synthetic_final_read':False},
        'uncertainty':{'bootstrap_performed':False,'confidence_intervals':None,
                      'reason':'Xuancheng contributes only one held-out day. Jinan/Hangzhou files are benchmark variants with no asserted independent dates. Chunk/variant IDs do not create independent days.'},
        'descriptive_clusters':[{'source_group':group,'cluster_identity':next(c['cluster_identity'] for c in cases if c['source_group']==group)} for group in GROUPS],
        'all_external':aggregate(cases),'source_groups':groups,'source_files':files,
        'chunks':[{'scenario':c['scenario'],'source_group':c['source_group'],'source_id':c['source_id'],
                   'original_start_second_inclusive':c['original_start_second_inclusive'],
                   'original_end_second_exclusive':c['original_end_second_exclusive'],**aggregate([c])} for c in cases],
        'cases':cases,'source_manifest':manifest['source_manifest'],
        'limits':manifest['data_scope']+' Each1980-second simulation block resets; this is not uninterrupted full-day controller operation. Results are descriptive paired observations, not population confidence claims.',
    }


def markdown(result: dict) -> str:
    lines=['# 公开城市与日期留出数据的五臂闭环结果','',
           f"证据类型：`{result.get('evidence_kind','event_model_reference')}`。{result.get('source','')}",'',
           '原始连续到达序列按不重叠1800秒切分，每段后追加180秒零到达观察段；原有秒数和到达计数全部保留。每个1980秒块从统一初态复位，五臂输入相同。结果仅用于冻结后的外部测试，不参与模型或策略选择。','',
           'Xuancheng只有2023-04-04这一个留出日，Jinan和Hangzhou文件是未声明独立日期的基准变体。下列60块不当作60个独立日，不给伪独立bootstrap置信区间。公开需求由道路边界按方向同秒汇总，属于真实交通派生的CityFlow需求适配，不称为原始单路口实测。','',
           '## 1. 全部外部测试','',
           '| 方法 | 面积/辆·秒 | 相对原逻辑改善/% | 完成量/辆 | 末队列EW/NS | 峰值EW/NS | 内部溢出/辆 | 安全错误 |',
           '| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |']
    total=result['all_external'];base=total['arms']['0']['queue_area']
    for side in SIDES:
        arm=total['arms'][str(side)]
        lines.append(f"| {LABELS[side]} | {arm['queue_area']} | {fmt(percent(base,arm['queue_area']))} | {arm['departures']} | {arm['final_queue_ew']}/{arm['final_queue_ns']} | {arm['maxq_ew']}/{arm['maxq_ns']} | {arm['overflow']} | {arm['safety_errors']} |")
    lines+=['','## 2. 三个来源组','',
            '| 来源组 | 方法 | 面积 | 完成量 | EW面积 | NS面积 | 峰值EW/NS | 末队列EW/NS | 内部溢出 |',
            '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |']
    for group,aggregate_result in result['source_groups'].items():
        for side in SIDES:
            arm=aggregate_result['arms'][str(side)]
            lines.append(f"| {group} | {LABELS[side]} | {arm['queue_area']} | {arm['departures']} | {arm['queue_area_ew']} | {arm['queue_area_ns']} | {arm['maxq_ew']}/{arm['maxq_ns']} | {arm['final_queue_ew']}/{arm['final_queue_ns']} | {arm['overflow']} |")
    lines+=['','## 3. 系统效果与预测消融','',
            '| 范围 | 比较（V3相对参考） | 面积改善/% | EW改善/% | NS改善/% | 块胜/平/负 | 完成量差 |',
            '| --- | --- | ---: | ---: | ---: | ---: | ---: |']
    for name,scope in [('全部外部',result['all_external']),*result['source_groups'].items()]:
        for key,(reference,treatment) in COMPARISONS.items():
            comp=scope['comparisons'][key]
            lines.append(f"| {name} | {LABELS[reference]} | {fmt(comp['total_area_improvement_percent'])} | {fmt(comp['directions']['ew']['improvement_percent'])} | {fmt(comp['directions']['ns']['improvement_percent'])} | {comp['wins']}/{comp['ties']}/{comp['losses']} | {comp['departures_difference']:+d} |")
    lines+=['','## 4. 每个来源文件','',
            '| 文件 | 方法 | 面积 | 完成量 | EW面积 | NS面积 | 峰值EW/NS | 末队列EW/NS | 内部溢出 |',
            '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |']
    for source_id,scope in result['source_files'].items():
        for side in SIDES:
            arm=scope['arms'][str(side)]
            lines.append(f"| {source_id} | {LABELS[side]} | {arm['queue_area']} | {arm['departures']} | {arm['queue_area_ew']} | {arm['queue_area_ns']} | {arm['maxq_ew']}/{arm['maxq_ns']} | {arm['final_queue_ew']}/{arm['final_queue_ns']} | {arm['overflow']} |")
    lines+=['','## 5. 每个原始片段','',
            '| ID | 来源文件与原始秒区间 | 原逻辑面积 | V3面积 | V3相对原逻辑/% | V3相对当前流量/% | V3相对MA8/% | V3相对V2/% |',
            '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |']
    for chunk in result['chunks']:
        values=[chunk['comparisons'][key]['total_area_improvement_percent'] for key in COMPARISONS]
        label=f"{chunk['source_id']} [{chunk['original_start_second_inclusive']},{chunk['original_end_second_exclusive']})"
        lines.append(f"| {chunk['scenario']} | {label} | {chunk['arms']['0']['queue_area']} | {chunk['arms']['1']['queue_area']} | "+' | '.join(fmt(v) for v in values)+' |')
    evidence_note=('本表来自独立事件模型参考，不是全量ModelSim RTL或实板测量。' if result.get('evidence_kind','event_model_reference')=='event_model_reference' else '本表来自明确提供的实际ModelSim RTL指标，范围以清单和行数为准，不是实板测量。')
    lines+=['','队列面积来自未截断的外部观察队列；实际8位内部队列溢出另计。每方向满足到达数=完成量+末尾队列。追加观察段不保证所有过载队列已清空；面积和完成量均包括该段。所有增加队列的片段保留在表内。来源组、文件和片段是描述性分层，不能据此推断独立日总体置信区间。'+evidence_note,'']
    return '\n'.join(lines)


def main() -> None:
    project=ROOT.parents[2]
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--metrics',type=Path,default=ROOT.parent/'results/final_reference/public_metrics.csv')
    parser.add_argument('--evidence-kind',choices=EVIDENCE_KINDS,default='event_model_reference')
    parser.add_argument('--manifest',type=Path,default=ROOT/'external_test_manifest.json')
    parser.add_argument('--output',type=Path,default=ROOT/'external_results')
    args=parser.parse_args()
    manifest=json.loads(args.manifest.read_text(encoding='utf-8-sig'))
    result=summarize_external(read_metrics(args.metrics),manifest,args.evidence_kind)
    result.update(metrics_source=str(args.metrics),manifest_source=str(args.manifest))
    args.output.mkdir(parents=True,exist_ok=True)
    (args.output/'summary.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    (args.output/'summary.md').write_text(markdown(result),encoding='utf-8')
    records=[]
    for case in result['cases']:
        for side in SIDES:
            record={key:case[key] for key in ('scenario','source_group','city','source_date','source_file','source_id','cluster_identity','original_start_second_inclusive','original_end_second_exclusive')}
            record.update(case['arms'][str(side)]);record['label']=SIDES[side];records.append(record)
    with (args.output/'cases.csv').open('w',encoding='utf-8',newline='') as stream:
        writer=csv.DictWriter(stream,fieldnames=list(records[0]));writer.writeheader();writer.writerows(records)
    print(json.dumps({'case_count':60,'seconds_per_arm':result['all_external']['seconds_per_arm'],
                      'bootstrap_performed':False,'output':str(args.output)},ensure_ascii=False))


if __name__=='__main__':main()
