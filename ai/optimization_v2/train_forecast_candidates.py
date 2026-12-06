"""Control-domain forecast candidates. Selection later uses closed-loop queue area."""
import argparse,copy,json,sys,time
from pathlib import Path
import numpy as np
import torch
from torch import nn
ROOT=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT.parent))
from train import fixed_predict

def windows(path):
    rows=np.loadtxt(path,dtype=np.int64);xs=[];ys=[]
    for case in np.unique(rows[:,0]):
        # Exclude artificial end-of-evaluation drain from fitting labels.
        a=rows[rows[:,0]==case,1:3][:-180]
        for d in range(2):
            w=np.lib.stride_tricks.sliding_window_view(a[:,d],16)
            xs.append(w[:,:8]);ys.append(w[:,8:].mean(1))
    return np.concatenate(xs).astype(np.float32),np.concatenate(ys).astype(np.float32)

class MLP(nn.Module):
    def __init__(self):
        super().__init__();self.fc1=nn.Linear(8,16);self.fc2=nn.Linear(16,1);self.qat=False
    def fq(self,z,signed=True):
        lo,hi=(-2048,2047) if signed else (0,4095)
        return z+(torch.floor(z*256+.5).clamp(lo,hi)/256-z).detach()
    def forward(self,z):
        if not self.qat:return self.fc2(torch.relu(self.fc1(z))).clamp(0,3.999)
        h=self.fq(torch.relu(nn.functional.linear(self.fq(z,False),self.fq(self.fc1.weight),self.fq(self.fc1.bias))),False)
        return self.fq(nn.functional.linear(h,self.fq(self.fc2.weight),self.fq(self.fc2.bias)),False)
def params(m):return {k:v.detach().cpu().numpy().tolist() for k,v in [('w1',m.fc1.weight),('b1',m.fc1.bias),('w2',m.fc2.weight),('b2',m.fc2.bias)]}
def export(p,out):
    out.mkdir(parents=True,exist_ok=True);(out/'model.json').write_text(json.dumps(p,indent=2))
    _,_,qp=fixed_predict(np.zeros((1,8)),p);w1,b1,w2,b2=qp;words=[]
    for w,b in zip(w1,b1):words.extend(w.tolist()+[int(b)])
    words.extend(w2.reshape(-1).tolist()+[int(b2[0])])
    (out/'weights.hex').write_text(''.join(f'{int(w)&4095:03x}\n' for w in words))
def main():
    start=time.time();torch.set_num_threads(4);device='cuda' if torch.cuda.is_available() else 'cpu'
    ap=argparse.ArgumentParser();ap.add_argument('--steps',type=int,default=1800);args=ap.parse_args()
    tx,ty=windows(ROOT/'data/train_traces.txt');vx,vy=windows(ROOT/'data/validation_traces.txt')
    x=torch.tensor(tx/4,device=device);y=torch.tensor(ty[:,None]/4,device=device)
    xv=torch.tensor(vx/4,device=device);yv=torch.tensor(vy[:,None]/4,device=device)
    initial=ROOT/'baseline_v1/model/model.json'
    if not initial.exists():initial=ROOT.parent/'model/model.json'
    old=json.loads(initial.read_text());out=ROOT/'candidates';out.mkdir(exist_ok=True)
    export(old,out/'v1');records=[]
    for loss_name in ['mse','mae']:
        for seed in [11,29,47]:
            name=f'{loss_name}_{seed}';torch.manual_seed(seed);m=MLP().to(device)
            # Preserve numerical coverage learned from the first-stage wider-flow data.
            with torch.no_grad():
                for key,target in [('w1',m.fc1.weight),('b1',m.fc1.bias),('w2',m.fc2.weight),('b2',m.fc2.bias)]:target.copy_(torch.tensor(old[key],device=device))
            opt=torch.optim.AdamW(m.parameters(),lr=.002,weight_decay=1e-4);best=float('inf');state=None
            for step in range(args.steps):
                idx=torch.randint(len(x),(4096,),device=device);pred=m(x[idx]);err=pred-y[idx]
                loss=err.square().mean() if loss_name=='mse' else err.abs().mean()
                opt.zero_grad(set_to_none=True);loss.backward();torch.nn.utils.clip_grad_norm_(m.parameters(),1.);opt.step()
                if (step+1)%200==0:
                    _,q,_=fixed_predict(vx,params(m));score=float(np.mean(abs(q/16-vy)))
                    if score<best:best=score;state=copy.deepcopy(m.state_dict())
            m.load_state_dict(state);ptq=copy.deepcopy(state);m.qat=True;opt=torch.optim.AdamW(m.parameters(),lr=.0003,weight_decay=1e-4);stage='PTQ'
            for step in range(300):
                idx=torch.randint(len(x),(4096,),device=device);err=m(x[idx])-y[idx]
                loss=err.square().mean() if loss_name=='mse' else err.abs().mean()
                opt.zero_grad(set_to_none=True);loss.backward();opt.step()
                if (step+1)%100==0:
                    _,q,_=fixed_predict(vx,params(m));score=float(np.mean(abs(q/16-vy)))
                    if score<best:best=score;state=copy.deepcopy(m.state_dict());stage='QAT'
            m.load_state_dict(state);p=params(m);p['contract']=old['contract'];p['training_domain']='optimization_v2 grouped control training traces; final holdout excluded'
            export(p,out/name);torch.save({'state_dict':m.state_dict(),'architecture':'8-16-1','stage':stage},out/name/'checkpoint.pt')
            row={'name':name,'loss':loss_name,'seed':seed,'forecast_validation_mae':best,'stage':stage};records.append(row);print('CANDIDATE '+json.dumps(row),flush=True)
    result={'device':device,'gpu':torch.cuda.get_device_name(0) if device=='cuda' else None,'torch':torch.__version__,'train_windows':len(tx),'validation_windows':len(vx),'steps':args.steps,'candidates':records,'seconds':time.time()-start,'selection':'candidate selection deferred to paired closed-loop validation; final data not read'}
    (ROOT/'training_candidates.json').write_text(json.dumps(result,indent=2));print('FORECAST_CANDIDATES_COMPLETE '+json.dumps(result),flush=True)
if __name__=='__main__':main()
