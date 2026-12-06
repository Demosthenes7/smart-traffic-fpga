"""Export frozen external tests without clipping, dropping or time compression.

Select only Xuancheng2023-04-04 and Jinan/Hangzhou external-city holdouts from
raw_continuous_sources. Every original1800-second block is followed by180 NEW
zero-arrival seconds; no original observations are replaced. No model is read.
"""
from __future__ import annotations
import argparse,json
from pathlib import Path
import numpy as np

ROOT=Path(__file__).resolve().parent
ORIGINAL_SECONDS=1800
DRAIN_SECONDS=180
SIMULATION_SECONDS=ORIGINAL_SECONDS+DRAIN_SECONDS
FIRST_CASE=100
GROUP_ORDER={'Xday4':0,'Jinan':1,'Hangzhou':2}


def group_for(source: dict) -> str:
    if source['role']=='temporal_holdout':
        if source['city']!='Xuancheng' or source['source_date']!='2023-04-04':
            raise ValueError('Temporal external test is restricted to Xuancheng2023-04-04')
        return 'Xday4'
    if source['role']=='external_city_holdout' and source['city'] in ('Jinan','Hangzhou'):
        return source['city']
    raise ValueError('Not an allowed external holdout role/city')


def load_sources(manifest_path: Path) -> list[dict]:
    manifest=json.loads(manifest_path.read_text(encoding='utf-8-sig'))
    sources=[dict(s) for s in manifest['raw_continuous_sources']
             if s['role'] in ('temporal_holdout','external_city_holdout')]
    if len(sources)!=7:raise ValueError('Expected1temporal-day source and6external-city files')
    keys=[]
    for source in sources:
        source['source_group']=group_for(source)
        key=source['city']+'/'+source['source_file']
        if key in keys:raise ValueError('Duplicate continuous source')
        keys.append(key)
        if source.get('time_compression') or source.get('clipping') or source.get('duplication'):
            raise ValueError('Source must be an unmodified continuous arrival series')
        if not source.get('count_conservation_verified'):
            raise ValueError('Raw source lacks verified count conservation')
    sizes={group:sum(s['source_group']==group for s in sources) for group in GROUP_ORDER}
    if sizes!={'Xday4':1,'Jinan':3,'Hangzhou':3}:raise ValueError(f'Unexpected sources{sizes}')
    return sorted(sources,key=lambda s:(GROUP_ORDER[s['source_group']],s['source_file']))


def source_path(source: dict,root: Path) -> Path:
    p=Path(source['aggregate_npz'])
    if p.exists():return p
    # Portable fallback keeps the same city/file identity, never substitutes data.
    p=root/'aggregates'/source['city']/(Path(source['source_file']).stem+'.npz')
    if not p.exists():raise FileNotFoundError(source['aggregate_npz'])
    return p


