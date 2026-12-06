from __future__ import annotations
import importlib, json, time, traceback
from pathlib import Path
import torch
ROOT=Path(__file__).resolve().parent
report={}
for model_id, module, cls_name in [('amazon/chronos-2','chronos.chronos2.pipeline','Chronos2Pipeline'),('amazon/chronos-3-small','chronos.chronos3.pipeline','Chronos3Pipeline')]:
    start=time.perf_counter()
    try:
        cls=getattr(importlib.import_module(module),cls_name)
        pipeline=cls.from_pretrained(model_id,device_map='cuda')
        report[model_id]={'available':True,'seconds':time.perf_counter()-start,'parameters':sum(p.numel() for p in pipeline.model.parameters()),'quantiles':list(pipeline.quantiles),'predictor_class':cls_name}
        del pipeline;torch.cuda.empty_cache()
    except Exception:
        report[model_id]={'available':False,'seconds':time.perf_counter()-start,'error':traceback.format_exc()}
    (ROOT/'model_availability.json').write_text(json.dumps(report,indent=2),encoding='utf-8')
    print(json.dumps({model_id:report[model_id]}),flush=True)
