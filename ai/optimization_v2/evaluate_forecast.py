"""Held-out forecast audit after control/model freeze; no selection logic."""
import json,sys
from pathlib import Path
import numpy as np
ROOT=Path(__file__).resolve().parent;AI=ROOT.parent
sys.path.insert(0,str(AI))
from train import fixed_predict,metric

def get_windows(split):
    a=np.loadtxt(ROOT/f'data/{split}_traces.txt',dtype=np.int64)
    m=json.loads((ROOT/f'data/{split}_manifest.json').read_text());nmain=m['main_cases']
    xs=[];ys=[];groups=[];families=[]
    reps=m['replicas_per_main_family']
    for case in range(nmain):
        seq=a[a[:,0]==case,1:3][:-180]
        for d in range(2):
            w=np.lib.stride_tricks.sliding_window_view(seq[:,d],16)
            xs.append(w[:,:8]);ys.append(w[:,8:].mean(1));groups.extend([case]*len(w));families.extend([m['main_families'][case//reps]]*len(w))
    return np.concatenate(xs),np.concatenate(ys),np.asarray(groups),np.asarray(families)

def main():
    selection=json.loads((ROOT/'selection.json').read_text());assert selection['selected']['model']=='mae_47'
    p=json.loads((AI/'model/model.json').read_text());old=json.loads((ROOT/'baseline_v1/model/model.json').read_text())
    x,y,groups,families=get_windows('final_holdout');vx,vy,_,_=get_windows('validation')
    w1,b1,w2,b2=[np.asarray(p[k]) for k in ['w1','b1','w2','b2']]
    fp=np.clip(np.maximum(x/4@w1.T+b1,0)@w2.T+b2,0,3.999).reshape(-1)*4
    real,q,_=fixed_predict(x,p);_,oldq,_=fixed_predict(x,old)
    pred={'persistence':x[:,-1],'moving_average_8':x.mean(1),'v1_mlp_q4':oldq/16,'mlp_float':fp,'mlp_fixed_real':real,'mlp_fixed_q4':q/16}
    quant=[]
    for bits,frac in [(8,4),(10,6),(12,8)]:
        re,qq,_=fixed_predict(vx,p,bits,frac);quant.append({'bits':bits,'frac':frac,'validation_q4':metric(vy,qq/16),'validation_real':metric(vy,re)})
    result={'version':'V2 queue-oriented model/policy selection','selected_model':'mae_47','selected_stage':'PTQ','data_scope':'36 independent final main scenarios; both directions, active intervals only; no drain labels; synthetic0..3 arrivals','test_windows':len(y),'test_case_groups':len(set(groups.tolist())),'test_used_for_selection':False,'selection_basis':'1792 model-policy combinations fitted on train;56 shortlisted pairs and source ablations evaluated on validation; final untouched until freeze','training_candidates':json.loads((ROOT/'training_candidates.json').read_text()),'control_selection':selection['selected'],'test_metrics':{k:metric(y,v,groups) for k,v in pred.items()},'test_by_family':{f:{k:metric(y[families==f],v[families==f]) for k,v in pred.items()} for f in sorted(set(families.tolist()))},'quantization_validation':quant,'quantization_test_error':{'fixed_real_vs_float':metric(fp,real),'q4_vs_float':metric(fp,q/16),'max_abs_q4_vs_float':float(max(abs(fp-q/16)))},'accuracy_supported_observed_range':[0,3],'hardware_numeric_supported_range':[0,15]}
    out=ROOT/'results';out.mkdir(exist_ok=True);(out/'forecast_audit.json').write_text(json.dumps(result,indent=2))
    np.savez_compressed(out/'forecast_predictions.npz',target=y,group=groups,kind=families,**pred)
    print(json.dumps(result['test_metrics'],indent=2))
if __name__=='__main__':main()
