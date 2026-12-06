"""Choose deterministic RTL prefixes, independently of any case scores."""
import json
from pathlib import Path
ROOT=Path(__file__).resolve().parent
freeze=json.loads((ROOT/'FINAL_SELECTION.json').read_text());assert freeze['frozen_for_fresh_final']
syn=ROOT/'quarantine/fresh_synthetic_data';pub=ROOT/'quarantine/fresh_public_data'
sm=json.loads((syn/'fresh_final_manifest.json').read_text());pm=json.loads((pub/'fresh_public_manifest.json').read_text())
chosen=[]
for family in sm['main_families']:
    records=[d for d in sm['case_details'] if d['family']==family]
    for extended in (False,True):
        records2=[d for d in records if bool(d.get('parameter_extrapolation'))==extended]
        # steady_low has one parameter interval: use first and ninth replica.
        d=(records[8] if family=='steady_low' and extended else records2[0])
        chosen.append(int(d['id']))
chosen += [int(d['id']) for d in sm['case_details'] if d['stress']]
for date in ['2023-04-05','2023-04-06']:
    for start in (0,43200):chosen.append(next(int(d['id']) for d in pm['case_details'] if d['source_date']==date and d['original_start_second_inclusive']==start))
assert len(chosen)==len(set(chosen))==19
lines={case:[] for case in chosen}
for source in [syn/'fresh_final_traces.txt',pub/'fresh_public_traces.txt']:
    with source.open() as f:
        for line in f:
            case=int(line.split()[0])
            if case in lines and len(lines[case])<400:lines[case].append(line)
assert all(len(v)==400 for v in lines.values())
out=ROOT/'data';out.mkdir(exist_ok=True)
(out/'rtl_coverage_traces.txt').write_text(''.join(line for case in chosen for line in lines[case]))
(out/'rtl_coverage_manifest.json').write_text(json.dumps({'role':'actual_RTL_coverage_not_full_performance',
 'rule':'First standard/extended replica per synthetic family (steady first/ninth), all3 stress; each new public day fixed00:00 and12:00 blocks; first400s',
 'case_ids':chosen,'case_count':19,'seconds_per_case':400,'logical_seconds_per_arm':7600,
 'case_scores_used_for_selection':False,'fixed_after_reference_run_started':True,
 'performance_scope':'Full195 fresh cases retained separately; never use this subset as the statistical headline'},indent=2)+'\n')
print('V4_FIXED_RTL_COVERAGE',chosen)
