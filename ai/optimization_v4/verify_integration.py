"""Independent frozen eight-arm reference against supplied actual RTL CSVs."""
import json,os,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parent
V3=Path(os.environ.get('TRAFFIC_V3_ROOT',str(ROOT.parent/'optimization_v3')))
sys.path[:0]=[str(ROOT),str(V3)]
import evaluate_frozen as evaluator
import verify_v3_trace as verifier

def go(tag):
    freeze,new,old,v2,kernel=evaluator.initialize()
    arithmetic=evaluator.ref.arithmetic_audit(new,'cuda')
    output=ROOT/'results'/f'{tag}_reference'
    meta=evaluator.dataset(ROOT/f'rtl_inputs/{tag}_input.txt',None,output/tag,(new,old,v2),8,'cuda','actual_RTL_reference_check_not_performance_selection')
    tc=verifier.compare_traces(ROOT/f'rtl_inputs/{tag}_trace.csv',Path(meta['trace']))
    mc=verifier.compare_metrics(ROOT/f'rtl_inputs/{tag}_metrics.csv',Path(meta['metrics']))
    report={'passed':tc['passed'] and mc['passed'],'trace_comparison':tc,'metrics_comparison':mc,
      'reference_metadata':meta,'kernel':kernel,'neural_integer_arithmetic':arithmetic,
      'evidence_scope':'Eight actual controller/statistics/MPC RTL arms; two actual neural engines and actual V4 bootstrap. Full ten-arm performance remains event-reference.'}
    (ROOT/'results'/f'{tag}_verification.json').write_text(json.dumps(report,indent=2)+'\n')
    print('V4_RTL_CROSSCHECK '+json.dumps({'tag':tag,'passed':report['passed'],'rows':tc['rows'],'trace_mismatches':tc['mismatch_count'],'metric_mismatches':mc['mismatch_count']}),flush=True)
    if not report['passed']:raise SystemExit(1)
