"""Real end-to-end RTL coverage; full statistical performance is kept separate."""
import argparse,concurrent.futures as cf,csv,json,subprocess
from pathlib import Path
ap=argparse.ArgumentParser();ap.add_argument('--build',default='D:/EDA-work/traffic_smart');ap.add_argument('--workers',type=int,default=8);a=ap.parse_args()
root=Path(a.build).resolve();cases={}
for line in (root/'ai/optimization_v3/data/rtl_coverage_traces.txt').read_text().splitlines():
    if line.strip():cases.setdefault(int(line.split()[0]),[]).append(line)
workers=min(a.workers,len(cases));shards=[[] for _ in range(workers)]
for i,k in enumerate(sorted(cases)):shards[i%workers].append(k)
def run(i):
    input_path=f'ai/optimization_v3/data/rtl_worker_{i}.txt'
    (root/input_path).write_text(''.join(s+'\n' for k in shards[i] for s in cases[k]))
    log=f'logs/ai_v3_rtl_worker_{i}.log';metrics=f'logs/ai_v3_rtl_worker_{i}_metrics.csv';trace=f'logs/ai_v3_rtl_worker_{i}_trace.csv'
    do=f'onerror {{quit -f -code 1}}; vsim -onfinish exit work.smart_ai_v3_comparison_tb +INPUT={input_path} +METRICS={metrics} +TRACE={trace}; run -all; quit -f -code 1'
    with (root/f'logs/ai_v3_rtl_worker_{i}_console.log').open('w') as out:
        p=subprocess.run(['D:/1Z_2026EDA/modelsim_ase/win32aloem/vsim.exe','-c','-wlf',f'waves/ai_v3_worker_{i}.wlf','-l',log,'-do',do],cwd=root,stdout=out,stderr=subprocess.STDOUT,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    if p.returncode or 'SMART_AI_V3_COMPARISON_PASS' not in (root/log).read_text(errors='replace'):raise RuntimeError(f'RTL coverage worker{i} failed; see{log}')
    print(f'V3_RTL_WORKER_PASS worker={i} cases={len(shards[i])} seconds={sum(len(cases[k]) for k in shards[i])}',flush=True)
    return {'worker':i,'cases':shards[i],'exit_code':p.returncode,'log':log,'metrics':metrics,'trace':trace}
with cf.ThreadPoolExecutor(max_workers=workers) as pool:results=list(pool.map(run,range(workers)))
def merge(key,path,order):
    rows=[];names=None
    for r in results:
        with (root/r[key]).open(newline='') as f:
            reader=csv.DictReader(f)
            if names is None:names=reader.fieldnames
            if names!=reader.fieldnames:raise ValueError('Worker schema mismatch')
            rows.extend(reader)
    rows.sort(key=lambda r:tuple(int(r[k]) for k in order))
    with (root/path).open('w',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=names);writer.writeheader();writer.writerows(rows)
    return rows
mr=merge('metrics','logs/ai_v3_rtl_metrics.csv',['scenario','side']);tr=merge('trace','logs/ai_v3_rtl_trace.csv',['scenario','second','side'])
seconds=sum(map(len,cases.values()));assert len(mr)==len(cases)*5 and len(tr)==seconds*5
assert {(int(r['scenario']),int(r['side'])) for r in mr}=={(k,s) for k in cases for s in range(5)}
line=f'SMART_AI_V3_COMPARISON_PASS coverage_scenarios={len(cases)} logical_seconds={seconds} workers={workers}'
with (root/'logs/smart_ai_v3_comparison_tb.log').open('w') as f:
    f.write('Actual RTL coverage, not the full statistical performance table.\n')
    for r in results:f.write((root/r['log']).read_text(errors='replace')+'\n')
    f.write(line+'\n')
(root/'logs/ai_v3_rtl_runs.json').write_text(json.dumps({'source':'actual ModelSim RTL','scope':'predeclared coverage prefixes; full heldout performance separately labelled event-equivalent reference','case_count':len(cases),'logical_seconds':seconds,'trace_rows':len(tr),'metrics_rows':len(mr),'workers':results,'passed':True},indent=2));print(line,flush=True)
