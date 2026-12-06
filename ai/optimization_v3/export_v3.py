"""Export trained V3 parameters into the actual neuron-parallel ROM layout."""
import argparse,json,sys
from pathlib import Path
import numpy as np
from model_math import dimensions,generic_fixed_predict,quantize_parameters
ROOT=Path(__file__).resolve().parent;PROJECT=ROOT.parents[1]
ap=argparse.ArgumentParser();ap.add_argument('--model',type=Path,required=True);ap.add_argument('--lanes',type=int,required=True);ap.add_argument('--output',type=Path,default=PROJECT/'ai/model');ap.add_argument('--vectors',type=Path,default=PROJECT/'ai/data/predictor_v3_vectors.txt');args=ap.parse_args()
p=json.loads(args.model.read_text(encoding='utf-8'));n,h,o=dimensions(p);l=args.lanes
if o!=4 or h%l or l<4:raise ValueError('Four outputs and complete neuron blocks required')
w1,b1,w2,b2=quantize_parameters(p);blocks=h//l;words=[]
for block in range(blocks):
    for feature in range(n+1):
        lanes=[int(b1[block*l+lane] if feature==n else w1[block*l+lane,feature]) for lane in range(l)]
        words.append(sum((v&4095)<<(12*lane) for lane,v in enumerate(lanes)))
for feature in range(h+1):
    lanes=[int((b2[lane] if feature==h else w2[lane,feature]) if lane<4 else 0) for lane in range(l)]
    words.append(sum((v&4095)<<(12*lane) for lane,v in enumerate(lanes)))
args.output.mkdir(parents=True,exist_ok=True)
(args.output/'weights_v3.hex').write_text(''.join(f'{v:0{l*3}x}\n' for v in words),encoding='ascii')
(args.output/'model_v3.json').write_text(json.dumps(p,ensure_ascii=False,indent=2),encoding='utf-8')
rng=np.random.default_rng(2026120667);x=np.vstack([rng.integers(0,4,(2048,n)),rng.integers(0,16,(512,n)),np.zeros((1,n),int),np.full((1,n),3),np.full((1,n),15)])
_,q,_=generic_fixed_predict(x,p);args.vectors.parent.mkdir(parents=True,exist_ok=True);np.savetxt(args.vectors,np.column_stack([x,q]),fmt='%d')
cycles=2*(blocks*(n+5)+(h+5));config={'inputs':n,'hidden':h,'outputs':o,'lanes':l,'horizons':[8,16,32,64],'raw_parameter_words':int(w1.size+b1.size+w2.size+b2.size),'raw_parameter_bits':int((w1.size+b1.size+w2.size+b2.size)*12),'rom_depth':len(words),'rom_width_bits':l*12,'rom_physical_content_bits':len(words)*l*12,'cycles_both_directions':cycles,'latency_us_at_50MHz':cycles/50,'vector_windows':len(x),'source_model':str(args.model.resolve())}
(args.output/'v3_export.json').write_text(json.dumps(config,indent=2));print(json.dumps(config,indent=2))
