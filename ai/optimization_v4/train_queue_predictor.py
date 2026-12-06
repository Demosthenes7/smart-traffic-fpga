"""V4 conditional-mean/cost-weighted predictor training; train/validation only.

Every produced candidate is evaluated later by complete closed-loop queue
rollouts. The network layout remains the deployable V3 signed12Q8 MLP.
"""
from __future__ import annotations
import argparse,json,os,platform,sys,time
from pathlib import Path
import numpy as np
ROOT=Path(__file__).resolve().parent
V3=Path(os.environ.get('TRAFFIC_V3_ROOT',str(ROOT.parent/'optimization_v3')))
sys.path.insert(0,str(V3))
import train_v3 as common

def main():
    ap=argparse.ArgumentParser();ap.add_argument('--steps',type=int,default=2400);ap.add_argument('--batch',type=int,default=4096)
    ap.add_argument('--seeds',default='307,619');ap.add_argument('--losses',default='mse,asym15,segment')
    ap.add_argument('--architectures',default='128:256,32:64');ap.add_argument('--output',type=Path,default=ROOT/'training')
    ap.add_argument('--data',type=Path)
    ap.add_argument('--public-fraction',type=float,default=None)
    args=ap.parse_args();out=args.output;out.mkdir(parents=True,exist_ok=True)
    archs=[tuple(map(int,a.split(':'))) for a in args.architectures.split(',')]
    common.MAX_HISTORY=max(n for n,h in archs)
    os.environ.setdefault('CUBLAS_WORKSPACE_CONFIG',':4096:8')
    import torch
    from torch import nn
    torch.set_num_threads(4);torch.set_float32_matmul_precision('highest');torch.backends.cuda.matmul.allow_tf32=False
    device='cuda';assert torch.cuda.is_available();started=time.time()
    data=V3/'public_mixed'
    if not data.exists():data=V3/'public_data/mixed_v3_data'
    if args.data is not None:data=args.data
    train_traces,tm=common.read_split(data,'train');val_traces,vm=common.read_split(data,'validation')
    train=common.supervised(train_traces);val=common.supervised(val_traces)
    x=torch.tensor(train['x'],device=device,dtype=torch.float32)/4
    y=torch.tensor(train['y'],device=device,dtype=torch.float32)/4
    public_indices=torch.tensor(np.flatnonzero(np.char.startswith(train['family'],'public_')),device=device)
    synthetic_indices=torch.tensor(np.flatnonzero(~np.char.startswith(train['family'],'public_')),device=device)
    xv=torch.tensor(val['x'],device=device);yv=torch.tensor(val['y'],device=device)
    config={'version':'V4 queue-oriented mean prediction candidates','losses':args.losses,'seeds':args.seeds,'architectures':args.architectures,
      'steps':args.steps,'batch':args.batch,'optimizer':'AdamW lr=.001 wd=.0001 cosine to .0001','input_target_divisor':4,
      'checkpoint_selection':'fixed predeclared final training step; every candidate selected by later queue validation, not minimum MAE',
      'data_roles':['optimization_train','policy_validation'],'new_final_read':False,'old_final_used_for_training':False,
      'data':str(data),'public_sampling_fraction':args.public_fraction,
      'common_history_anchor':common.MAX_HISTORY,
      'environment':{'python':platform.python_version(),'numpy':np.__version__,'torch':torch.__version__,'gpu':torch.cuda.get_device_name(0)}}
    common.atomic_json(out/'training_config.json',config)
    class MLP(nn.Module):
        def __init__(self,n,h):
            super().__init__();self.fc1=nn.Linear(n,h);self.fc2=nn.Linear(h,4)
            nn.init.normal_(self.fc2.weight,0,.02);nn.init.constant_(self.fc2.bias,.1)
        def forward(self,z):return self.fc2(torch.relu(self.fc1(z))).clamp(0,4095/256)
    results=[];log=(out/'training_epochs.jsonl').open('w',encoding='utf-8',buffering=1)
    for n,h in archs:
        for loss_name in args.losses.split(','):
            for seed in map(int,args.seeds.split(',')):
                torch.manual_seed(seed);np.random.seed(seed);m=MLP(n,h).to(device)
                opt=torch.optim.AdamW(m.parameters(),lr=.001,weight_decay=.0001)
                xx=x[:,-n:].contiguous();t0=time.time();name=f'n{n}_h{h}_{loss_name}_s{seed}'
                for step in range(1,args.steps+1):
                    if args.public_fraction is None:ix=torch.randint(len(xx),(args.batch,),device=device)
                    else:
                        count=int(args.batch*args.public_fraction)
                        ix=torch.cat([public_indices[torch.randint(len(public_indices),(count,),device=device)],
                          synthetic_indices[torch.randint(len(synthetic_indices),(args.batch-count,),device=device)]])
                    pred=m(xx[ix]);error=pred-y[ix]
                    weights=torch.tensor([2.,2.,4.,1.],device=device)
                    if loss_name=='mse':loss=(error.square()*weights).mean()
                    elif loss_name=='asym15':loss=(error.square()*torch.where(error<0,1.5,1.)*weights).mean()
                    elif loss_name=='segment':
                        pe=torch.stack([error[:,0],2*error[:,1]-error[:,0],2*error[:,2]-error[:,1],2*error[:,3]-error[:,2]],1)
                        loss=(error.square()*weights).mean()+.5*(pe.square()*torch.tensor([1.,1.,2.,.25],device=device)).mean()
                    else:raise ValueError(loss_name)
                    opt.zero_grad(set_to_none=True);loss.backward();nn.utils.clip_grad_norm_(m.parameters(),1.);opt.step()
                    for group in opt.param_groups:group['lr']=.0001+.0009*.5*(1+np.cos(np.pi*step/args.steps))
                    if step%300==0:
                        p=common.parameters(m,n,h);v=common.fixed_validation(torch,p,xv[:,-n:],yv,65536)
                        rec={'candidate':name,'step':step,'loss':float(loss),'validation':v,'elapsed':time.time()-t0}
                        log.write(json.dumps(rec)+'\n');print(json.dumps(rec),flush=True)
                p=common.parameters(m,n,h);p.update(training_domain='V4_mixed_conditional_mean',training_loss=loss_name)
                v=common.fixed_validation(torch,p,xv[:,-n:],yv,65536)
                result={'name':name,'inputs':n,'hidden':h,'loss':loss_name,'seed':seed,'stage':'PTQ','steps':args.steps,
                  'validation_q4':v,'training_and_validation_seconds':time.time()-t0}
                result=common.export_candidate(torch,m,p,out/'candidates'/name,result,train_traces,val_traces,device,65536)
                results.append(result);common.atomic_json(out/'training_results.json',{'complete':False,'candidates':results,'new_final_read':False})
                print('CANDIDATE_COMPLETE '+json.dumps({'name':name,'mae':v['mean_mae'],'seconds':result['training_and_validation_seconds']}),flush=True)
    common.atomic_json(out/'training_results.json',{'complete':True,'candidates':results,'new_final_read':False,'seconds':time.time()-started})
    print('V4_TRAINING_COMPLETE '+str(len(results)),flush=True)

if __name__=='__main__':main()
