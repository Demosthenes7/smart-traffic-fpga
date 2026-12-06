"""Scientific figures from frozen measured metrics; no controller simulation."""
import json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import numpy as np
R=Path(__file__).resolve().parent/'results/analysis'
syn=json.loads((R/'fresh_synthetic.json').read_text());pub=json.loads((R/'fresh_public.json').read_text())
plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'axes.spines.top':False,'axes.spines.right':False,'svg.fonttype':'none'})
order=['0','3','4','5','8','1'];labels=['Legacy logic','Current native1','MA8 native8','Frozen V3','Strong noNN EMA8','V4 NN warm8']
colors=['#b8bec5','#326b94','#72a4b6','#969caa','#b3a081','#FF0000']
fig,axes=plt.subplots(1,2,figsize=(12.5,5.3),layout='constrained')
for ax,d,title in zip(axes,[syn,pub],['Fresh synthetic:96 independent seeds','Fresh public:2 days /96 reset blocks']):
    a=d['primary']['arms'];base=a['4']['queue_area'];v=[100*a[s]['queue_area']/base for s in order]
    bars=ax.barh(labels,v,color=colors);ax.invert_yaxis();ax.set_xlim(0,138);ax.axvline(100,color='#444',ls='--',lw=.8)
    for bar,s,n in zip(bars,order,v):
        ax.text(2,bar.get_y()+bar.get_height()/2,f"{a[s]['queue_area']:,} vehicle-seconds",va='center',fontsize=8,color='white' if s=='1' else '#17202a')
        ax.text(n+1,bar.get_y()+bar.get_height()/2,f'{n:.2f}%',va='center',fontsize=9)
    ax.set_title(title,loc='left',weight='bold');ax.set_xlabel('Queue area / natural-start MA8 (%)');ax.grid(axis='x',alpha=.15);ax.set_axisbelow(True)
fig.suptitle('Frozen V4: overall queue comparison',weight='bold',fontsize=15)
fig.supxlabel('Independent event-reference measurements. Actual RTL coverage is reported separately. Lower is better.',fontsize=9)
for ext in ['png','svg']:fig.savefig(R/f'queue_comparison.{ext}',dpi=240)
plt.close(fig)

fig,axes=plt.subplots(1,2,figsize=(12,4.5),layout='constrained',gridspec_kw={'width_ratios':[1.65,1]})
for ax,d,title in zip(axes,[syn,pub],['Synthetic families (16 new cases each)','Public dates (48 blocks each)']):
    groups=list(d['groups']);x=np.arange(len(groups))
    for j,(side,label,color) in enumerate([('3','vs current native1','#326b94'),('4','vs MA8 native8','#72a4b6')]):
        values=[d['groups'][g]['comparisons'][side]['queue_area_improvement_percent'] for g in groups]
        bars=ax.bar(x+(j-.5)*.36,values,.34,label=label,color=color)
        for bar,value in zip(bars,values):ax.text(bar.get_x()+bar.get_width()/2,value+(.35 if value>=0 else -.35),f'{value:.1f}',ha='center',va='bottom' if value>=0 else 'top',fontsize=8)
    ax.axhline(0,color='#444',lw=.8);ax.set_xticks(x,[g.replace('_','\n') for g in groups],fontsize=8)
    ax.set_ylabel('Queue-area improvement (%)');ax.set_title(title,loc='left',weight='bold');ax.grid(axis='y',alpha=.15);ax.set_axisbelow(True)
axes[0].legend(fontsize=8,loc='upper right');fig.suptitle('Benefits and adverse groups retained',weight='bold')
fig.supxlabel('Positive reduces queue area; negative increases it. Public blocks are not independent days.',fontsize=9)
for ext in ['png','svg']:fig.savefig(R/f'group_outcomes.{ext}',dpi=240)
plt.close(fig)

fig,ax=plt.subplots(figsize=(8,3.7),layout='constrained')
for i,(s,label) in enumerate([('3','Current native1'),('4','MA8 native8'),('5','Frozen V3'),('8','Strong noNN EMA8')]):
    c=syn['primary']['comparisons'][s];point=c['queue_area_improvement_percent'];lo,hi=c['family_stratified_case_bootstrap_95_percent']
    ax.errorbar(point,i,xerr=[[point-lo],[hi-point]],fmt='o',color='#FF0000',capsize=4)
    ax.text(hi+.15,i,f'{point:.2f}% [{lo:.2f}, {hi:.2f}]',va='center',fontsize=9)
ax.set_yticks(range(4),['Current native1','MA8 native8','Frozen V3','Strong noNN EMA8']);ax.invert_yaxis();ax.axvline(0,color='#444',ls='--',lw=.9)
ax.set_xlim(-2,15);ax.set_xlabel('V4 queue-area improvement (%)');ax.set_title('Fresh synthetic:case-seed uncertainty',loc='left',weight='bold')
ax.grid(axis='x',alpha=.15);fig.supxlabel('95% family-stratified paired bootstrap over96 complete cases; not per-second samples.',fontsize=8)
for ext in ['png','svg']:fig.savefig(R/f'synthetic_uncertainty.{ext}',dpi=240)
plt.close(fig)
print('Saved6 scientific plot files from frozen summaries')
