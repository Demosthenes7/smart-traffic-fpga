"""Download author traffic sources with URL/size provenance, without digests."""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import argparse
import datetime
import json
import time
import urllib.request

ROOT=Path(__file__).resolve().parent
LARGE_RAW=Path('D:/EDA-work/traffic_public_data')
CLIENT_DATE='2026-12-06'
FIGSHARE='https://api.figshare.com/v2/articles/29925824'
PLAN={
    'date_fixed_before_model_evaluation':CLIENT_DATE,
    'Xuancheng':{'2023-04-01':'train','2023-04-02':'train','2023-04-03':'validation','2023-04-04':'temporal_holdout'},
    'Jinan':'external_city_holdout','Hangzhou':'external_city_holdout',
    'split_rule':'Entire calendar date/network/entrance stays in a single role. No random split of overlapping windows.',
    'scores_used_for_date_selection':False,
}


def request(url):
    headers={'User-Agent':'EDA-public-traffic-data-research/1.0'}
    if 'figshare.com' in url:headers['Referer']='https://figshare.com/'
    return urllib.request.Request(url,headers=headers)


def download(item):
    path=Path(item['local_path']);path.parent.mkdir(parents=True,exist_ok=True)
    if path.exists() and path.stat().st_size==item['expected_bytes']:
        return {**item,'downloaded_bytes':path.stat().st_size,'retrieved_date':CLIENT_DATE,'status':'existing_complete_size'}
    for attempt in range(3):
        try:
            retrieval_url=item['url']
            if retrieval_url.startswith('https://ndownloader.figshare.com/files/'):
                retrieval_url=retrieval_url.replace('https://ndownloader.figshare.com/','https://figshare.com/ndownloader/')+'?download=1'
            with urllib.request.urlopen(request(retrieval_url),timeout=120) as response,path.open('wb') as stream:
                size=0
                while block:=response.read(1024*1024):stream.write(block);size+=len(block)
                headers={'last_modified':response.headers.get('Last-Modified'),'content_type':response.headers.get('Content-Type')}
            if size!=item['expected_bytes']:
                raise ValueError(f"Length mismatch {path.name}: {size} vs {item['expected_bytes']}")
            print(f"DOWNLOADED {item['city']} {path.name} {size} bytes",flush=True)
            return {**item,'retrieval_url':retrieval_url,'downloaded_bytes':size,'retrieved_date':CLIENT_DATE,'status':'downloaded',**headers}
        except Exception as exc:
            if attempt==2:raise
            time.sleep(1+attempt)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--large-raw-root',type=Path,default=LARGE_RAW)
    parser.add_argument('--workers',type=int,default=2)
    parser.add_argument('--small-only',action='store_true')
    args=parser.parse_args()
    ROOT.mkdir(parents=True,exist_ok=True)
    (ROOT/'split_plan.json').write_text(json.dumps(PLAN,indent=2)+'\n',encoding='utf-8')
    items=[]
    listing=[]
    for city,network in [('Jinan','3_4'),('Hangzhou','4_4')]:
        url=f'https://api.github.com/repos/wingsweihua/colight/contents/data/{city}/{network}?ref=master'
        with urllib.request.urlopen(request(url),timeout=30) as response:files=json.load(response)
        for entry in files:
            if entry['type']=='file' and entry['name'].endswith('.json'):
                record={'city':city,'network':network,'name':entry['name'],'url':entry['download_url'],
                        'expected_bytes':entry['size'],'kind':'roadnet' if entry['name'].startswith('roadnet') else 'flow',
                        'repository':'https://github.com/wingsweihua/colight',
                        'local_path':str(ROOT/'raw'/city/network/entry['name']),
                        'license':'Data-specific license not identified; author repository root has no LICENSE/COPYING file in observed listing.',
                        'role':PLAN[city],'calendar_date':'not provided by the benchmark filename; variants are not asserted independent days'}
                items.append(record);listing.append({k:record[k] for k in ['city','network','name','url','expected_bytes']})
    with urllib.request.urlopen(request(FIGSHARE),timeout=30) as response:figshare=json.load(response)
    selected_names={'roadnet_xuancheng250319.json'}|{f"data_{day.replace('-','_')}_type_filtered.json" for day in PLAN['Xuancheng']}
    figshare_sanitized={k:figshare.get(k) for k in ['id','title','doi','url_public_html','version','published_date','modified_date','license']}
    figshare_sanitized['files']=[{k:f.get(k) for k in ['id','name','size','download_url']} for f in figshare['files'] if f['name'] in selected_names]
    (ROOT/'figshare_metadata.json').write_text(json.dumps(figshare_sanitized,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    if not args.small_only:
        for file in figshare['files']:
            if file['name'] not in selected_names:continue
            date=next((d for d in PLAN['Xuancheng'] if d.replace('-','_') in file['name']),None)
            items.append({'city':'Xuancheng','network':'xuancheng250319','name':file['name'],'url':file['download_url'],
                          'expected_bytes':file['size'],'kind':'roadnet' if file['name'].startswith('roadnet') else 'flow',
                          'repository':figshare['url_public_html'],'local_path':str(args.large_raw_root/'Xuancheng'/file['name']),
                          'license':figshare.get('license'),'role':'network_metadata' if date is None else PLAN['Xuancheng'][date],
                          'calendar_date':date,'dataset_doi':figshare.get('doi')})
    items.sort(key=lambda item:(item['city']=='Xuancheng',item['kind']!='roadnet',item['name']))
    manifest={'retrieved_date':CLIENT_DATE,'description':'Author-published CityFlow simulation demand derived from traffic benchmarks, not a raw second-by-second detector measurement claim',
              'upstream_sources':{'CoLight':'https://github.com/wingsweihua/colight/tree/master/data',
                                  'Xuancheng_paper':'https://doi.org/10.1038/s41597-026-06892-2','Xuancheng_record':FIGSHARE},
              'large_raw_root':str(args.large_raw_root),'split_plan':PLAN,'files':[],'status':'downloading',
              'units':{'flow_start_end_interval':'seconds','demand_count':'scheduled vehicle generation events per one-second bin','not_speed':'vehicle maxSpeed is metadata in m/s, never substituted for vehicle counts'}}
    path=ROOT/'source_manifest.json'
    path.write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        for result in pool.map(download,items):
            manifest['files'].append(result)
            path.write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    manifest['status']='complete'
    manifest['total_downloaded_bytes']=sum(item['downloaded_bytes'] for item in manifest['files'])
    path.write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps({'status':'complete','files':len(manifest['files']),'bytes':manifest['total_downloaded_bytes']}),flush=True)


if __name__=='__main__':main()
