"""Reproducible grouped synthetic-traffic training and bit-exact export. No file hashes."""
import argparse, copy, csv, json, math, platform, time
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parent
KINDS = ['stationary', 'steps', 'ramp', 'periodic', 'platoon', 'sparse', 'extended']

def trajectory(seed, kind, n=512):
    r = np.random.default_rng(seed); t = np.arange(n)
    if kind == 'stationary':
        a = r.binomial(3, r.uniform(.04,.85), n)
    elif kind == 'steps':
        rate = np.zeros(n); i=0
        while i<n:
            j=min(n,i+int(r.integers(16,100))); rate[i:j]=r.uniform(0,3); i=j
        a=np.floor(rate).astype(int)+(r.random(n)<rate%1)
    elif kind == 'ramp':
        period=int(r.integers(40,180)); phase=r.uniform(0,1)
        wave=1-abs(((t/period+phase)%1)*2-1)
        rate=r.uniform(.05,.5)+r.uniform(1,2.4)*wave
        a=np.floor(rate).astype(int)+(r.random(n)<rate%1)
    elif kind == 'periodic':
        rate=np.clip(r.uniform(.5,1.7)+r.uniform(.4,1.4)*np.sin(2*np.pi*t/r.integers(24,120)+r.uniform(0,6.28)),0,3)
        a=np.floor(rate).astype(int)+(r.random(n)<rate%1)
    elif kind == 'platoon':
        period=int(r.integers(18,90)); on=int(r.integers(4,max(5,period//2)))
        a=(((t+int(r.integers(period)))%period)<on)*int(r.integers(1,4))
        a=np.where(r.random(n)<.03,r.integers(0,4,n),a)
    elif kind == 'sparse':
        a=(r.random(n)<r.uniform(.02,.2))*r.integers(1,4,n)
    else:
        # Manual pulse domain supplements switch traffic, not a real-road claim.
        rate=r.uniform(0,7)+r.uniform(0,4)*np.sin(2*np.pi*t/r.integers(40,160))
        a=np.clip(np.floor(rate+.5),0,15).astype(int)
    return np.asarray(a,dtype=np.uint8)

def dataset(split, count, seed):
    xs=[];ys=[];ids=[];kinds=[]
    for g in range(count):
        kind=KINDS[g%len(KINDS)]; a=trajectory(seed+g*7919,kind)
        windows=np.lib.stride_tricks.sliding_window_view(a,16)
        xs.append(windows[:,:8]);ys.append(windows[:,8:].mean(1));ids.extend([g]*len(windows));kinds.extend([kind]*len(windows))
    return dict(x=np.concatenate(xs).astype(np.float32),y=np.concatenate(ys).astype(np.float32),group=np.array(ids),kind=np.array(kinds),split=split)

def fixed_predict(x, p, bits=12, frac=8):
    # activation and parameter bit widths both vary for the quantization comparison.
    af=frac; lim=(1<<bits)-1; lo=-(1<<(bits-1)); hi=(1<<(bits-1))-1
    q=lambda w: np.clip(np.floor(w*(1<<frac)+.5),lo,hi).astype(np.int64)
    w1,b1,w2,b2=[q(np.asarray(p[k])) for k in ['w1','b1','w2','b2']]
    act=np.clip(np.floor(np.asarray(x)/4*(1<<af)+.5),0,lim).astype(np.int64)
    h=np.clip((act@w1.T+(b1<<af)+(1<<(frac-1)))>>frac,0,lim)
    out=np.clip((h@w2.T+(b2<<af)+(1<<(frac-1)))>>frac,0,lim).reshape(-1)
    # Network y is flow/4: output flow Q4 = y_quant * 64 / 2**af.
    q4=np.clip((out+(1<<(af-7)))>>(af-6),0,255) if af>=7 else np.clip(out<<(6-af),0,255)
    return out/(1<<af)*4, q4.astype(np.int64), (w1,b1,w2,b2)

def metric(y,p,groups=None):
    e=np.asarray(p)-np.asarray(y)
    d={'mae':float(np.abs(e).mean()),'rmse':float(np.sqrt(np.square(e).mean()))}
    if groups is not None:d['trajectory_macro_mae']=float(np.mean([np.abs(e[groups==g]).mean() for g in np.unique(groups)]))
    return d

def export_vectors(p):
    r=np.random.default_rng(98173)
    x=np.vstack([r.integers(0,4,(2048,8)),r.integers(0,16,(512,8)),np.zeros((1,8)),np.full((1,8),3),np.full((1,8),15)])
    _,pred,_=fixed_predict(x,p)
    np.savetxt(ROOT/'data/predictor_vectors.txt',np.column_stack([x,pred]),fmt='%d')

def control_data():
    n=1800;t=np.arange(n); r=np.random.default_rng(77123)
    cases=[]
    cases.append((r.binomial(1,.35,n),r.binomial(1,.35,n)))
    cases.append((((t%90)<12).astype(int)*3, r.binomial(1,.25,n)))
    cases.append((r.binomial(1,.25,n),((t%90)<12).astype(int)*3))
    cases.append((((t%72)<10).astype(int)*3,(((t+36)%72)<10).astype(int)*3))
    cases.append((r.binomial(2,.25,n),r.binomial(2,.25,n)))
    cases.append((np.where((t>200)&(t<235),3,0),r.binomial(1,.2,n)))
    cases.append((np.full(n,3),np.full(n,3)))
    cases.append((r.binomial(1,.4,n),r.binomial(1,.4,n)))
    cases.append((np.where((t%240)<3,16,r.binomial(1,.2,n)),r.binomial(1,.3,n)))
    names=['steady_low','ew_platoon','ns_platoon','alternating_platoons','random_bursty','spike_then_drop','overload','priority_pedestrian','out_of_domain']
    with (ROOT/'data/control_traces.txt').open('w') as f:
        for i,(ew,ns) in enumerate(cases):
            for j,(e,s) in enumerate(zip(ew,ns)):
                pr=4 if i==7 and j%200==60 else (1 if i==7 and j%200==40 else 0)
                ped=3 if i==7 and j%200==100 else 0
                if j>=n-180:e=s=pr=ped=0
                f.write(f'{i} {int(e)} {int(s)} {pr} {ped}\n')
    (ROOT/'data/control_manifest.json').write_text(json.dumps({'seed':77123,'seconds_per_case':n,'drain_seconds':180,'cases':names,'selection':'frozen before training; no case removed based on outcome'},indent=2))

def main():
    import torch
    from torch import nn
    ap=argparse.ArgumentParser();ap.add_argument('--steps',type=int,default=1000);a=ap.parse_args()
    for d in ['model','data','results']:(ROOT/d).mkdir(exist_ok=True)
    torch.set_num_threads(4);torch.set_float32_matmul_precision('highest')
    device='cuda' if torch.cuda.is_available() else 'cpu'; start=time.time()
    env={'python':platform.python_version(),'torch':torch.__version__,'numpy':np.__version__,'device':device,'gpu':torch.cuda.get_device_name(0) if device=='cuda' else None,'date':'2026-12-06','steps_per_search':a.steps}
    print(json.dumps(env),flush=True)
    train=dataset('train',384,100001);val=dataset('validation',64,9000001);test=dataset('test',64,19000001)
    np.savez_compressed(ROOT/'data/test_windows.npz',**{k:v for k,v in test.items() if k!='split'})
    (ROOT/'data/dataset_manifest.json').write_text(json.dumps({'type':'synthetic; switch and manual pulse simulation','history':8,'horizon':8,'trajectory_length':512,'families':KINDS,'split_before_windowing':True,'splits':{d['split']:{'trajectories':int(len(np.unique(d['group']))),'windows':len(d['y']),'seed':s} for d,s in [(train,100001),(val,9000001),(test,19000001)]}},indent=2))
    x=torch.tensor(train['x']/4,device=device);y=torch.tensor(train['y'][:,None]/4,device=device)
    xv=torch.tensor(val['x']/4,device=device);yv=torch.tensor(val['y'][:,None]/4,device=device)
    class MLP(nn.Module):
        def __init__(self,h):
            super().__init__();self.fc1=nn.Linear(8,h);self.fc2=nn.Linear(h,1);self.qat=False
        def fq(self,z,signed=True):
            lo,hi=(-2048,2047) if signed else (0,4095)
            q=(torch.floor(z*256+.5).clamp(lo,hi)/256-z).detach()+z
            return q
        def forward(self,z):
            if not self.qat:return self.fc2(torch.relu(self.fc1(z))).clamp(0,3.999)
            z=self.fq(z,False)
            h=self.fq(torch.relu(nn.functional.linear(z,self.fq(self.fc1.weight),self.fq(self.fc1.bias))),False)
            return self.fq(nn.functional.linear(h,self.fq(self.fc2.weight),self.fq(self.fc2.bias)),False)
    def params(m):return {k:t.detach().cpu().numpy().tolist() for k,t in [('w1',m.fc1.weight),('b1',m.fc1.bias),('w2',m.fc2.weight),('b2',m.fc2.bias)]}
    runs=[];best=None;bestscore=float('inf');bestmodel=None
    for h in [8,16,32]:
        for seed in [11,29]:
            for lr in [.003,.01]:
                torch.manual_seed(seed);m=MLP(h).to(device);opt=torch.optim.AdamW(m.parameters(),lr=lr,weight_decay=1e-4)
                runstart=time.time();state=None;score=float('inf')
                for step in range(a.steps):
                    idx=torch.randint(len(x),(4096,),device=device)
                    loss=nn.functional.mse_loss(m(x[idx]),y[idx]);opt.zero_grad(set_to_none=True);loss.backward();torch.nn.utils.clip_grad_norm_(m.parameters(),1.);opt.step()
                    if (step+1)%200==0:
                        with torch.no_grad():v=float((m(xv)-yv).abs().mean().item()*4)
                        if v<score:score=v;state=copy.deepcopy(m.state_dict())
                m.load_state_dict(state);p=params(m);_,q,_=fixed_predict(val['x'],p)
                row={'hidden':h,'seed':seed,'lr':lr,'validation_float_mae':score,'validation_q4_mae':metric(val['y'],q/16)['mae'],'seconds':time.time()-runstart};runs.append(row);print('SEARCH '+json.dumps(row),flush=True)
                if h==16 and row['validation_q4_mae']<bestscore:bestscore=row['validation_q4_mae'];best=row.copy();bestmodel=copy.deepcopy(m)
    m=bestmodel;pfloat=params(m);m.qat=True;opt=torch.optim.AdamW(m.parameters(),lr=.0005,weight_decay=1e-4)
    bestqat=copy.deepcopy(m.state_dict());qscore=bestscore;qat_trials=[]
    for step in range(600):
        idx=torch.randint(len(x),(4096,),device=device);loss=nn.functional.mse_loss(m(x[idx]),y[idx]);opt.zero_grad(set_to_none=True);loss.backward();opt.step()
        if (step+1)%100==0:
            _,pred,_=fixed_predict(val['x'],params(m));score=metric(val['y'],pred/16)['mae'];qat_trials.append({'step':step+1,'validation_q4_mae':score});print(f'QAT step={step+1} val_mae={score:.6f}',flush=True)
            if score<qscore:qscore=score;bestqat=copy.deepcopy(m.state_dict())
    m.load_state_dict(bestqat);p=params(m)
    # Freeze selection on validation; only now evaluate the held-out test.
    qtable=[]
    for bits,frac in [(8,4),(10,6),(12,8)]:
        real,pred,_=fixed_predict(val['x'],p,bits,frac);qtable.append({'bits':bits,'frac':frac,'validation_q4':metric(val['y'],pred/16),'validation_real':metric(val['y'],real)})
    p['contract']={'hidden':16,'weight_bits':12,'fraction_bits':8,'activation_bits':12,'input_divisor':4,'prediction_frac_bits':4,'rounding':'floor(v+0.5), including signed negative half ties','history_oldest_first':True,'horizon_seconds':8,'parameter_words':161}
    (ROOT/'model/model.json').write_text(json.dumps(p,indent=2))
    torch.save({'state_dict':m.state_dict(),'architecture':'8-16-1 ReLU','selection':best,'contract':p['contract']},ROOT/'model/checkpoint.pt')
    _,_,qparams=fixed_predict(np.zeros((1,8)),p)
    w1,b1,w2,b2=qparams;words=[]
    for w,b in zip(w1,b1):words.extend(w.tolist()+[int(b)])
    words.extend(w2.reshape(-1).tolist()+[int(b2[0])])
    (ROOT/'model/weights.hex').write_text(''.join(f'{int(v)&4095:03x}\n' for v in words))
    rows=[]
    with torch.no_grad():fp=m.fc2(torch.relu(m.fc1(torch.tensor(test['x']/4,device=device)))).clamp(0,3.999).cpu().numpy().reshape(-1)*4
    real,q4,_=fixed_predict(test['x'],p)
    xt=np.column_stack([train['x'],np.ones(len(train['x']))]);ridge=np.linalg.solve(xt.T@xt+np.eye(9)*1e-3,xt.T@train['y'])
    predictions={'persistence':test['x'][:,-1],'moving_average_8':test['x'].mean(1),'linear_ridge':np.column_stack([test['x'],np.ones(len(test['x']))])@ridge,'mlp_float':fp,'mlp_fixed_real':real,'mlp_fixed_q4':q4/16}
    metrics={k:metric(test['y'],v,test['group']) for k,v in predictions.items()}
    bykind={kind:{k:metric(test['y'][test['kind']==kind],v[test['kind']==kind]) for k,v in predictions.items()} for kind in KINDS}
    result={'environment':env,'selection':best,'selected_stage':'QAT' if qscore<bestscore else 'PTQ','selection_constraint':'hidden=16 frozen before training; other widths are architecture ablations','qat_trials':qat_trials,'selected_validation_q4_mae':qscore,'test_metrics':metrics,'test_by_family':bykind,'quantization_validation':qtable,'quantization_test_error':{'fixed_real_vs_float':metric(fp,real),'q4_vs_float':metric(fp,q4/16),'max_abs_q4_vs_float':float(np.max(abs(q4/16-fp)))},'elapsed_seconds':time.time()-start,'elapsed_scope':'dataset generation, search, QAT, held-out evaluation and model export','all_search_runs':runs,'test_used_for_selection':False}
    (ROOT/'results/training_results.json').write_text(json.dumps(result,indent=2))
    with (ROOT/'results/search.csv').open('w',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=list(runs[0]));writer.writeheader();writer.writerows(runs)
    np.savez_compressed(ROOT/'results/test_predictions.npz',target=test['y'],group=test['group'],kind=test['kind'],**predictions)
    export_vectors(p);control_data()
    print('TRAINING_COMPLETE '+json.dumps(metrics),flush=True)

if __name__=='__main__':main()
