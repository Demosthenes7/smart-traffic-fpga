"""Materialize the predeclared fresh synthetic test ONLY after V4 admission.

No command runs without a matching explicit V4 freeze record. The predeclared
seed plan and generator snapshot do not change in response to any score.
"""
from __future__ import annotations
import argparse,json
from pathlib import Path

ROOT=Path(__file__).resolve().parent
PROTOCOL_ID='EDA_traffic_AI_V4_fresh_holdout_20261206_v1'


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--freeze-file',type=Path,required=True)
    parser.add_argument('--output',type=Path,default=ROOT/'quarantine/fresh_synthetic_data')
    args=parser.parse_args()
    freeze=json.loads(args.freeze_file.read_text(encoding='utf-8-sig'))
    if freeze.get('protocol_id')!=PROTOCOL_ID or freeze.get('frozen_for_fresh_final') is not True:
        raise ValueError('A matching explicit V4 frozen_for_fresh_final admission is required')
    if not freeze.get('selected_model') or not (freeze.get('selected_control') or freeze.get('control')):
        raise ValueError('Freeze record must identify selected_model and control/selected_control')
    args.output=args.output.resolve()
    if args.output!=ROOT.resolve() and ROOT.resolve() not in args.output.parents:
        raise ValueError('Output must stay in optimization_v4; V3/active data cannot be overwritten')
    plan=json.loads((ROOT/'quarantine/fresh_synthetic_seed_plan.json').read_text(encoding='utf-8'))
    source=ROOT/'quarantine/v3_generator_snapshot.py'
    namespace={'__name__':'frozen_v3_generator_for_v4','__file__':str(source)}
    exec(compile(source.read_text(encoding='utf-8'),str(source),'exec'),namespace)
    args.output.mkdir(parents=True,exist_ok=True)
    trace=args.output/'fresh_final_traces.txt';details=[]
    with trace.open('w',encoding='utf-8',newline='\n') as stream:
        for spec in plan['case_plan']:
            if spec['stress']:rows,parameters=namespace['make_stress'](spec['family'],1800,spec['seed'])
            else:rows,parameters=namespace['make_main'](spec['family'],1800,spec['seed'],spec['parameter_extrapolation'])
            if len(rows)!=1800 or any(row!=(0,0,0,0) for row in rows[-180:]):raise AssertionError('Generator contract differs')
            for ew,ns,priority,ped in rows:stream.write(f"{spec['id']} {ew} {ns} {priority} {ped}\n")
            record={**spec,'name':spec['name'],'paired_group':f"V4/fresh/{spec['family']}/{spec['seed']}",
                    'stratum':'stress' if spec['stress'] else ('extended_range_relative_to_V3' if spec['parameter_extrapolation'] else 'standard_range'),
                    'range_extension_reference':'V3_original_training_only;V4augmentation covers both ranges',
                    'claims_out_of_distribution_for_v4':False,
                    'parameters':parameters,**namespace['stats'](rows,1620)}
            details.append(record)
    manifest={'version':'V4_fresh_synthetic_after_freeze','protocol_id':PROTOCOL_ID,'dataset_role':'fresh_final_holdout',
              'case_count':99,'main_cases':96,'stress_cases':3,'seconds_per_case':1800,'drain_seconds':180,'rows':178200,
              'trace_file':trace.name,'case_details':details,'cases':[d['name'] for d in details],
              'main_families':plan['main_families'],'replicas_per_main_family':16,
              'freeze_record':str(args.freeze_file),'model_and_policy_frozen_before_materialization':True,
              'used_for_training_or_selection':False,'performance_filtering':False,
              'stress_note':plan['stress_note'],'generator_snapshot':str(source)}
    (args.output/'fresh_final_manifest.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print('V4_FRESH_FINAL_MATERIALIZED_AFTER_FREEZE',len(details),manifest['rows'])


if __name__=='__main__':main()
