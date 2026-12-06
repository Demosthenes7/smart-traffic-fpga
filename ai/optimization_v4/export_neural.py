"""Freeze/export the validation-selected V4 neural component, not final control.

Writes separate weights_v4 names; preserves the current V3 deployment. Fresh
data remain sealed until the independent FINAL_SELECTION controller admission.
"""
from pathlib import Path
import json,sys
import numpy as np
ROOT=Path(__file__).resolve().parent;PROJECT=ROOT.parents[1]
V3=ROOT.parent/'optimization_v3';sys.path.insert(0,str(V3))
from model_math import dimensions,quantize_parameters,generic_fixed_predict
selection={'version':'V4 neural component','selected_model':'training/candidates/n128_h256_asym15_s619/model.json',
  'architecture':{'inputs':128,'hidden':256,'outputs':4,'lanes':128,'horizons':[8,16,32,64]},
  'selection_evidence':'bridge_validation/report.json','criterion':'best worst-domain queue ratio across original/new synthetic validation and public day3 counted once',
  'new_final_opened':False,'control_still_under_validation':True}
p=json.loads((ROOT/selection['selected_model']).read_text(encoding='utf-8'));n,h,o=dimensions(p);lanes=128
assert (n,h,o)==(128,256,4)
w1,b1,w2,b2=quantize_parameters(p);words=[]
for block in range(h//lanes):
    for feature in range(n+1):
        row=[int(b1[block*lanes+j] if feature==n else w1[block*lanes+j,feature]) for j in range(lanes)]
        words.append(sum((v&4095)<<(12*j) for j,v in enumerate(row)))
for feature in range(h+1):
    row=[int((b2[j] if feature==h else w2[j,feature]) if j<o else 0) for j in range(lanes)]
    words.append(sum((v&4095)<<(12*j) for j,v in enumerate(row)))
target=PROJECT/'ai/model';target.mkdir(exist_ok=True)
(target/'weights_v4.hex').write_text(''.join(f'{word:0{lanes*3}x}\n' for word in words),encoding='ascii')
(target/'model_v4.json').write_text(json.dumps(p,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
rng=np.random.default_rng(20261206427)
x=np.vstack([rng.integers(0,4,(2048,n)),rng.integers(0,16,(512,n)),np.zeros((1,n),int),np.full((1,n),3),np.full((1,n),15)])
_,q,_=generic_fixed_predict(x,p)
np.savetxt(PROJECT/'ai/data/predictor_v4_vectors.txt',np.column_stack([x,q]),fmt='%d')
selection.update(parameter_words=int(w1.size+b1.size+w2.size+b2.size),weight_bits=12,fraction_bits=8,
  rom_depth=len(words),rom_width_bits=lanes*12,vector_windows=len(x),inference_cycles=1054)
if (ROOT/'FINAL_SELECTION.json').exists():
    final=json.loads((ROOT/'FINAL_SELECTION.json').read_text())
    if final.get('frozen_for_fresh_final'):
        assert final['selected_model']==selection['selected_model']
        selection['control_still_under_validation']=False
        selection['control_freeze_record']='ai/optimization_v4/FINAL_SELECTION.json'
(ROOT/'NEURAL_SELECTION.json').write_text(json.dumps(selection,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
(target/'v4_export.json').write_text(json.dumps(selection,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
print(json.dumps(selection,ensure_ascii=False))
