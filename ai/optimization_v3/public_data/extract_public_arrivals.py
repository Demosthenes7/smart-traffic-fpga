"""Extract verified upstream boundary demand from author CityFlow JSON files.

Counts refer to SCHEDULED generation at a virtual network entry. They are not
realized insertion, stop-line counts, speed measurements, or downstream arrivals.
Only route[0] is mapped; it must start virtual and end at a controlled junction.
An additional constant-speed first-road projection is explicitly a derived model.
Large daily JSON lists are decoded incrementally rather than loaded into memory.
"""
from __future__ import annotations

import argparse
import collections
import json
import math
from pathlib import Path

import numpy as np

ROOT=Path(__file__).resolve().parent


def iter_json_array(path: Path, chunk_size: int=1024*1024):
    decoder=json.JSONDecoder()
    with path.open(encoding='utf-8-sig') as stream:
        buffer='';position=0;started=False;eof=False
        while True:
            if position>chunk_size:
                buffer=buffer[position:];position=0
            while position<len(buffer) and buffer[position].isspace():position+=1
            if not started:
                if position>=len(buffer) and not eof:
                    block=stream.read(chunk_size);buffer+=block;eof=not block;continue
                if position>=len(buffer) or buffer[position]!='[':raise ValueError(f'{path.name}: expected JSON array')
                position+=1;started=True;continue
            while position<len(buffer) and (buffer[position].isspace() or buffer[position]==','):position+=1
            if position<len(buffer) and buffer[position]==']':return
            if position>=len(buffer):
                if eof:raise ValueError(f'{path.name}: incomplete JSON list')
                block=stream.read(chunk_size);buffer+=block;eof=not block;continue
            try:
                value,end=decoder.raw_decode(buffer,position)
            except json.JSONDecodeError:
                if eof:raise
                buffer=buffer[position:];position=0
                block=stream.read(chunk_size);buffer+=block;eof=not block;continue
            position=end
            yield value


def controlled(intersection: dict) -> bool:
    return (not intersection.get('virtual',False) and bool(intersection.get('roadLinks')) and
            any(phase.get('availableRoadLinks') for phase in intersection.get('trafficLight',{}).get('lightphases',[])))


def entrance_map(roadnet: dict, axis_ratio: float) -> tuple[dict,dict]:
    intersections={node['id']:node for node in roadnet['intersections']}
    selected={};excluded=collections.Counter()
    for road in roadnet['roads']:
        origin=intersections.get(road['startIntersection'],{})
        target=intersections.get(road['endIntersection'],{})
        if not origin.get('virtual',False):excluded['not_boundary_origin']+=1;continue
        if not controlled(target):excluded['first_endpoint_not_controlled']+=1;continue
        points=road.get('points',[])
        segments=[(b['x']-a['x'],b['y']-a['y']) for a,b in zip(points,points[1:])]
        nonzero=[(dx,dy) for dx,dy in segments if math.hypot(dx,dy)>1e-9]
        if not nonzero:excluded['missing_road_geometry']+=1;continue
        dx,dy=nonzero[-1]
        if abs(dx)>=axis_ratio*abs(dy):axis=0
        elif abs(dy)>=axis_ratio*abs(dx):axis=1
        else:excluded['oblique_ambiguous_board_axis']+=1;continue
        speeds=[float(lane['maxSpeed']) for lane in road.get('lanes',[]) if float(lane.get('maxSpeed',0))>0]
        selected[road['id']]={'road_id':road['id'],'start_intersection':road['startIntersection'],
            'first_controlled_intersection':road['endIntersection'],'axis':'EW' if axis==0 else 'NS','axis_index':axis,
            'board_axis_basis':'final nonzero road-point segment, local geometric x/y; no geographic CRS asserted',
            'heading_dx':dx,'heading_dy':dy,'approach_start_point':points[0],'approach_end_point':points[-1],
            'polyline_length_m':sum(math.hypot(x,y) for x,y in segments),
            'min_lane_speed_mps':min(speeds) if speeds else None,
            'source_is_virtual_boundary':True,'endpoint_is_controlled':True}
    return selected,dict(excluded)


