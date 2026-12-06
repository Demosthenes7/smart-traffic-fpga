"""Re-evaluate preexisting synthetic candidates on mixed TRAIN/VALIDATION only."""
import json,shutil,time
from pathlib import Path
import torch
from train_v3 import read_split,forecast_cache
ROOT=Path(__file__).resolve().parent
def main():
    start=time.time();torch.set_num_threads(4)
    training=json.loads((ROOT/'model_training/training_results.json').read_text())
    selection=json.loads((ROOT/'selection.json').read_text())
    records=training['candidates'];names={selection['selected']['model']}
    for arch in {(r['inputs'],r['hidden']) for r in records}:
        names.add(min((r for r in records if (r['inputs'],r['hidden'])==arch),key=lambda r:r['validation_q4']['mean_mae'])['name'])
    train,_=read_split(ROOT/'public_mixed','train');val,_=read_split(ROOT/'public_mixed','validation')
    output=ROOT/'mixed_cache';output.mkdir(exist_ok=True);result=[]
    for name in sorted(names):
        source=ROOT/'model_training/candidates'/name;target=output/name;target.mkdir(exist_ok=True)
        shutil.copyfile(source/'model.json',target/'model.json');shutil.copyfile(source/'checkpoint.pt',target/'checkpoint.pt')
        p=json.loads((source/'model.json').read_text());a=forecast_cache(torch,p,train,target/'forecast_train.npz','cuda',65536);b=forecast_cache(torch,p,val,target/'forecast_validation.npz','cuda',65536)
        result.append({'name':name,'source':'synthetic-trained fixed candidate','train':a,'validation':b});print('RECACHED '+name,flush=True)
    (output/'manifest.json').write_text(json.dumps({'complete':True,'references':result,'seconds':time.time()-start,'final_holdout_read':False},indent=2));print('MIXED_REFERENCE_CACHE_COMPLETE',flush=True)
if __name__=='__main__':main()
