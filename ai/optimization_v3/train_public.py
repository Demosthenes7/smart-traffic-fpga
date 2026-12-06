"""Predeclared public-demand mixed-data candidates; holdouts excluded."""
import os,sys
from pathlib import Path
root=Path(__file__).resolve().parent
os.execv(sys.executable,[sys.executable,'-u',str(root/'train_v3.py'),
    '--data',str(root/'public_mixed'),'--output',str(root/'public_training'),
    '--architectures','16:32,128:256','--seeds','101,211','--losses','mae,huber',
    '--steps','3000','--qat-steps','500'])
