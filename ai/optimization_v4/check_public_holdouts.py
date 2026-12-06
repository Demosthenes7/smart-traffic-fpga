"""Check/download unseen public dates as unopened local quarantine only.

Only the Figshare article metadata JSON is parsed. Arrival JSON file contents
are streamed to quarantine and never parsed, aggregated, trained or evaluated.
"""
from __future__ import annotations
import argparse,json,time,urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT=Path(__file__).resolve().parent
API='https://api.figshare.com/v2/articles/29925824'
DATES=('2023-04-05','2023-04-06')


def request(url):
    return urllib.request.Request(url,headers={'User-Agent':'EDA-V4-unopened-holdout-quarantine/1.0','Referer':'https://figshare.com/'})


def fetch_raw(record):
    path=ROOT/'quarantine/raw'/record['name'];path.parent.mkdir(parents=True,exist_ok=True)
    if path.exists() and path.stat().st_size==record['size']:
        return {**record,'local_path':str(path),'status':'existing_quarantined_size_matches','contents_parsed':False}
    retrieval=f"https://figshare.com/ndownloader/files/{record['id']}?download=1"
    error=None
    for attempt in range(3):
        try:
            temporary=path.with_suffix(path.suffix+'.part')
            with urllib.request.urlopen(request(retrieval),timeout=45) as response,temporary.open('wb') as output:
                count=0
                while block:=response.read(1024*1024):output.write(block);count+=len(block)
                headers={k:response.headers.get(k) for k in ('Content-Type','Last-Modified')}
            if count!=record['size']:raise ValueError(f'Byte length differs:{count} vs{record["size"]}')
            temporary.replace(path)
            print('UNOPENED_QUARANTINE_DOWNLOADED',record['calendar_date'],count,flush=True)
            return {**record,'retrieval_url':retrieval,'downloaded_bytes':count,'local_path':str(path),
                    'status':'downloaded_unopened_quarantine','contents_parsed':False,'response_headers':headers}
        except Exception as exc:
            error={'type':type(exc).__name__,'message':str(exc)}
            if attempt<2:time.sleep(attempt+1)
    return {**record,'status':'download_failed','contents_parsed':False,'error':error}


def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--download',action='store_true');args=parser.parse_args()
    ROOT.mkdir(parents=True,exist_ok=True)
    with urllib.request.urlopen(request(API),timeout=30) as response:article=json.load(response)
    expected={f"data_{date.replace('-','_')}_type_filtered.json":date for date in DATES}
    records=[]
    for entry in article.get('files',[]):
        if entry.get('name') in expected:
            record={k:entry.get(k) for k in ('id','name','size','download_url')}
            record.update(calendar_date=expected[entry['name']],role='fresh_public_holdout_quarantine',
                          content_access_before_v4_freeze='forbidden; metadata and raw-byte download only',
                          contents_parsed=False,status='metadata_available_not_downloaded')
            records.append(record)
    records.sort(key=lambda r:r['calendar_date'])
    report={'checked_client_date':'2026-12-06','source_api':API,'article_id':article.get('id'),'version':article.get('version'),
            'doi':article.get('doi'),'article_title':article.get('title'),'license':article.get('license'),
            'metadata_file_count':len(article.get('files',[])),'requested_dates':list(DATES),
            'all_requested_dates_available':len(records)==len(DATES),'records':records,
            'arrival_contents_parsed':False,'model_scores_read':False,'uploaded_to_server':False,
            'access_rule':'No parser, feature/normalization calibration, training, selection or queue evaluation before V4 model-policy freeze.'}
    path=ROOT/'PUBLIC_HOLDOUT_AVAILABILITY.json'
    path.write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    if args.download:
        with ThreadPoolExecutor(max_workers=2) as pool:report['records']=list(pool.map(fetch_raw,records))
        path.write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps({'available':report['all_requested_dates_available'],'records':report['records'],
                      'arrival_contents_parsed':False,'uploaded_to_server':False},ensure_ascii=False,indent=2))


if __name__=='__main__':main()
