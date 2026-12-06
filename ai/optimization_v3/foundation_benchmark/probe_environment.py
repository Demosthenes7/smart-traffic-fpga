from __future__ import annotations
import importlib, importlib.metadata, inspect, json, platform, sys, traceback
from pathlib import Path
ROOT=Path(__file__).resolve().parent
report={'python':platform.python_version(),'executable':sys.executable,'packages':{},'pipelines':{}}
for name in ['torch','numpy','chronos-forecasting','transformers','accelerate','pandas','huggingface-hub','safetensors']:
    try:report['packages'][name]=importlib.metadata.version(name)
    except importlib.metadata.PackageNotFoundError:report['packages'][name]=None
import torch
report['gpu']=torch.cuda.get_device_name(0)
report['system_torch_preserved']=str(torch.__version__)=='2.8.0+cu128'
try:
    import chronos
    report['chronos_module']=str(Path(chronos.__file__).resolve())
    report['chronos_version']=getattr(chronos,'__version__',None)
    for name,module in [('Chronos2Pipeline','chronos.chronos2.pipeline'),('Chronos3Pipeline','chronos.chronos3.pipeline')]:
        try:
            cls=getattr(importlib.import_module(module),name)
            report['pipelines'][name]={'available':True,'predict_signature':str(inspect.signature(cls.predict)),
              'predict_quantiles_signature':str(inspect.signature(cls.predict_quantiles)),
              'source_file':inspect.getfile(cls)}
            (ROOT/(name+'_predict_source.txt')).write_text(inspect.getsource(cls.predict),encoding='utf-8')
            (ROOT/(name+'_quantiles_source.txt')).write_text(inspect.getsource(cls.predict_quantiles),encoding='utf-8')
        except Exception:
            report['pipelines'][name]={'available':False,'error':traceback.format_exc()}
except Exception:
    report['chronos_import_error']=traceback.format_exc()
(ROOT/'environment_probe.json').write_text(json.dumps(report,indent=2),encoding='utf-8')
print(json.dumps(report,indent=2),flush=True)
