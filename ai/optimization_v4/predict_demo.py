"""Load the frozen V4 network and run exact fixed-point NumPy inference."""
import argparse,json,sys
from pathlib import Path
import numpy as np
HERE=Path(__file__).resolve().parent
PROJECT=HERE.parents[1]
sys.path.insert(0,str(HERE.parent/'optimization_v3'))
from model_math import dimensions,generic_fixed_predict

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--history',type=Path,help='CSV with at least128 rows: EW,NS integer arrivals/second, oldest first')
    args=parser.parse_args()
    model=json.loads((PROJECT/'ai/model/model_v4.json').read_text(encoding='utf-8'))
    assert dimensions(model)==(128,256,4)
    if args.history:
        history=np.loadtxt(args.history,delimiter=',',ndmin=2)
        if history.shape[0]<128 or history.shape[1]!=2 or np.any(history<0) or np.any(history>15) or np.any(history!=np.floor(history)):
            parser.error('Provide at least128 valid integer samples0..15 per direction')
        x=history[-128:].T
        expected=None
    else:
        vectors=np.loadtxt(PROJECT/'ai/data/predictor_v4_vectors.txt',dtype=np.int64,max_rows=2,ndmin=2)
        x=vectors[:,:128];expected=vectors[:,128:]
    _,q4,_=generic_fixed_predict(x,model)
    if expected is not None and not np.array_equal(q4,expected):raise AssertionError('Frozen RTL-reference vectors differ')
    print(json.dumps({'model':'V4 128-256-4,12Q8','horizons_seconds':[8,16,32,64],
      'q4':{'EW':q4[0].tolist(),'NS':q4[1].tolist()},
      'vehicles_per_second':{'EW':(q4[0]/16).tolist(),'NS':(q4[1]/16).tolist()},
      'frozen_vector_check':expected is not None,'purpose':'Neural inference only; no light-control or performance simulation'},indent=2))

if __name__=='__main__':main()
