"""Queue comparison on the independently seeded expanded validation set."""
import os,sys
from pathlib import Path
root=Path(__file__).resolve().parent
os.execv(sys.executable,[sys.executable,'-u',str(root/'screen_queue.py'),
  '--data',str(root/'augmented_data'),'--training',str(root/'augmented_training'),
  '--output',str(root/'queue_screen_augmented')])
