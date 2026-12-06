"""Compare supplied actual RTL trace with the frozen independent event model.

Can generate a reference on the Linux server using the existing C++ kernel,
or compare an already generated reference CSV on any host without PyTorch.
No score selects or changes a model/policy. Missing/partial rows fail.
"""
from __future__ import annotations
import argparse,csv,json
from pathlib import Path

ROOT=Path(__file__).resolve().parent
KEYS=('scenario','second','side')
REQUIRED=('arrival_ew','arrival_ns','true_queue_ew','true_queue_ns','internal_queue_ew','internal_queue_ns',
 'stage','phase','service','countdown','green','ped_green','predicted_ew_q4','predicted_ns_q4','prediction_ready',
 'priority_req','ped_req','departures_ew','departures_ns','forecast_ew_all','forecast_ns_all','adaptive_budget','budget_ready','budget_phase')


def compare_traces(actual:Path,reference:Path,maximum_examples:int=40) -> dict:
    examples=[];mismatch_count=0;checks=0;rows=0;cases=set()
    with actual.open(encoding='utf-8-sig',newline='') as af,reference.open(encoding='utf-8-sig',newline='') as rf:
        ar=csv.DictReader(af);rr=csv.DictReader(rf)
        actual_fields=set(ar.fieldnames or []);reference_fields=set(rr.fieldnames or [])
        missing=(set(KEYS)|set(REQUIRED))-actual_fields
        if missing:raise ValueError('Actual RTL trace missing required fields:'+str(sorted(missing)))
        missing=(set(KEYS)|set(REQUIRED))-reference_fields
        if missing:raise ValueError('Independent reference missing required fields:'+str(sorted(missing)))
        common=[field for field in (ar.fieldnames or []) if field in reference_fields]
        unsupported=sorted(actual_fields-reference_fields)
        while True:
            a=next(ar,None);r=next(rr,None)
            if a is None or r is None:
                if a is not None or r is not None:
                    mismatch_count+=1
                    if len(examples)<maximum_examples:examples.append({'field':'row_count','actual_has_extra':a is not None,'reference_has_extra':r is not None,'matched_rows_before_end':rows})
                break
            a={key:int(value) for key,value in a.items()};r={key:int(value) for key,value in r.items()}
            rows+=1;cases.add(a['scenario'])
            for field in common:
                checks+=1
                if a[field]!=r[field]:
                    mismatch_count+=1
                    if len(examples)<maximum_examples:examples.append({'scenario':a['scenario'],'side':a['side'],'second':a['second'],
                       'field':field,'actual_rtl':a[field],'event_reference':r[field]})
    if rows==0:raise ValueError('Empty actual/reference trace')
    return {'passed':mismatch_count==0,'rows':rows,'cases':sorted(cases),'field_checks':checks,
            'fields_compared':common,'actual_extra_fields_not_compared':unsupported,
            'mismatch_count':mismatch_count,'mismatch_examples':examples,
            'actual_trace':str(actual),'event_reference_trace':str(reference),
            'scope':'Per-second public controller state, countdown, queues, departures, numerical forecast buses and adaptive planner handshake. No claim of cycle-level or board measurements.'}


def compare_metrics(actual:Path,reference:Path,maximum_examples:int=40) -> dict:
    def read(path):
        with path.open(encoding='utf-8-sig',newline='') as stream:
            rows=[{k:int(v) for k,v in row.items()} for row in csv.DictReader(stream)]
        indexed={}
        for row in rows:
            key=row['scenario'],row['side']
            if key in indexed:raise ValueError('Duplicate metrics case/side')
            if row.get('safety_errors')!=0:raise ValueError('Nonzero actual/reference safety error')
            indexed[key]=row
        return indexed
    a,r=read(actual),read(reference)
    if set(a)!=set(r):raise ValueError('Actual/reference metric case sets differ')
    examples=[];checks=0;count=0
    for key in sorted(a):
        # Check counts have different time resolution and are not functional
        # outputs. Both safety_errors must independently be zero.
        fields=(set(a[key])&set(r[key]))-{'safety_checks'}
        for field in sorted(fields):
            checks+=1
            if a[key][field]!=r[key][field]:
                count+=1
                if len(examples)<maximum_examples:examples.append({'scenario':key[0],'side':key[1],'field':field,
                    'actual_rtl':a[key][field],'event_reference':r[key][field]})
    return {'passed':count==0,'case_sides':len(a),'field_checks':checks,'mismatch_count':count,
            'mismatch_examples':examples,'excluded_field':'safety_checks: RTL per-clock versus reference per-second monitor counts'}


def main() -> None:
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input',type=Path,help='Same exact five-column input used by supplied RTL run')
    parser.add_argument('--trace',type=Path,required=True)
    parser.add_argument('--metrics',type=Path)
    parser.add_argument('--reference-trace',type=Path)
    parser.add_argument('--reference-metrics',type=Path)
    parser.add_argument('--output',type=Path,default=ROOT/'results/rtl_reference_verification.json')
    parser.add_argument('--reference-prefix',type=Path,default=ROOT/'results/precheck_reference/precheck')
    parser.add_argument('--device',default='cuda')
    args=parser.parse_args()
    metadata={}
    if args.reference_trace is None:
        if args.input is None:raise ValueError('--input is required to generate independent reference')
        import final_reference_eval as reference
        selection,model,old=reference.load_frozen();kernel=reference.initialize_kernel()
        audit=reference.arithmetic_audit(model,args.device)
        metadata=reference.evaluate_dataset(args.input,args.reference_prefix,model,old,args.device)
        metadata.update(kernel=kernel,arithmetic_audit=audit)
        args.reference_trace=Path(metadata['trace'])
        args.reference_metrics=Path(metadata['metrics'])
    result={'actual_source':'supplied ModelSim RTL trace','reference_source':'independent frozen event model plus checked C++ MPC',
            'trace_comparison':compare_traces(args.trace,args.reference_trace),'generated_reference_metadata':metadata}
    if args.metrics is not None:
        if args.reference_metrics is None:raise ValueError('Reference metrics required for actual-metrics comparison')
        result['metrics_comparison']=compare_metrics(args.metrics,args.reference_metrics)
    result['passed']=result['trace_comparison']['passed'] and result.get('metrics_comparison',{'passed':True})['passed']
    args.output.parent.mkdir(parents=True,exist_ok=True)
    args.output.write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps({'passed':result['passed'],'rows':result['trace_comparison']['rows'],
          'trace_mismatches':result['trace_comparison']['mismatch_count'],
          'metric_mismatches':result.get('metrics_comparison',{}).get('mismatch_count'),'output':str(args.output)},ensure_ascii=False))
    raise SystemExit(0 if result['passed'] else 1)


if __name__=='__main__':main()
