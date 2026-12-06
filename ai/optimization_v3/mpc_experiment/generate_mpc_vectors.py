"""Deterministic independent integer reference states for the standalone MPC TB."""
from pathlib import Path
import argparse
import json
import numpy as np
from run_bounded import reference

HERE=Path(__file__).resolve().parent


def main():
    parser=argparse.ArgumentParser();parser.add_argument('--output',type=Path,default=HERE.parents[1]/'data/mpc_vectors.txt')
    parser.add_argument('--horizon',type=int,default=32);parser.add_argument('--eta',type=int,default=8)
    parser.add_argument('--count',type=int,default=2048);args=parser.parse_args()
    seed=2026120693;rng=np.random.default_rng(seed);states=[]
    for phase in range(4):
        for elapsed in (0,14,15,30,44,63):states.append((phase,elapsed,[0,0],[0]*8))
        for queues in ([255,0],[0,255],[255,255]):
            states.append((phase,14,list(queues),[255]*8))
            states.append((phase,44,list(queues),[255,0,0,255,255,0,0,255]))
            states.append((phase,0,list(queues),[0,255,255,0,0,255,255,0]))
    while len(states)<args.count:
        states.append((int(rng.integers(0,4)),int(rng.integers(0,64)),rng.integers(0,256,2).tolist(),rng.integers(0,256,8).tolist()))
    args.output.parent.mkdir(parents=True,exist_ok=True)
    with args.output.open('w',encoding='utf-8',newline='\n') as stream:
        for phase,elapsed,queues,pred in states:
            budget,costs=reference(phase,elapsed,queues,pred,args.horizon,args.eta)
            ew=sum(pred[2*head]<<(8*head) for head in range(4))
            ns=sum(pred[2*head+1]<<(8*head) for head in range(4))
            row=[phase,elapsed,*queues,ew,ns,budget,*costs]
            stream.write(' '.join(map(str,row))+'\n')
    metadata={'seed':seed,'states':len(states),'horizon':args.horizon,'eta':args.eta,'future_data_used':False,
      'reference':'Independent Python scalar implementation, previously cross-checked against C++ costs',
      'columns':['phase','elapsed','queue_ew','queue_ns','packed_ew','packed_ns','expected_budget']+[f'cost_L{v}' for v in range(15,46,2)],
      'packed_order':'low byte8s then16s,32s,64s; unsigned decimal32-bit values',
      'coverage':'all4 phases, elapsed0..63, queues0/255, rates0/255, positive and clipped-negative differences, all-zero exact ties'}
    (HERE/'mpc_vectors_manifest.json').write_text(json.dumps(metadata,indent=2)+'\n')
    print(json.dumps({'output':str(args.output),'states':len(states),'candidate_costs':len(states)*16,'horizon':args.horizon,'eta':args.eta}))


if __name__=='__main__':main()
