"""Predetermined end-to-end RTL coverage, separate from full performance sets."""
import json
from pathlib import Path
ROOT=Path(__file__).resolve().parent
assert json.loads((ROOT/'FINAL_SELECTION.json').read_text())['frozen_before_final_holdout']
syn=json.loads((ROOT/'data/final_holdout_manifest.json').read_text());pub=json.loads((ROOT/'public_data/external_test_manifest.json').read_text())
selected={}
for family in syn['main_families']:
    candidates=[d for d in syn['case_details'] if d['family']==family and not d.get('stress',False)]
    d=min(candidates,key=lambda d:int(d['id']));selected[int(d['id'])]=d
for d in syn['case_details']:
    if d.get('stress',False):selected[int(d['id'])]=d
for d in pub['case_details']:
    start=d['original_start_second_inclusive']
    if (d['city']=='Xuancheng' and start in [0,28800,43200,64800]) or (d['city']!='Xuancheng' and start==0):selected[int(d['id'])]=d
assert len(selected)==19
rows={k:[] for k in selected}
for file in [ROOT/'data/final_holdout_traces.txt',ROOT/'public_data/external_test_traces.txt']:
    for line in file.read_text().splitlines():
        k=int(line.split()[0])
        if k in rows and len(rows[k])<400:rows[k].append(line)
assert all(len(v)==400 for v in rows.values())
out=ROOT/'data/rtl_coverage_traces.txt';out.write_text(''.join(line+'\n' for k in sorted(rows) for line in rows[k]),encoding='ascii')
meta={'dataset_role':'frozen_end_to_end_RTL_coverage_not_statistical_performance','selection_rule':'first manifest replica per synthetic family; all three stress types; public day4 fixed source times0/28800/43200/64800; first source chunk per each city flow file; first400s each','model_scores_read_for_rule':False,'performance_reporting':'full111 heldout scenarios use the separately labelled event-equivalent reference; this subset is for cycle-level data-path and control cross-checks, not a selected performance headline','case_count':len(rows),'seconds_per_case':400,'logical_seconds':sum(map(len,rows.values())),'rows':sum(map(len,rows.values())),'case_details':[selected[k] for k in sorted(selected)]}
(ROOT/'data/rtl_coverage_manifest.json').write_text(json.dumps(meta,ensure_ascii=False,indent=2),encoding='utf-8')
print(json.dumps({'cases':len(rows),'seconds':meta['logical_seconds'],'ids':sorted(rows)}))
