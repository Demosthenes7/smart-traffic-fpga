"""Append fixed Xuancheng train/validation cases to unchanged V3 synthetic data.

Only training and validation are read. No temporal/city/final holdout is loaded.
Public seed values identify deterministic imported cases; they do not synthesize,
thin, duplicate, or time-compress public observations.
"""
from pathlib import Path
import collections
import copy
import json
import numpy as np

ROOT=Path(__file__).resolve().parent
V3=ROOT.parent
FAMILY='public_xuancheng_boundary_aggregate'


def main():
    output=ROOT/'mixed_v3_data';output.mkdir(exist_ok=True)
    used_seeds=set();used_groups=set();summaries=[]
    for split,seed_base in [('train',920010000),('validation',930010000)]:
        synthetic_meta=json.loads((V3/f'data/{split}_manifest.json').read_text())
        public_meta=json.loads((ROOT/f'adapted_v3/{split}_manifest.json').read_text())
        synthetic=np.loadtxt(V3/f'data/{split}_traces.txt',dtype=np.int64)
        public=np.loadtxt(ROOT/f'adapted_v3/{split}_traces.txt',dtype=np.int64)
        seconds=1800;drain=180
        details=[];blocks=[];identity_checks=[]
        for source_index,origin in enumerate(synthetic_meta['case_details']):
            block=synthetic[source_index*seconds:(source_index+1)*seconds].copy()
            detail=copy.deepcopy(origin);case_id=len(details)
            detail.update(id=case_id,source_kind='original_v3_synthetic',source_case_id=origin['id'],
                          source_manifest=str(V3/f'data/{split}_manifest.json'),
                          source_values_changed=False)
            block[:,0]=case_id
            assert np.array_equal(block[:,1:],synthetic[source_index*seconds:(source_index+1)*seconds,1:])
            identity_checks.append({'id':case_id,'source_case_id':origin['id'],'all_four_non_id_columns_identical':True})
            blocks.append(block);details.append(detail)
        synthetic_count=len(details)
        for source_index,origin in enumerate(public_meta['case_details']):
            block=public[source_index*seconds:(source_index+1)*seconds].copy();case_id=len(details)
            assert block.shape==(seconds,5)
            block[:,0]=case_id
            detail=copy.deepcopy(origin)
            sums=block[:,1:3].sum(0)
            active=block[:seconds-drain,1:3]
            detail.update(id=case_id,family=FAMILY,name=f"{FAMILY}/{origin['source_date']}/{origin['source_interval_seconds'][0]}",
                          replica=source_index,seed=seed_base+source_index,
                          paired_group=f"mixed_public/{split}/Xuancheng/{origin['source_date']}/{origin['source_interval_seconds'][0]}",
                          source_kind='public_city_boundary_aggregate',source_case_id=origin['id'],
                          stratum='public_real_traffic_derived_simulation_demand',stress=False,
                          day=origin['source_date'],timebucket=origin['source_interval_seconds'],
                          seed_usage='unique case identity only; public counts are imported exactly, no RNG generates these observations',
                          source_manifest=str(ROOT/f'adapted_v3/{split}_manifest.json'),
                          arrivals_ew=int(sums[0]),arrivals_ns=int(sums[1]),
                          mean_ew=float(block[:,1].mean()),mean_ns=float(block[:,2].mean()),
                          active_mean_ew=float(active[:,0].mean()),active_mean_ns=float(active[:,1].mean()),
                          max_ew=int(block[:,1].max()),max_ns=int(block[:,2].max()),
                          priority_event_seconds=0,pedestrian_event_seconds=0,
                          full_24h_source_unchanged=True,
                          generation_notes='Same-second sum of verified public boundary entrances; no time compression/clipping/duplication. First1620s exact source, last180s artificial evaluation drain. Full-day NPZ retained for raw audit.')
            blocks.append(block);details.append(detail)
        combined=np.vstack(blocks)
        for detail in details:
            if detail['seed'] in used_seeds:raise ValueError('Duplicate seed identity across mixed roles')
            if detail['paired_group'] in used_groups:raise ValueError('Duplicate paired_group across mixed roles')
            used_seeds.add(detail['seed']);used_groups.add(detail['paired_group'])
            block=combined[detail['id']*seconds:(detail['id']+1)*seconds]
            assert np.all(block[:,0]==detail['id'])
            assert np.all(block[-drain:,1:]==0) and np.all(block[:,3:]==0)
            assert np.all((block[:,1:3]>=0)&(block[:,1:3]<=15))
            assert block[:,1].sum()==detail['arrivals_ew'] and block[:,2].sum()==detail['arrivals_ns']
        families=list(synthetic_meta['main_families'])+[FAMILY]
        meta={'version':'mixed_v3_synthetic_plus_public_boundary_v1','dataset_role':'optimization_train' if split=='train' else 'policy_validation',
              'split':split,'seed_base':None,'public_case_identity_seed_base':seed_base,
              'maximum_input':15,'observed_maximum_input':int(combined[:,1:3].max()),
              'seconds_per_case':seconds,'drain_seconds':drain,'main_families':families,
              'case_counts_by_family':dict(collections.Counter(d['family'] for d in details)),
              'main_cases':len(details),'case_count':len(details),'stress_cases':0,'rows':len(combined),
              'synthetic_cases':synthetic_count,'public_cases':len(details)-synthetic_count,
              'cases':[d['name'] for d in details],'case_details':details,
              'trace_file':f'{split}_traces.txt','trace_columns':['case_id','ew','ns','priority_request','pedestrian_request'],
              'frozen_before_policy_evaluation':True,'construction_uses_model_or_scores':False,
              'synthetic_values_changed':False,'synthetic_verification':identity_checks,
              'public_dates':['2023-04-01','2023-04-02'] if split=='train' else ['2023-04-03'],
              'excluded_holdouts':['Xuancheng2023-04-04','Jinan all source variants','Hangzhou all source variants','all existing synthetic final_holdout'],
              'no_temporal_or_city_holdout_file_read':True,
              'public_raw_audit':'Full continuous aggregate NPZ and per-entry counts remain separate, unchanged.',
              'generation_notes':'Imported public observations first1620s; fixed180s artificial drain applies only to evaluation fragments. Training reader excludes drain and constructs windows within cases.',
              'source_evaluation_edits':str(ROOT/'evaluation_edits.json')}
        np.savetxt(output/f'{split}_traces.txt',combined,fmt='%d')
        (output/f'{split}_manifest.json').write_text(json.dumps(meta,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
        summaries.append({'split':split,'cases':len(details),'synthetic_cases':synthetic_count,'public_cases':len(details)-synthetic_count,
                          'rows':len(combined),'observed_maximum_input':meta['observed_maximum_input'],'directory':str(output)})
    (output/'construction_summary.json').write_text(json.dumps({'splits':summaries,'all_seeds_unique_across_roles':True,
        'all_paired_groups_unique_across_roles':True,'model_training_executed':False,'source_synthetic_values_unchanged':True},ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps(summaries,ensure_ascii=False,indent=2))


if __name__=='__main__':main()
