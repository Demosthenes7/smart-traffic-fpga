"""Parse unopened Apr05/06 only after matching V4 FINAL_SELECTION admission.

Reuses the frozen V3 boundary entrance/events extraction and SAME-second axis
aggregation. Does not run its evaluation exporter, which replaces tail data.
Every raw1800-second block here receives180 newly appended zero seconds.
"""
from __future__ import annotations
import argparse,importlib.util,json,sys
from pathlib import Path
import numpy as np

ROOT=Path(__file__).resolve().parent
V3=ROOT.parent/'optimization_v3'
PROTOCOL_ID='EDA_traffic_AI_V4_fresh_holdout_20261206_v1'
DATES=('2023-04-05','2023-04-06')


def validate_admission(path:Path) -> dict:
    freeze=json.loads(path.read_text(encoding='utf-8-sig'))
    if freeze.get('protocol_id')!=PROTOCOL_ID or freeze.get('frozen_for_fresh_final') is not True:
        raise ValueError('A matching explicit V4 frozen_for_fresh_final admission is required')
    if not freeze.get('selected_model') or not (freeze.get('selected_control') or freeze.get('control')):
        raise ValueError('Freeze must identify both selected_model and control/selected_control')
    return freeze


def utility(path:Path,name:str):
    spec=importlib.util.spec_from_file_location(name,path)
    if spec is None or spec.loader is None:raise RuntimeError('Missing frozen V3 extraction utility')
    module=importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--freeze-file',type=Path,required=True)
    parser.add_argument('--output',type=Path,default=ROOT/'quarantine/fresh_public_data')
    args=parser.parse_args()
    # No fresh metadata/raw file is opened above this admission boundary.
    freeze=validate_admission(args.freeze_file)
    output=args.output.resolve()
    if output!=ROOT.resolve() and ROOT.resolve() not in output.parents:
        raise ValueError('Output must stay in optimization_v4; V3/active project data cannot be overwritten')
    availability=json.loads((ROOT/'PUBLIC_HOLDOUT_AVAILABILITY.json').read_text(encoding='utf-8-sig'))
    records={r['calendar_date']:r for r in availability['records']}
    if set(records)!=set(DATES):raise ValueError('The declared two holdout dates must both be present')
    sources=json.loads((V3/'public_data/source_manifest.json').read_text(encoding='utf-8-sig'))
    roadnets=[s for s in sources['files'] if s['kind']=='roadnet' and s['city']=='Xuancheng']
    if len(roadnets)!=1:raise ValueError('Expected one frozen Xuancheng roadnet')
    roadnet_source=roadnets[0];roadnet_path=Path(roadnet_source['local_path'])
    if roadnet_path.stat().st_size!=roadnet_source['expected_bytes']:raise ValueError('Incomplete existing roadnet')
    roadnet=json.loads(roadnet_path.read_text(encoding='utf-8-sig'))
    # Module import is also after admission; no V3 main function is executed.
    sys.dont_write_bytecode=True
    extraction=utility(V3/'public_data/extract_public_arrivals.py','v4_frozen_v3_boundary_extraction')
    aggregation=utility(V3/'public_data/aggregate_public_arrivals.py','v4_frozen_v3_axis_statistics')
    output.mkdir(parents=True,exist_ok=True)
    arrays={};source_records=[];extract_records=[]
    quarantine=(ROOT/'quarantine/raw').resolve()
    for date in DATES:
        record=records[date];raw_path=Path(record['local_path']).resolve()
        if quarantine not in raw_path.parents:raise ValueError('Fresh raw input must be the declared local quarantine')
        if raw_path.name!=f"data_{date.replace('-','_')}_type_filtered.json" or raw_path.stat().st_size!=record['size']:
            raise ValueError('Quarantine raw file name/byte length differs from metadata')
        item={'city':'Xuancheng','network':roadnet_source['network'],'name':record['name'],
              'url':record['download_url'],'local_path':str(raw_path),'calendar_date':date,'role':'fresh_public_final_holdout'}
        summary,metadata=extraction.extract_file(item,roadnet,2.0,output)
        if metadata['time_quality']['invalid_time_records']:
            raise ValueError('Invalid scheduled times found; extraction retained for review, no silently incomplete public export')
        with np.load(summary['npz'],allow_pickle=False) as archive:entry=np.array(archive['entry_counts'],copy=True)
        axes=np.asarray([e['axis_index'] for e in metadata['entrances']],dtype=np.int64)
        aggregate=np.column_stack([entry[:,axes==axis].sum(1,dtype=np.uint64) for axis in (0,1)])
        if aggregate.shape!=(86400,2):
            raise ValueError('Raw date is not exactly86400seconds; extracted arrays preserved, no cropping/forced48cases permitted')
        if np.any(aggregate>np.iinfo(np.uint32).max):raise OverflowError('Do not wrap raw aggregate counts')
        aggregate=aggregate.astype(np.uint32)
        if int(aggregate.sum(dtype=np.uint64))!=int(entry.sum(dtype=np.uint64)) or int(aggregate.sum(dtype=np.uint64))!=metadata['selected_generated_events']:
            raise AssertionError('Raw entrance/axis/selected-event count conservation failed')
        destination=output/'aggregates'/Path(record['name']).stem
        destination.parent.mkdir(parents=True,exist_ok=True)
        np.savez_compressed(destination.with_suffix('.npz'),arrivals=aggregate)
        stats=aggregation.statistics(aggregate)
        source_record={'city':'Xuancheng','source_file':record['name'],'source_date':date,
          'role':'fresh_public_final_holdout','source_url':record['download_url'],'raw_source':str(raw_path),
          'aggregate_npz':str(destination.with_suffix('.npz')),'per_entry_npz':summary['npz'],'source_metadata':summary['metadata'],
          'original_seconds':86400,'selected_generated_events':metadata['selected_generated_events'],
          'source_records':metadata['source_records'],'excluded_records':metadata['excluded_records'],
          'entrances':len(axes),'entrances_ew_ns':[int((axes==axis).sum()) for axis in (0,1)],
          'statistics':stats,'same_second_axis_aggregation':True,'count_conservation_verified':True,
          'projected_constant_speed_counts_used':False,'time_compression':False,'clipping':False,'duplication':False,
          'cluster_identity':'Xuancheng/'+date,'not_original_single_junction_measurement':True}
        destination.with_suffix('.json').write_text(json.dumps(source_record,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
        arrays[date]=aggregate;source_records.append(source_record);extract_records.append(summary)
    trace=output/'fresh_public_traces.txt';details=[];totals=np.zeros(2,dtype=np.uint64)
    with trace.open('w',encoding='utf-8',newline='\n') as stream:
        for date in DATES:
            array=arrays[date];record=records[date]
            for start in range(0,86400,1800):
                end=start+1800;segment=array[start:end];case=1000+len(details)
                counts=segment.sum(0,dtype=np.uint64);totals+=counts
                for ew,ns in segment:stream.write(f'{case} {int(ew)} {int(ns)} 0 0\n')
                for _ in range(180):stream.write(f'{case} 0 0 0 0\n')
                details.append({'id':case,'name':f'Xuancheng/{date}/{start}-{end}',
                  'family':'public_Xuancheng_'+date,'source_group':date,'city':'Xuancheng','source_date':date,
                  'source_file':record['name'],'source_url':record['download_url'],'role':'fresh_public_final_holdout',
                  'source_aggregate_npz':str(output/'aggregates'/(Path(record['name']).stem+'.npz')),
                  'original_start_second_inclusive':start,'original_end_second_exclusive':end,'original_seconds':1800,
                  'artificial_drain_seconds':180,'simulation_seconds':1980,'drain_is_appended_not_replacement':True,
                  'arrivals_ew':int(counts[0]),'arrivals_ns':int(counts[1]),
                  'max_ew':int(segment[:,0].max()),'max_ns':int(segment[:,1].max()),
                  'seconds_either_above15':int(np.any(segment>15,axis=1).sum()),
                  'seconds_either_above255':int(np.any(segment>255,axis=1).sum()),
                  'seed':case,'identity_seed':case,'seed_kind':'deterministic_chunk_identity_not_random',
                  'paired_group':f'V4fresh/Xuancheng/{date}/{start}-{end}','cluster_identity':'Xuancheng/'+date,
                  'chunks_are_independent_days':False,'stress':False,'stratum':'new_unseen_calendar_date',
                  'time_compression':False,'clipping':False,'duplication':False})
    expected=sum((a.sum(0,dtype=np.uint64) for a in arrays.values()),np.zeros(2,dtype=np.uint64))
    if len(details)!=96 or not np.array_equal(totals,expected):raise AssertionError('Full-day to block conservation failed')
    # Independently reread every exported second against the retained raw arrays.
    by_id={d['id']:d for d in details};positions={case:0 for case in by_id};exported=np.zeros(2,dtype=np.uint64)
    with trace.open(encoding='utf-8') as stream:
        for line in stream:
            case,ew,ns,priority,ped=map(int,line.split());detail=by_id[case];at=positions[case]
            if priority or ped:raise AssertionError('Public vehicle-demand files do not supply these requests')
            original=arrays[detail['source_date']][detail['original_start_second_inclusive']+at] if at<1800 else np.zeros(2,dtype=np.uint32)
            if (ew,ns)!=(int(original[0]),int(original[1])):raise AssertionError('Export changed or omitted an original second')
            positions[case]+=1;exported+=np.asarray([ew,ns],dtype=np.uint64)
    if set(positions.values())!={1980} or not np.array_equal(exported,expected):raise AssertionError('Export length/count conservation failed')
    result={'version':'V4_fresh_public_after_freeze','protocol_id':PROTOCOL_ID,'dataset_role':'fresh_public_final_holdout',
      'freeze_record':str(args.freeze_file),'frozen_selection_snapshot':freeze,'opened_only_after_v4_freeze':True,
      'case_count':96,'cases_per_day':48,'seconds_per_case':1980,'original_seconds_per_case':1800,'drain_seconds':180,
      'rows':190080,'original_rows':172800,'appended_zero_rows':17280,'dates':list(DATES),'trace_file':trace.name,
      'cases':[d['name'] for d in details],'case_details':details,'sources':source_records,'extraction':extract_records,
      'total_arrivals_ew_ns':[int(v) for v in totals],'raw_counts_conserved':True,'every_original_second_compared':True,
      'time_compression':False,'clipping':False,'dropped_original_seconds':0,'model_or_scores_read':False,
      'forecast_training_or_selection_use':False,'public_day_independence':'Only2heldout dates;96chunks are not96independent days; descriptive per-day paired reporting.',
      'data_meaning':'Author-scheduled virtual-boundary generation demand; same-time direction aggregation simulation adaptation, not stop-line or original single-junction measurement.',
      'mapping_reference':{'source':str(V3/'public_data/extract_public_arrivals.py'),'functions':['entrance_map','events','extract_file'],
                           'axis_dominance_ratio':2.0,'route_road':'route[0] only; virtual-origin to immediately controlled target'}}
    (output/'fresh_public_manifest.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print('V4_FRESH_PUBLIC_MATERIALIZED_AFTER_FREEZE',len(details),result['rows'],[int(v) for v in totals],flush=True)


if __name__=='__main__':main()
