"""Analyze every frozen case, including harms, without tuning or filtering."""
import csv,json,random
from pathlib import Path
ROOT=Path(__file__).resolve().parent;PROJECT=ROOT.parents[1]
IN=ROOT/'results/analysis_inputs';OUT=ROOT/'results/analysis';OUT.mkdir(parents=True,exist_ok=True)
LABELS={0:'legacy logic',1:'V4 NN warm8',2:'new NN shared128',3:'current native1',4:'MA8 native8',
 5:'frozen V3 MPC128',6:'current shared128',7:'MA8 shared128',8:'strong noNN EMA8',9:'frozen V2 affine8'}
SUM_FIELDS=['arrivals','departures','queue_area','overflow','final_queue_ew','final_queue_ns','queue_area_ew','queue_area_ns',
 'arrivals_ew','arrivals_ns','departures_ew','departures_ns','safety_checks','safety_errors','ai_predictions','ai_ready_seconds']
def aggregate(cases):
    return {str(s):{**{f:sum(c['arms'][str(s)][f] for c in cases) for f in SUM_FIELDS},
       **{f:max(c['arms'][str(s)][f] for c in cases) for f in ['maxq','maxq_ew','maxq_ns']}} for s in LABELS}
def gain(base,new):return 100*(base-new)/base if base else (0. if new==0 else None)
def bootstrap(cases,reference):
    groups={}
    for c in cases:groups.setdefault(c['family'],[]).append(c)
    rng=random.Random(2026120643+reference);values=[]
    for _ in range(2000):
        draw=[rng.choice(rows) for rows in groups.values() for _ in rows]
        a=sum(c['arms'][str(reference)]['queue_area'] for c in draw);b=sum(c['arms']['1']['queue_area'] for c in draw)
        values.append(gain(a,b))
    values.sort();return [values[int(.025*len(values))],values[int(.975*len(values))]]
def comparisons(cases,is_independent_synthetic):
    a=aggregate(cases);out={}
    for side in LABELS:
        if side==1:continue
        ratios=[gain(c['arms'][str(side)]['queue_area'],c['arms']['1']['queue_area']) for c in cases]
        differences=[c['arms'][str(side)]['queue_area']-c['arms']['1']['queue_area'] for c in cases]
        out[str(side)]={'reference':LABELS[side],'queue_area_improvement_percent':gain(a[str(side)]['queue_area'],a['1']['queue_area']),
          'ew_improvement_percent':gain(a[str(side)]['queue_area_ew'],a['1']['queue_area_ew']),
          'ns_improvement_percent':gain(a[str(side)]['queue_area_ns'],a['1']['queue_area_ns']),
          'wins':sum(d>0 for d in differences),'ties':sum(d==0 for d in differences),'losses':sum(d<0 for d in differences),
          'departures_difference':a['1']['departures']-a[str(side)]['departures'],
          'worst_case_improvement_percent':min(v for v in ratios if v is not None),
          'adverse_case_ids':[c['scenario'] for c,d in zip(cases,differences) if d<0]}
        if is_independent_synthetic:out[str(side)]['family_stratified_case_bootstrap_95_percent']=bootstrap(cases,side)
    return {'case_count':len(cases),'arms':a,'comparisons':out}