def events(record: dict, horizon: int):
    start=float(record['startTime']);end=float(record['endTime']);interval=float(record.get('interval',1))
    if not all(math.isfinite(v) for v in (start,end,interval)) or interval<=0:raise ValueError('nonfinite time or nonpositive interval')
    if end<0:end=horizon-1
    if end<start:return
    number=int(math.floor((end-start)/interval+1e-9))+1
    for offset in range(number):
        value=start+offset*interval
        if value>=0:yield value


def stats(array: np.ndarray) -> dict:
    flat=array.reshape(-1)
    total=int(flat.sum(dtype=np.uint64))
    return {'shape':list(array.shape),'vehicles':total,'mean_vehicles_per_second_per_entrance':float(flat.mean()),
            'max_count_per_second':int(flat.max(initial=0)),
            'fraction_bins_zero':float(np.mean(flat==0)),
            'fraction_bins_0_to_3':float(np.mean(flat<=3)),
            'fraction_bins_above_3':float(np.mean(flat>3)),
            'fraction_bins_above_15':float(np.mean(flat>15)),
            'vehicles_in_bins_above_3':int(flat[flat>3].sum(dtype=np.uint64)),
            'count_histogram':{str(int(v)):int(c) for v,c in zip(*np.unique(flat,return_counts=True))}}