def build(manifest_path: Path,output: Path) -> dict:
    sources=load_sources(manifest_path)
    output.mkdir(parents=True,exist_ok=True)
    trace=output/'external_test_traces.txt'
    case_details=[];source_details=[]
    total_raw=np.zeros(2,dtype=np.int64);total_export=np.zeros(2,dtype=np.int64)
    with trace.open('w',encoding='utf-8',newline='\n') as stream:
        for source in sources:
            p=source_path(source,manifest_path.parent)
            with np.load(p,allow_pickle=False) as archive:
                arrivals=np.array(archive['arrivals'],copy=True)
            if arrivals.ndim!=2 or arrivals.shape[1]!=2 or not np.issubdtype(arrivals.dtype,np.integer) or np.any(arrivals<0):
                raise ValueError(f'Expected nonnegative integer arrivals[T,2]:{p}')
            expected_seconds=86400 if source['source_group']=='Xday4' else 3600
            if len(arrivals)!=expected_seconds or len(arrivals)%ORIGINAL_SECONDS:
                raise ValueError('Every continuous source must be fully covered by nonoverlapping1800-second blocks')
            counts=arrivals.sum(axis=0,dtype=np.int64)
            if counts.tolist()!=source['statistics']['vehicles_ew_ns']:
                raise ValueError('Continuous source differs from recorded raw arrival counts')
            group=source['source_group'];source_id=source['city']+'/'+source['source_file']
            cluster=source['city']+'/'+source['source_date'] if group=='Xday4' else 'city/'+source['city']
            source_record={k:source[k] for k in ('city','source_file','source_date','role','source_url','data_origin','adaptation')}
            source_record.update(source_id=source_id,source_group=group,aggregate_npz=str(p),
                                 original_seconds=len(arrivals),original_arrivals_ew=int(counts[0]),original_arrivals_ns=int(counts[1]),
                                 chunks=len(arrivals)//ORIGINAL_SECONDS,cluster_identity=cluster,
                                 variants_are_independent_days=False,
                                 not_original_single_junction_measurement=source.get('not_original_single_junction_measurement',True))
            source_details.append(source_record)
            total_raw+=counts
            for start in range(0,len(arrivals),ORIGINAL_SECONDS):
                end=start+ORIGINAL_SECONDS;segment=arrivals[start:end]
                case_id=FIRST_CASE+len(case_details)
                segment_counts=segment.sum(axis=0,dtype=np.int64)
                for ew,ns in segment:
                    stream.write(f'{case_id} {int(ew)} {int(ns)} 0 0\n')
                for _ in range(DRAIN_SECONDS):stream.write(f'{case_id} 0 0 0 0\n')
                total_export+=segment_counts
                case_details.append({
                    'id':case_id,'name':f'{group}/{Path(source["source_file"]).stem}/{start}-{end}',
                    'family':group,'source_group':group,'city':source['city'],'source_date':source['source_date'],
                    'source_file':source['source_file'],'source_id':source_id,'source_role':source['role'],
                    'source_url':source['source_url'],'source_aggregate_npz':str(p),
                    'original_start_second_inclusive':start,'original_end_second_exclusive':end,
                    'original_seconds':ORIGINAL_SECONDS,'artificial_drain_seconds':DRAIN_SECONDS,
                    'simulation_seconds':SIMULATION_SECONDS,'drain_is_appended_not_replacement':True,
                    'cluster_identity':cluster,'chunks_are_independent_days':False,
                    'variants_are_independent_days':False,
                    'seed':case_id,'identity_seed':case_id,'seed_kind':'deterministic_case_identity_not_random',
                    'paired_group':f'external/{source_id}/{start}-{end}',
                    'stratum':'external_temporal_holdout' if group=='Xday4' else 'external_city_holdout',
                    'stress':False,'arrivals_ew':int(segment_counts[0]),'arrivals_ns':int(segment_counts[1]),
                    'original_arrivals_ew':int(segment_counts[0]),'original_arrivals_ns':int(segment_counts[1]),
                    'max_ew':int(segment[:,0].max()),'max_ns':int(segment[:,1].max()),
                    'raw_mean_ew':float(segment_counts[0]/ORIGINAL_SECONDS),'raw_mean_ns':float(segment_counts[1]/ORIGINAL_SECONDS),
                    'seconds_either_above15':int(np.any(segment>15,axis=1).sum()),
                    'time_compression':False,'clipping':False,'duplication':False,
                })
    if len(case_details)!=60 or not np.array_equal(total_raw,total_export):
        raise AssertionError('External coverage or count conservation failed')
    manifest={
        'version':'v3_external_uncompressed_public_test_v1','dataset_role':'frozen_external_public_test',
        'construction_phase':'after model/policy freeze per authorized task; never used for selection',
        'used_for_training':False,'used_for_model_selection':False,'reads_model_scores':False,
        'source_manifest':str(manifest_path),'trace_file':trace.name,'trace_columns':['case_id','ew','ns','priority','pedestrian'],
        'first_case_id':FIRST_CASE,'case_count':60,'seconds_per_case':SIMULATION_SECONDS,
        'original_seconds_per_case':ORIGINAL_SECONDS,'drain_seconds':DRAIN_SECONDS,'drain_is_appended_not_replacement':True,
        'rows':60*SIMULATION_SECONDS,'original_rows':60*ORIGINAL_SECONDS,'artificial_zero_rows':60*DRAIN_SECONDS,
        'original_arrivals_ew':int(total_raw[0]),'original_arrivals_ns':int(total_raw[1]),
        'exported_arrivals_ew':int(total_export[0]),'exported_arrivals_ns':int(total_export[1]),
        'groups':{group:{'cases':sum(c['source_group']==group for c in case_details),
                         'source_files':sum(s['source_group']==group for s in source_details),
                         'independent_cluster':next(s['cluster_identity'] for s in source_details if s['source_group']==group)}
                  for group in GROUP_ORDER},
        'sources':source_details,'cases':[c['name'] for c in case_details],'case_details':case_details,
        'time_compression':False,'clipping':False,'duplication':False,'dropped_original_seconds':0,
        'case_reset_condition':'Every paired chunk starts from the same reset state; appended zero-drain and reset boundaries are artificial, not observations from the source day.',
        'bootstrap_permitted':False,
        'inference_scope':'Descriptive paired results: Xuancheng only one held-out day; Jinan/Hangzhou variants are not independent days.',
        'data_scope':'Public real-traffic-derived CityFlow scheduled boundary arrivals, aggregated by local geometric axis for a simplified single-junction simulation; not original single-junction measurements.',
    }
    path=output/'external_test_manifest.json'
    path.write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    verify_export(trace,manifest)
    manifest['verification']={'every_original_second_compared_to_raw_npz':True,
                              'all_counts_conserved':True,'all_case_lengths_and_appended_drains_checked':True}
    path.write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    return manifest