def process(name,manifest):
    meta=json.loads((IN/(name+'_metadata.json')).read_text());m=json.loads(manifest.read_text(encoding='utf-8-sig'))
    details={int(d['id']):d for d in m['case_details']};records={}
    with (IN/(name+'_metrics.csv')).open(newline='') as f:
        for raw in csv.DictReader(f):
            row={k:int(v) for k,v in raw.items()};case,side=row['scenario'],row['side']
            assert (case,side) not in records;records[case,side]=row
    assert len(records)==len(details)*10==meta['metric_rows']
    cases=[]
    for case,d in details.items():
        arms={str(s):records[case,s] for s in LABELS}
        for s,row in arms.items():
            assert row['safety_errors']==0 and row['seconds']==m['seconds_per_case']
            assert row['arrivals_ew']==d['arrivals_ew'] and row['arrivals_ns']==d['arrivals_ns']
            for direction in ['ew','ns']:assert row['arrivals_'+direction]==row['departures_'+direction]+row['final_queue_'+direction]
        cases.append({'scenario':case,'family':d['family'],'stress':d.get('stress',False),
          'group':d.get('source_group',d['family']),'source_date':d.get('source_date'),
          'stratum':d.get('stratum'),'arms':arms})
    independent=name.startswith('fresh_');synthetic='synthetic' in name
    primary=[c for c in cases if not c['stress']]
    result={'evidence_kind':'frozen event-reference, not full RTL/board measurement','name':name,
      'independent_for_V4':independent,'metadata':meta,'labels':LABELS,'primary':comparisons(primary,independent and synthetic),
      'groups':{g:comparisons([c for c in primary if c['group']==g],False) for g in sorted(set(c['group'] for c in primary))},
      'stress':{c['family']:comparisons([c],False) for c in cases if c['stress']},'cases':cases,
      'public_uncertainty':'New public is only two calendar days; report each date descriptively. No chunk-as-day bootstrap.' if not synthetic else None,
      'checks':{'all_cases_and_ten_arms_present':True,'all_directional_conservation':True,'all_safety_monitors_zero_errors':True},
      'parameter_or_model_changes':False}
    (OUT/(name+'.json')).write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    lines=[f'# {name}: frozen ten-arm event-reference comparison','',
      'Independent V4 test.' if independent else 'Seen V3 regression; not independent V4 performance.',
      'Full performance below is event-reference evidence, separate from actual RTL and board observations.','',
      '| Method | Queue area | Departures | Final EW/NS | Peak EW/NS | Overflow |',
      '| --- | ---: | ---: | --- | --- | ---: |']
    a=result['primary']['arms']
    for s,label in LABELS.items():
        v=a[str(s)];lines.append(f"| {label} | {v['queue_area']} | {v['departures']} | {v['final_queue_ew']}/{v['final_queue_ns']} | {v['maxq_ew']}/{v['maxq_ns']} | {v['overflow']} |")
    lines += ['', '| V4 warm8 vs reference | Area improvement % | W/T/L | Departure difference |', '| --- | ---: | --- | ---: |']
    for s,v in result['primary']['comparisons'].items():lines.append(f"| {v['reference']} | {v['queue_area_improvement_percent']:.3f} | {v['wins']}/{v['ties']}/{v['losses']} | {v['departures_difference']} |")
    lines += ['', '## Groups', '', '| Group | V4 area | vs current native1 % | vs MA8 native8 % | vs V3 % |','| --- | ---: | ---: | ---: | ---: |']
    for g,scope in result['groups'].items():
        cp=scope['comparisons'];lines.append(f"| {g} | {scope['arms']['1']['queue_area']} | {cp['3']['queue_area_improvement_percent']:.3f} | {cp['4']['queue_area_improvement_percent']:.3f} | {cp['5']['queue_area_improvement_percent']:.3f} |")
    for g,scope in result['stress'].items():
        lines += ['',f'## Stress: {g}','',json.dumps(scope,ensure_ascii=False)]
    lines += ['', 'All adverse case IDs, directional results, complete metrics and uncertainty definitions are retained in the companion JSON.']
    (OUT/(name+'.md')).write_text('\n'.join(lines)+'\n',encoding='utf-8')
    return result
def main():
    specs={'fresh_synthetic':ROOT/'quarantine/fresh_synthetic_data/fresh_final_manifest.json',
      'fresh_public':ROOT/'quarantine/fresh_public_data/fresh_public_manifest.json',
      'seen_v3_synthetic':ROOT.parent/'optimization_v3/data/final_holdout_manifest.json',
      'seen_v3_public':ROOT.parent/'optimization_v3/public_data/external_test_manifest.json'}
    results={name:process(name,m) for name,m in specs.items()}
    brief={name:{'cases':r['primary']['case_count'],'areas':{s:v['queue_area'] for s,v in r['primary']['arms'].items()},
      'improvement':{LABELS[int(s)]:v['queue_area_improvement_percent'] for s,v in r['primary']['comparisons'].items()}}
      for name,r in results.items()}
    (OUT/'brief.json').write_text(json.dumps(brief,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps(brief,ensure_ascii=False,indent=2))
if __name__=='__main__':main()
