"""Post-freeze accuracy/quantization audit; never chooses or updates a model."""
import json,os,sys,time
from pathlib import Path
import numpy as np
ROOT=Path(__file__).resolve().parent;V3=Path(os.environ.get('TRAFFIC_V3_ROOT',str(ROOT.parent/'optimization_v3')))
sys.path.insert(0,str(V3))
from train_v3 import gpu_q8,gpu_qparams
import event_sim as events
import torch
torch.set_num_threads(4);torch.backends.cuda.matmul.allow_tf32=False

def run(kind,new,old):
    m=json.loads((ROOT/f'final_inputs/fresh_{kind}_manifest.json').read_text())
    cases=events.load_control_traces(ROOT/f'final_inputs/fresh_{kind}.txt');xs=[];ys=[];groups=[]
    for d in m['case_details']:
        if d.get('stress'):continue
        flow=cases[int(d['id'])][:1620 if kind=='synthetic' else 1800,:2]
        assert flow.max()<=15
        for direction in (0,1):
            series=flow[:,direction];x=np.lib.stride_tricks.sliding_window_view(series,128)
            anchors=np.arange(127,len(series)-64);prefix=np.r_[0,series.cumsum()]
            xs.append(x[anchors-127]);ys.append(np.stack([(prefix[anchors+1+h]-prefix[anchors+1])/h for h in [8,16,32,64]],1))
            groups.extend([d.get('source_group',d['family'])]*len(anchors))
    x=np.concatenate(xs);y=np.concatenate(ys);fixed=[];floating=[];previous=[]
    qnew=gpu_qparams(torch,new,'cuda');qold=gpu_qparams(torch,old,'cuda')
    weights=[torch.tensor(new[k],dtype=torch.float64,device='cuda') for k in ['w1','b1','w2','b2']]
    with torch.inference_mode():
        for start in range(0,len(x),8192):
            t=torch.tensor(x[start:start+8192],device='cuda',dtype=torch.float64)
            nq=gpu_q8(torch,t,qnew);oq=gpu_q8(torch,t,qold)
            fixed.append(torch.floor((nq+2)/4).clamp(0,255).cpu().numpy()/16)
            previous.append(torch.floor((oq+2)/4).clamp(0,255).cpu().numpy()/16)
            hidden=torch.relu(t/4@weights[0].T+weights[1]);fp=(hidden@weights[2].T+weights[3]).clamp(0,4095/256)*4
            floating.append(fp.cpu().numpy())
    pred={'V4_float':np.concatenate(floating),'V4_Q4':np.concatenate(fixed),'V3_Q4':np.concatenate(previous),
          'current':np.repeat(x[:,-1,None],4,1),'MA8':np.repeat(x[:,-8:].mean(1)[:,None],4,1)}
    def measure(p,t):
        e=p-t
        return {'mae':float(np.abs(e).mean()),'pooled_rmse':float(np.sqrt(np.square(e).mean())),
          'signed_bias':float(e.mean()),'prediction_mean':float(p.mean()),'target_mean':float(t.mean()),
          'mae_by_horizon':np.abs(e).mean(0).tolist(),'rmse_by_horizon':np.sqrt(np.square(e).mean(0)).tolist()}
    difference=pred['V4_Q4']-pred['V4_float'];group=np.array(groups)
    report={'windows':len(y),'methods':{k:measure(v,y) for k,v in pred.items()},
      'quantization':{'q4_vs_float_mae':float(np.abs(difference).mean()),'max_absolute_difference':float(np.abs(difference).max())},
      'groups':{g:{k:measure(v[group==g],y[group==g]) for k,v in pred.items()} for g in sorted(set(groups))}}
    out=ROOT/'results/forecast_audit';out.mkdir(parents=True,exist_ok=True)
    np.savez_compressed(out/(kind+'_arrays.npz'),target=y,**pred)
    return report

def main():
    t=time.time();freeze=json.loads((ROOT/'FINAL_SELECTION.json').read_text());assert freeze['frozen_for_fresh_final']
    new=json.loads((ROOT/freeze['selected_model']).read_text());old=json.loads((V3/'public_training/candidates/n128_h256_mae_s101/model.json').read_text())
    results={name:run(name,new,old) for name in ['synthetic','public']}
    report={'frozen_before_audit':True,'model_or_precision_selected_here':False,'window_scope':'within-case128 history, complete64 future, artificial drain labels excluded',
      'units':'vehicles/second','parameter_bits':12,'weight_fraction_bits':8,'forecast_fraction_bits':4,'datasets':results,'seconds':time.time()-t}
    (ROOT/'results/forecast_audit/audit.json').write_text(json.dumps(report,indent=2)+'\n')
    print('V4_FORECAST_AUDIT_COMPLETE '+json.dumps({k:{'windows':v['windows'],'V4_Q4':v['methods']['V4_Q4'],'quantization':v['quantization']} for k,v in results.items()}),flush=True)
if __name__=='__main__':main()
