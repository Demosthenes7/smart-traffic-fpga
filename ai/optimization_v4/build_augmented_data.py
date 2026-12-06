"""Training coverage expansion from documented generator ranges, never scores.

Uses new 910/920 seed blocks for training/validation. No final path is opened.
Half of new replicas cover the legacy-extreme parameter interval that V3 had
reserved for its test. Those intervals are now explicit V4 training support.
"""
from pathlib import Path
import json,os,sys
ROOT=Path(__file__).resolve().parent
V3=Path(os.environ.get('TRAFFIC_V3_ROOT',str(ROOT.parent/'optimization_v3')))
sys.path.insert(0,str(V3))
import generate_benchmark as g

def build(split,repeats,base,role):
    out=ROOT/'augmented_data';out.mkdir(exist_ok=True)
    old=V3/'public_mixed'
    if not old.exists():old=V3/'public_data/mixed_v3_data'
    previous=json.loads((old/f'{split}_manifest.json').read_text(encoding='utf-8-sig'))
    public=[d for d in previous['case_details'] if d['family'].startswith('public_')]
    public_byid={d['id']:d for d in public};details=[];seconds=1800
    with (out/f'{split}_traces.txt').open('w',encoding='ascii',newline='\n') as f:
        for family_index,family in enumerate(g.FAMILIES):
            for replica in range(repeats):
                case=len(details);seed=base+family_index*10000+replica*100
                extended=replica>=repeats//2 and family!='steady_low'
                rows,params=g.make_main(family,seconds,seed,extended)
                for row in rows:f.write(str(case)+' '+' '.join(map(str,row))+'\n')
                details.append({'id':case,'name':f'{family}/aug{replica}','family':family,'seed':seed,'replica':replica,
                  'stress':False,'stratum':'expanded_parameter_support' if extended else 'original_parameter_support',
                  'parameters':params,**g.stats(rows,seconds-g.DRAIN_SECONDS)})
        mapping={old_id:len(details)+i for i,old_id in enumerate(public_byid)}
        counts={key:0 for key in public_byid}
        with (old/f'{split}_traces.txt').open() as source:
            for line in source:
                fields=line.split();case=int(fields[0])
                if case in public_byid:
                    f.write(str(mapping[case])+' '+' '.join(fields[1:])+'\n');counts[case]+=1
        for old_id,d in public_byid.items():
            assert counts[old_id]==seconds
            details.append({**d,'id':mapping[old_id],'previous_case_id':old_id})
    manifest={'version':'V4_train_coverage_expansion','dataset_role':role,'split':split,'case_count':len(details),
      'rows':len(details)*seconds,'seconds_per_case':seconds,'drain_seconds':180,'maximum_input':6,'case_details':details,
      'seed_base':base,'synthetic_cases':6*repeats,'public_cases':len(public),'final_inputs_opened':False,
      'support_note':'legacy extended parameter intervals are explicitly trained in V4 and not called V4 parameter-OOD',
      'public_reuse':'same original train days1/2 and validation day3, unchanged seconds/counts'}
    (out/f'{split}_manifest.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps({k:manifest[k] for k in ['split','case_count','rows','synthetic_cases','public_cases','seed_base']}),flush=True)

if __name__=='__main__':
    build('train',64,910010000,'optimization_train')
    build('validation',16,920010000,'policy_validation')
