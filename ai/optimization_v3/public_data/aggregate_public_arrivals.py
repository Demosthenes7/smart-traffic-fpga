"""Aggregate verified city-boundary demand, retaining full-day raw counts.

This is a single-junction SIMULATION ADAPTATION of multiple city entrances,
not a measured single-junction signal or a time-compressed/duplicated series.
Closed-loop1800s excerpts replace their final180s by artificial evaluation drain;
full continuous arrays remain unchanged and are the forecast-training source.
"""
from __future__ import annotations
import argparse
import json
from pathlib import Path
import numpy as np

ROOT=Path(__file__).resolve().parent
CASE_SECONDS=1800
DRAIN_SECONDS=180


def statistics(array):
    values,counts=np.unique(array,return_counts=True)
    return {'seconds':len(array),'vehicles_ew_ns':[int(v) for v in array.sum(0,dtype=np.uint64)],
            'mean_ew_ns':[float(v) for v in array.mean(0)],'max_ew_ns':[int(v) for v in array.max(0)],
            'seconds_either_above15':int((array>15).any(1).sum()),'bins_above3':int((array>3).sum()),
            'bin_histogram':{str(int(v)):int(c) for v,c in zip(values,counts)}}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root',type=Path,default=ROOT)
    parser.add_argument('--export-holdout',action='store_true',help='Also construct holdout evaluation fragments; never uses model scores')
    args=parser.parse_args();root=args.root
    extraction=json.loads((root/'extraction_manifest.json').read_text())
    records=[]
    for source in extraction['files']:
        meta=json.loads(Path(source['metadata']).read_text())
        original=np.load(source['npz'])['entry_counts']
        axes=np.array([entry['axis_index'] for entry in meta['entrances']])
        aggregate=np.column_stack([original[:,axes==axis].sum(1,dtype=np.uint64) for axis in (0,1)]).astype(np.uint32)
        assert int(aggregate.sum(dtype=np.uint64))==int(original.sum(dtype=np.uint64))==source['selected_generated_events']
        target=root/'aggregates'/source['city']/Path(source['source_file']).stem
        target.parent.mkdir(parents=True,exist_ok=True)
        np.savez_compressed(target.with_suffix('.npz'),arrivals=aggregate)
        record={'city':source['city'],'network':source['network'],'source_file':source['source_file'],
                'source_date':source['source_calendar_date'],'role':source['role'],
                'aggregate_npz':str(target.with_suffix('.npz')),'per_entry_npz':source['npz'],
                'source_metadata':source['metadata'],'data_origin':'public real-traffic-derived CityFlow scheduled boundary generation demand',
                'adaptation':'sum all verified same-city entrance counts by local geometric EW/NS axis at the SAME second',
                'not_original_single_junction_measurement':True,'time_compression':False,'clipping':False,'duplication':False,
                'entrances':len(axes),'entrances_ew_ns':[int((axes==axis).sum()) for axis in (0,1)],
                'units':'scheduled vehicles per1-second bin; unsigned32 raw counts',
                'array':'arrivals[second,axis(EW0 NS1)]','statistics':statistics(aggregate),
                'count_conservation_verified':True,'source_url':meta['source_url']}
        target.with_suffix('.json').write_text(json.dumps(record,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
        records.append(record)

    exported=[];edits=[]
    roles=[('train','optimization_train'),('validation','policy_validation')]
    if args.export_holdout:roles.append(('temporal_holdout','final_holdout'))
    folder=root/'adapted_v3';folder.mkdir(parents=True,exist_ok=True)
    for role,dataset_role in roles:
        sources=[r for r in records if r['city']=='Xuancheng' and r['role']==role]
        details=[];case=0;names=[]
        with (folder/f'{role}_traces.txt').open('w',encoding='utf-8',newline='\n') as stream:
            for record in sources:
                array=np.load(record['aggregate_npz'])['arrivals']
                for start in range(0,len(array)-CASE_SECONDS+1,CASE_SECONDS):
                    original=array[start:start+CASE_SECONDS]
                    derived=original.copy()
                    derived[-DRAIN_SECONDS:]=0
                    name=f"Xuancheng/{record['source_date']}/seconds_{start}_{start+CASE_SECONDS}"
                    for ew,ns in derived:stream.write(f'{case} {int(ew)} {int(ns)} 0 0\n')
                    detail={'id':case,'name':name,'family':'public_Xuancheng_boundary_aggregate','seed':None,
                            'seed_usage':'none: exact existing source counts, no random generation or sampling',
                            'data_origin':record['data_origin'],'source_file':record['source_file'],'source_url':record['source_url'],
                            'source_date':record['source_date'],'source_aggregate_npz':record['aggregate_npz'],
                            'source_interval_seconds':[start,start+CASE_SECONDS],
                            'retained_real_demand_interval_seconds':[start,start+CASE_SECONDS-DRAIN_SECONDS],
                            'artificial_drain_interval_in_case':[CASE_SECONDS-DRAIN_SECONDS,CASE_SECONDS],
                            'original_tail_vehicles_ew_ns':[int(v) for v in original[-DRAIN_SECONDS:].sum(0,dtype=np.uint64)],
                            'evaluation_vehicles_ew_ns':[int(v) for v in derived.sum(0,dtype=np.uint64)],
                            'max_input_ew_ns':[int(v) for v in derived.max(0)],
                            'protocol_anomaly_seconds_above15':int((derived>15).any(1).sum()),
                            'no_clipping':True,'priority_and_pedestrian_requests':'zero: public file has vehicle demand only'}
                    details.append(detail);edits.append({'split':role,**detail});names.append(name);case+=1
        manifest={'version':'public_boundary_aggregate_adapter_v1','dataset_role':dataset_role,'split':role,
                  'seed_base':None,'seconds_per_case':CASE_SECONDS,'drain_seconds':DRAIN_SECONDS,
                  'main_families':['public_Xuancheng_boundary_aggregate'],'replicas_per_main_family':case,
                  'main_cases':case,'stress_cases':0,'case_count':case,'rows':case*CASE_SECONDS,'cases':names,'case_details':details,
                  'construction':'Non-overlapping1800s source intervals; first1620s copied exactly, final180s zeroed ONLY in derived evaluation trace.',
                  'forecast_training_source':'Use full continuous aggregate NPZ, not artificial-drain evaluation traces.',
                  'do_not_train_forecast_on_inserted_drain':True,'full_day_raw_source_unchanged':True,
                  'external_city_holdouts':['Jinan','Hangzhou'],'all_counts_above15_preserved':True,
                  'split_rule':'2023-04-01/02 train,04-03 validation,04-04 temporal holdout; whole calendar files never cross roles',
                  'model_or_control_scores_used':False}
        path=folder/f'{role}_manifest.json';path.write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
        exported.append({'split':role,'cases':case,'rows':case*CASE_SECONDS,'trace':str(folder/f'{role}_traces.txt'),'manifest':str(path)})
    (root/'evaluation_edits.json').write_text(json.dumps({'meaning':'ARTIFICIAL evaluation-only drain edits; original full-day NPZ unchanged',
        'case_seconds':CASE_SECONDS,'drain_seconds':DRAIN_SECONDS,'cases':edits},ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    result={'aggregation':'same-second sum of verified virtual-boundary roads by geometric axis; single-junction simulation adaptation',
            'raw_continuous_sources':records,'closed_loop_evaluation_exports':exported,
            'actual_single_junction_measurement_claim':False,'raw_counts_conserved':True,
            'raw_over_15_policy':'retained and reported; never clipped or silently deleted',
            'no_time_compression_no_duplication':True,'training_roles_fixed_before_model_scores':True}
    (root/'aggregate_manifest.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps({'continuous_files':len(records),'exports':exported},ensure_ascii=False,indent=2))


if __name__=='__main__':main()
