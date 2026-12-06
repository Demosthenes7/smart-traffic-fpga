"""Run the predefined training coverage expansion and second predictor sweep."""
import os,sys
from pathlib import Path
from build_augmented_data import build
root=Path(__file__).resolve().parent
build('train',64,910010000,'optimization_train')
build('validation',16,920010000,'policy_validation')
os.execv(sys.executable,[sys.executable,'-u',str(root/'train_queue_predictor.py'),
  '--data',str(root/'augmented_data'),'--output',str(root/'augmented_training'),
  '--architectures','128:256,256:256','--seeds','307,619','--losses','mse,asym15,segment',
  '--public-fraction','0.5','--steps','3000'])
