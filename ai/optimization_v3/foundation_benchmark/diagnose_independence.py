import json,time
from pathlib import Path
import numpy as np
import torch
from chronos.chronos3.pipeline import Chronos3Pipeline
ROOT=Path(__file__).resolve().parent
torch.set_num_threads(4)
p=Chronos3Pipeline.from_pretrained('amazon/chronos-3-small',device_map='cuda')
x=np.load(ROOT/'results/validation_windows.npz')['context']
two=x[[0,2]]
records=[]
for options in [dict(snap_integers=True),dict(snap_integers=False),dict(snap_integers=False,context_upsampling=False),dict(snap_integers=False,context_upsampling=False,symmetric_averaging=False)]:
    kw=dict(prediction_length=64,context_length=128,cross_learning=False,**options)
    start=time.perf_counter()
    with torch.inference_mode():
        a=p.predict(torch.from_numpy(two[:1,None,:]),batch_size=1,**kw)[0].float().cpu().numpy()
        b=p.predict(torch.from_numpy(two[:,None,:]),batch_size=2,**kw)[0].float().cpu().numpy()
        c=p.predict(torch.from_numpy(two[::-1].copy()[:,None,:]),batch_size=2,**kw)[1].float().cpu().numpy()
    delta=np.maximum(abs(a-b),abs(a-c));index=np.unravel_index(np.argmax(delta),delta.shape)
    record={'options':options,'max_absolute_difference':float(delta.max()),'values_over_atol1e4':int((delta>1e-4).sum()),
            'argmax':list(map(int,index)),'solo_value':float(a[index]),'paired_value':float(b[index]),'reversed_value':float(c[index]),
            'passes_atol_rtol1e4':bool(np.allclose(a,b,atol=1e-4,rtol=1e-4) and np.allclose(a,c,atol=1e-4,rtol=1e-4)),
            'seconds':time.perf_counter()-start}
    records.append(record);print(json.dumps(record),flush=True)
(ROOT/'independence_diagnosis.json').write_text(json.dumps(records,indent=2))
