"""Independent-case ModelSim sharding; actual RTL and complete input preserved."""
import argparse,concurrent.futures as cf,csv,json,os,re,subprocess
from pathlib import Path
ap=argparse.ArgumentParser();ap.add_argument('--workers',type=int,default=6);ap.add_argument('--build',default='D:/EDA-work/traffic_smart');args=ap.parse_args()
root=Path(args.build).resolve();vsim='D:/1Z_2026EDA/modelsim_ase/win32aloem/vsim.exe'
cases={}
for line in (root/'ai/optimization_v2/data/final_holdout_traces.txt').read_text().splitlines():
    if line.strip():cases.setdefault(int(line.split()[0]),[]).append(line)
workers=min(args.workers,len(cases));shards=[[] for _ in range(workers)]
for i,case in enumerate(sorted(cases)):shards[i%workers].append(case)
def run(i):
    input_name=f'ai/optimization_v2/data/parallel_input_{i}.txt'
    (root/input_name).write_text(''.join(line+'\n' for case in shards[i] for line in cases[case]))
    log=f'logs/ai_v2_worker_{i}.log';metrics=f'logs/ai_v2_worker_{i}_metrics.csv';trace=f'logs/ai_v2_worker_{i}_trace.csv'
    do=f'onerror {{quit -f -code 1}}; vsim -onfinish exit work.smart_ai_optimization_tb +INPUT={input_name} +METRICS={metrics} +TRACE={trace}; run -all; quit -f -code 1'
    with (root/f'logs/ai_v2_worker_{i}_console.log').open('w') as stream:
        p=subprocess.run([vsim,'-c','-wlf',f'waves/ai_v2_worker_{i}.wlf','-l',log,'-do',do],cwd=root,stdout=stream,stderr=subprocess.STDOUT,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    text=(root/log).read_text(errors='replace')
    if p.returncode or 'SMART_AI_OPTIMIZATION_PASS' not in text:raise RuntimeError(f'worker{i} failed exit={p.returncode}; {log}')
    print(f'RTL_WORKER_PASS worker={i} cases={len(shards[i])} seconds={sum(len(cases[c]) for c in shards[i])}',flush=True)
    return {'worker':i,'cases':shards[i],'exit_code':p.returncode,'log':log,'metrics':metrics,'trace':trace}
with cf.ThreadPoolExecutor(max_workers=workers) as pool:results=list(pool.map(run,range(workers)))
def merge(key,name,sort_fields):
    rows=[];fieldnames=None
    for r in results:
        with (root/r[key]).open(newline='') as f:
            reader=csv.DictReader(f)
            if fieldnames is None:fieldnames=reader.fieldnames
            if fieldnames!=reader.fieldnames:raise ValueError('CSV schema mismatch')
            rows.extend(reader)
    rows.sort(key=lambda r:tuple(int(r[k]) for k in sort_fields))
    with (root/name).open('w',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=fieldnames);writer.writeheader();writer.writerows(rows)
    return rows
metrics=merge('metrics','logs/ai_v2_metrics.csv',['scenario','side'])
trace=merge('trace','logs/ai_v2_trace.csv',['scenario','second','side'])
seconds=sum(map(len,cases.values()));expected={(c,s) for c in cases for s in range(4)}
assert {(int(r['scenario']),int(r['side'])) for r in metrics}==expected and len(metrics)==len(expected)
assert len(trace)==seconds*4
line=f'SMART_AI_OPTIMIZATION_PASS scenarios={len(cases)} logical_seconds={seconds} workers={workers}'
with (root/'logs/smart_ai_optimization_tb.log').open('w') as f:
    f.write('Independent-case parallel RTL runs; all scenarios reset independently.\n')
    for r in results:f.write((root/r['log']).read_text(errors='replace')+'\n')
    f.write(line+'\n')
(root/'logs/ai_v2_parallel_runs.json').write_text(json.dumps({'workers':results,'case_count':len(cases),'logical_seconds':seconds,'metrics_rows':len(metrics),'trace_rows':len(trace),'pass':True},indent=2))
print(line,flush=True)