def extract_file(item: dict, roadnet: dict, axis_ratio: float, out: Path) -> dict:
    entrances,excluded_roads=entrance_map(roadnet,axis_ratio)
    roads={road['id']:road for road in roadnet['roads']}
    intersections={node['id']:node for node in roadnet['intersections']}
    ids=sorted(entrances);column={road:index for index,road in enumerate(ids)}
    if not ids:raise ValueError(f"No defensible boundary entrances in {item['city']}")
    base_horizon=86400 if item['city']=='Xuancheng' else 3600
    scheduled={road:collections.Counter() for road in ids}
    projected={road:collections.Counter() for road in ids}
    records=selected_records=generated=selected_generated=0
    ignored=collections.Counter();span_hist=collections.Counter();interval_hist=collections.Counter()
    first_start=math.inf;last_start=-math.inf;fractional_start_records=0;bad_times=0
    target_count=collections.Counter();projected_missing_speed=0
    for record in iter_json_array(Path(item['local_path'])):
        records+=1
        route=record.get('route',[])
        if not route:ignored['empty_route']+=1;continue
        first=route[0]
        try:
            start=float(record['startTime']);end=float(record['endTime']);interval=float(record.get('interval',1))
            if not all(math.isfinite(v) for v in (start,end,interval)) or interval<=0:raise ValueError('invalid time values')
            first_start=min(first_start,start);last_start=max(last_start,start)
            fractional_start_records+=int(abs(start-round(start))>1e-8)
            span_hist[str(end-start)]+=1;interval_hist[str(interval)]+=1
            event_count=max(0,int(math.floor(((base_horizon-1 if end<0 else end)-start)/interval+1e-9))+1)
            generated+=event_count
        except (ValueError,TypeError,KeyError,ZeroDivisionError,OverflowError):
            bad_times+=1;ignored['invalid_time_fields']+=1;continue
        if first not in entrances:
            if first not in roads:reason='unknown_first_road'
            elif not intersections.get(roads[first]['startIntersection'],{}).get('virtual',False):reason='first_road_not_boundary'
            elif not controlled(intersections.get(roads[first]['endIntersection'],{})):reason='first_endpoint_not_controlled'
            else:reason='ambiguous_or_missing_first_road_geometry'
            ignored[reason]+=1;continue
        info=entrances[first]
        speed=info['min_lane_speed_mps'];vehicle_speed=float(record.get('vehicle',{}).get('maxSpeed',0))
        if speed and vehicle_speed>0:speed=min(speed,vehicle_speed)
        else:speed=None
        delay=info['polyline_length_m']/speed if speed else None
        selected_records+=1
        for timestamp in events(record,base_horizon):
            scheduled[first][int(math.floor(timestamp+1e-9))]+=1
            selected_generated+=1;target_count[info['first_controlled_intersection']]+=1
            if delay is None:projected_missing_speed+=1
            else:projected[first][int(math.floor(timestamp+delay+1e-9))]+=1
    horizon=max(base_horizon,1+max((max(counts,default=-1) for counts in scheduled.values()),default=-1))
    projected_horizon=max(horizon,1+max((max(counts,default=-1) for counts in projected.values()),default=-1))
    raw=np.zeros((horizon,len(ids)),dtype=np.uint32)
    shifted=np.zeros((projected_horizon,len(ids)),dtype=np.uint32)
    for rid in ids:
        for second,count in scheduled[rid].items():raw[second,column[rid]]=count
        for second,count in projected[rid].items():shifted[second,column[rid]]=count
    assert int(raw.sum(dtype=np.uint64))==selected_generated
    intersection_ids=sorted({entrances[rid]['first_controlled_intersection'] for rid in ids})
    target_column={target:index for index,target in enumerate(intersection_ids)}
    pairs=np.zeros((horizon,len(intersection_ids),2),dtype=np.uint32)
    coverage=np.zeros((len(intersection_ids),2),dtype=np.uint8)
    for rid in ids:
        index=target_column[entrances[rid]['first_controlled_intersection']];axis=entrances[rid]['axis_index']
        pairs[:,index,axis]+=raw[:,column[rid]];coverage[index,axis]=1
    filename=Path(item['name']).stem
    destination=out/'traces'/item['city']/filename
    destination.parent.mkdir(parents=True,exist_ok=True)
    np.savez_compressed(destination.with_suffix('.npz'),entry_counts=raw,projected_counts=shifted,
                        intersection_entry_counts=pairs,intersection_axis_coverage=coverage)
    role=item['role'];period=item.get('calendar_date') or 'benchmark_period_not_calendar_labeled'
    metadata={'city':item['city'],'network':item['network'],'source_file':item['name'],'source_url':item['url'],
              'source_calendar_date':item.get('calendar_date'),'role':role,'raw_source_location':item['local_path'],
              'observation_seconds':horizon,'projected_observation_seconds':projected_horizon,'bin_seconds':1,
              'timestamp_reference':'upstream virtual-boundary scheduled generation; not realized insertion or stop-line passage',
              'projected_timestamp_reference':'DERIVED constant-speed first-road projection: floor(generation_time+polyline_length/min(lane_speed,vehicle_speed)); no acceleration/queue/insertion delay modeled',
              'mapping':'Only route[0], virtual origin -> immediately controlled end; no downstream route roads counted at origin time',
              'axis_dominance_ratio':axis_ratio,'unobserved_axes':'zeros mean no selected boundary entrance, not proof of zero total traffic',
              'npz_array_layout':{'entry_counts':'[second, entrance_column] uint32, raw counts never clipped',
                                  'projected_counts':'[derived_second, entrance_column] uint32, preserves generation total if speed exists',
                                  'intersection_entry_counts':'[second, target_column, board_axis(EW0 NS1)] boundary external demand only',
                                  'intersection_axis_coverage':'[target_column,axis] observed boundary entrance present'},
              'entrances':[{'column':column[rid],**entrances[rid],
                            'group_id':f"{item['city']}/{item['network']}/{period}/{item['name']}/{rid}",
                            'leakage_family':f"{item['city']}/{item['network']}" if item['city']!='Xuancheng' else f"Xuancheng/{period}",
                            'vehicles':int(raw[:,column[rid]].sum()),'max_count_per_second':int(raw[:,column[rid]].max(initial=0))} for rid in ids],
              'target_intersections':[{'column':target_column[target],'id':target,'axis_coverage':coverage[target_column[target]].tolist(),
                                       'selected_generation_events':target_count[target]} for target in intersection_ids],
              'source_records':records,'selected_source_records':selected_records,'generated_events':generated,
              'selected_generated_events':selected_generated,'excluded_records':dict(ignored),'excluded_roads':excluded_roads,
              'time_quality':{'min_start_time':first_start,'max_start_time':last_start,'fractional_start_records':fractional_start_records,
                              'invalid_time_records':bad_times,'end_minus_start_histogram':dict(span_hist),'interval_histogram':dict(interval_hist)},
              'raw_statistics':stats(raw),'projected_statistics':stats(shifted),
              'projected_missing_speed_events':projected_missing_speed,
              'scaling':'none; counts above3 and15 retained; no clipping, resampling to fake seconds, or speed-to-flow conversion',
              'grouping':'Whole city/network/date/entrance retained; windows must be constructed inside one group and one role'}
    destination.with_suffix('.json').write_text(json.dumps(metadata,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    summary={key:metadata[key] for key in ['city','network','source_file','source_calendar_date','role','source_records','selected_source_records','selected_generated_events','observation_seconds','raw_statistics','time_quality']}
    summary['npz']=str(destination.with_suffix('.npz'));summary['metadata']=str(destination.with_suffix('.json'))
    summary['entrances']=len(ids);summary['target_intersections']=len(intersection_ids)
    summary['complete_boundary_axis_pairs']=int(np.all(coverage,axis=1).sum())
    print(json.dumps({k:summary[k] for k in ['city','source_file','source_records','selected_source_records','entrances','observation_seconds']}),flush=True)
    return summary,metadata


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,default=ROOT/'source_manifest.json')
    parser.add_argument('--output',type=Path,default=ROOT)
    parser.add_argument('--cities',nargs='*',default=['Jinan','Hangzhou','Xuancheng'])
    parser.add_argument('--axis-ratio',type=float,default=2.0)
    args=parser.parse_args()
    manifest=json.loads(args.manifest.read_text(encoding='utf-8'))
    networks={}
    for item in manifest['files']:
        if item['kind']=='roadnet' and item['city'] in args.cities:
            path=Path(item['local_path'])
            if path.stat().st_size!=item['expected_bytes']:raise ValueError(f'Incomplete roadnet: {path}')
            networks[item['city'],item['network']]=json.loads(path.read_text(encoding='utf-8-sig'))
    summaries=[];groups=[]
    for item in manifest['files']:
        if item['kind']!='flow' or item['city'] not in args.cities:continue
        path=Path(item['local_path'])
        if path.stat().st_size!=item['expected_bytes']:raise ValueError(f'Incomplete flow: {path}')
        summary,metadata=extract_file(item,networks[item['city'],item['network']],args.axis_ratio,args.output)
        summaries.append(summary)
        groups.extend({'group_id':e['group_id'],'role':metadata['role'],'city':metadata['city'],'date':metadata['source_calendar_date'],
                       'entrance_column':e['column'],'axis':e['axis'],'vehicles':e['vehicles'],'npz':summary['npz'],
                       'metadata':summary['metadata'],'leakage_family':e['leakage_family']} for e in metadata['entrances'])
    args.output.mkdir(parents=True,exist_ok=True)
    result={'source_manifest':str(args.manifest),'split_plan':manifest['split_plan'],'files':summaries,
            'meaning':'Scheduled boundary demand from public real-traffic-derived simulation benchmarks',
            'no_model_training_or_score_based_selection':True,'counts_preserved_without_clipping':True}
    (args.output/'extraction_manifest.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    (args.output/'group_splits.json').write_text(json.dumps({'groups':groups,'role_counts':dict(collections.Counter(g['role'] for g in groups)),
        'window_policy':'Do not split overlapping windows randomly. All window context and future labels must remain within one complete group/role.',
        'benchmark_variants':'Jinan and Hangzhou variants are not independent days and all remain external_city_holdout.'},ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps({'status':'complete','files':len(summaries),'groups':len(groups)}),flush=True)


if __name__=='__main__':main()
