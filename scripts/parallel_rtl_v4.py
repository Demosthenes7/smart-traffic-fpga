"""Actual eight-arm ModelSim integration, with a private read-only worker library."""
import argparse,concurrent.futures as cf,csv,json,re,subprocess
from pathlib import Path
ap=argparse.ArgumentParser();ap.add_argument('--build',default='D:/EDA-work/traffic_smart');ap.add_argument('--input',required=True)
ap.add_argument('--tag',default='precheck');ap.add_argument('--workers',type=int,default=8);a=ap.parse_args()
assert re.fullmatch(r'[A-Za-z0-9_-]+',a.tag)
root=Path(a.build).resolve();cases={}
for line in Path(a.input).read_text().splitlines():
    if line.strip():cases.setdefault(int(line.split()[0]),[]).append(line)
tool=Path('D:/1Z_2026EDA/modelsim_ase/win32aloem/vsim.exe')
private='v4_cmp_modelsim.ini';lib='work_v4_cmp'
compile_do=f'''onerror {{quit -f -code 1}}
if {{![file exists {private}]}} {{file copy D:/1Z_2026EDA/modelsim_ase/modelsim.ini {private}}}
file attributes {private} -readonly 0
if {{![file isdirectory {lib}]}} {{vlib {lib}}}
vmap -modelsimini {private} {lib} {lib}
vlog -modelsimini {private} -work {lib} rtl/smart_support.v rtl/smart_flow_predictor_v3.v rtl/smart_forecast_bootstrap_v4.v rtl/smart_green_mpc.v rtl/smart_traffic_core.v
vlog -modelsimini {private} -work {lib} -sv tb/smart_ai_v4_comparison_tb.sv
quit -f -code 0
'''
(root/'scripts/compile_v4_cmp.do').write_text(compile_do)
flags=getattr(subprocess,'CREATE_NO_WINDOW',0)
with (root/'logs/ai_v4_comparison_compile_console.log').open('w') as f:
    result=subprocess.run([str(tool),'-c','-l','logs/ai_v4_comparison_compile.log','-do','do scripts/compile_v4_cmp.do'],cwd=root,stdout=f,stderr=subprocess.STDOUT,creationflags=flags)
if result.returncode:raise RuntimeError('V4 comparison compilation failed; inspect compile log')
workers=min(a.workers,len(cases));shards=[[] for _ in range(workers)]
for i,case in enumerate(sorted(cases)):shards[i%workers].append(case)
data=root/'ai/optimization_v4/data';data.mkdir(parents=True,exist_ok=True)
def run(i):
    inp=f'ai/optimization_v4/data/{a.tag}_worker_{i}.txt'
    (root/inp).write_text(''.join(line+'\n' for case in shards[i] for line in cases[case]))
    prefix=f'logs/ai_v4_{a.tag}_worker_{i}';log=prefix+'.log';metric=prefix+'_metrics.csv';trace=prefix+'_trace.csv'
    do=f'onerror {{quit -f -code 1}}; vsim -modelsimini {private} -onfinish exit {lib}.smart_ai_v4_comparison_tb +INPUT={inp} +METRICS={metric} +TRACE={trace}; run -all; quit -f -code 1'
    with (root/(prefix+'_console.log')).open('w') as out:
        p=subprocess.run([str(tool),'-c','-wlf',f'waves/ai_v4_{a.tag}_{i}.wlf','-l',log,'-do',do],cwd=root,stdout=out,stderr=subprocess.STDOUT,creationflags=flags)
    if p.returncode or 'SMART_AI_V4_COMPARISON_PASS' not in (root/log).read_text(errors='replace'):raise RuntimeError(f'V4 worker{i} failed: {log}')
    print(f'V4_RTL_WORKER_PASS tag={a.tag} worker={i} cases={len(shards[i])}',flush=True)
    return {'worker':i,'cases':shards[i],'exit_code':p.returncode,'log':log,'metrics':metric,'trace':trace}
with cf.ThreadPoolExecutor(max_workers=workers) as pool:results=list(pool.map(run,range(workers)))
def merge(kind,order):
    rows=[];names=None
    for r in results:
        with (root/r[kind]).open(newline='') as f:
            reader=csv.DictReader(f)
            if names is None:names=reader.fieldnames
            assert reader.fieldnames==names;rows.extend(reader)
    rows.sort(key=lambda r:tuple(int(r[k]) for k in order))
    target=f'logs/ai_v4_{a.tag}_{kind}.csv'
    with (root/target).open('w',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=names);writer.writeheader();writer.writerows(rows)
    return len(rows),target
mr,mp=merge('metrics',['scenario','side']);tr,tp=merge('trace',['scenario','second','side'])
seconds=sum(map(len,cases.values()));assert mr==len(cases)*8 and tr==seconds*8
report={'source':'actual ModelSim eight-arm RTL','tag':a.tag,'cases':list(sorted(cases)),'case_count':len(cases),
  'logical_seconds_per_arm':seconds,'trace_rows':tr,'metrics_rows':mr,'trace':tp,'metrics':mp,'workers':results,'passed':True}
(root/f'logs/ai_v4_{a.tag}_runs.json').write_text(json.dumps(report,indent=2)+'\n')
print('SMART_AI_V4_COMPARISON_PASS '+json.dumps({k:report[k] for k in ['tag','case_count','trace_rows','metrics_rows']}),flush=True)