def verify_export(trace: Path,manifest: dict) -> None:
    details={c['id']:c for c in manifest['case_details']}
    original={}
    for source in manifest['sources']:
        path=Path(source['aggregate_npz'])
        if not path.exists():path=ROOT/'aggregates'/source['city']/(Path(source['source_file']).stem+'.npz')
        with np.load(path,allow_pickle=False) as archive:original[source['source_id']]=np.array(archive['arrivals'],copy=True)
    rows={k:0 for k in details};counts={k:[0,0] for k in details};last=FIRST_CASE
    for line in trace.read_text(encoding='utf-8').splitlines():
        case,ew,ns,priority,ped=map(int,line.split())
        if case not in details or case not in (last,last+1):raise AssertionError('Unexpected case sequence')
        if min(ew,ns)<0 or priority or ped:raise AssertionError('Unexpected arrival or new request')
        if rows[case]<ORIGINAL_SECONDS:
            detail=details[case];at=detail['original_start_second_inclusive']+rows[case]
            actual=original[detail['source_id']][at]
            if (ew,ns)!=(int(actual[0]),int(actual[1])):raise AssertionError('Original second changed in export')
        if rows[case]>=ORIGINAL_SECONDS and (ew or ns):raise AssertionError('Appended drain is not all zero')
        rows[case]+=1;counts[case][0]+=ew;counts[case][1]+=ns;last=case
    for case,detail in details.items():
        if rows[case]!=SIMULATION_SECONDS or counts[case]!=[detail['arrivals_ew'],detail['arrivals_ns']]:
            raise AssertionError('Case length/count mismatch')
    if sum(rows.values())!=manifest['rows']:raise AssertionError('Missing exported seconds')


def main() -> None:
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,default=ROOT/'aggregate_manifest.json')
    parser.add_argument('--output',type=Path,default=ROOT)
    args=parser.parse_args()
    manifest=build(args.manifest,args.output)
    print(json.dumps({k:manifest[k] for k in ('dataset_role','case_count','rows','original_rows','artificial_zero_rows','original_arrivals_ew','original_arrivals_ns','groups')},ensure_ascii=False,indent=2))


if __name__=='__main__':main()
