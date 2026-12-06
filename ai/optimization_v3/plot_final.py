"""Plot frozen event-reference measurements without rerunning or selecting models."""
import json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt

ROOT=Path(__file__).resolve().parent
OUT=ROOT/'results/final_reference'
synt=json.loads((OUT/'synthetic_summary.json').read_text(encoding='utf-8'))
public=json.loads((OUT/'public_summary.json').read_text(encoding='utf-8'))
order=['0','4','2','3','1']
labels=['Legacy logic','Frozen V2','MPC + current','MPC + MA8','V3 MLP + MPC']
colors=['#8c949e','#c2c8ce','#326b94','#72a4b6','#FF0000']
plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'axes.spines.top':False,
    'axes.spines.right':False,'svg.fonttype':'none','savefig.facecolor':'white'})
fig,axes=plt.subplots(1,2,figsize=(12,5),layout='constrained')
for ax,scope,title in zip(axes,[synt['main'],public['all_external']],
                         ['Synthetic main holdout (48 cases)','Public-demand holdout (60 blocks)']):
    areas=[scope['arms'][i]['queue_area'] for i in order]
    base=scope['arms']['0']['queue_area']
    ratios=[100*a/base for a in areas]
    bars=ax.barh(labels,ratios,color=colors,height=.65)
    ax.invert_yaxis();ax.set_xlim(0,114)
    ax.axvline(100,color='#343a40',lw=1,ls='--',zorder=0)
    ax.set_xlabel('Queue area / legacy logic (%)');ax.set_title(title,loc='left',weight='bold')
    ax.grid(axis='x',alpha=.15);ax.set_axisbelow(True)
    for bar,area,ratio in zip(bars,areas,ratios):
        ax.text(ratio+1,bar.get_y()+bar.get_height()/2,f'{ratio:.2f}%',va='center',fontsize=9)
        ax.text(2,bar.get_y()+bar.get_height()/2,f'{area:,} vehicle-seconds',va='center',fontsize=8,
                color='white' if bar.get_facecolor()==bars[-1].get_facecolor() else '#17202a')
fig.suptitle('Frozen five-arm control comparison',fontsize=15,weight='bold')
fig.supxlabel('Evidence: independent event-reference; not a full RTL run or board measurement.\n'
              'Lower is better. Synthetic stress cases are reported separately.',fontsize=9)
for ext in ['png','svg']:
    fig.savefig(OUT/f'queue_area_comparison.{ext}',dpi=240)
plt.close(fig)
print('Saved queue_area_comparison.png and .svg from frozen summaries')
