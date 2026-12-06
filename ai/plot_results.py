"""Figures derived from retained training results, never software screenshots."""
import json
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
ROOT=Path(__file__).resolve().parent
r=json.loads((ROOT/'results/training_results.json').read_text())
plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'axes.spines.top':False,'axes.spines.right':False,'savefig.dpi':180})
names=['persistence','moving_average_8','linear_ridge','mlp_float','mlp_fixed_q4']
labels=['Last value','Mean of last 8 s','Linear ridge','Float MLP','12-bit MLP (Q4 out)']
fig,ax=plt.subplots(figsize=(8.5,4.5),layout='constrained')
x=np.arange(len(names));values=[r['test_metrics'][n]['mae'] for n in names]
bars=ax.bar(x,values,color=['#aab4c0']*3+['#4e79a7','#138a70'])
for b,v in zip(bars,values):ax.text(b.get_x()+b.get_width()/2,v+.007,f'{v:.4f}',ha='center')
ax.set_xticks(x,labels,rotation=12);ax.set_ylabel('MAE (vehicles/s)');ax.set_ylim(0,max(values)*1.2)
ax.set_title('Held-out synthetic trajectories: future 8-second mean arrival rate')
fig.savefig(ROOT/'results/prediction_accuracy.png');plt.close(fig)

d=np.load(ROOT/'results/test_predictions.npz')
fig,axes=plt.subplots(2,1,figsize=(10,6),layout='constrained',sharex=True)
for ax,group,title in zip(axes,[3,4],['Periodic traffic (fixed test group 3)','Platoon traffic (fixed test group 4)']):
    mask=np.flatnonzero(d['group']==group)[:160]
    for key,label,c,ls in [('target','Future 8 s mean','#222222','-'),('moving_average_8','8 s moving average','#aab4c0','--'),('mlp_fixed_q4','12-bit MLP','#138a70','-')]:
        ax.plot(np.arange(len(mask)),d[key][mask],label=label,color=c,ls=ls,lw=1.6)
    ax.set_title(title);ax.set_ylabel('vehicles/s');ax.grid(alpha=.2)
fig.legend(*axes[0].get_legend_handles_labels(),loc='outside lower center',ncol=3,fontsize=9)
axes[-1].set_xlabel('Window index within an independent held-out trajectory')
fig.savefig(ROOT/'results/prediction_examples.png');plt.close(fig)

fig,ax=plt.subplots(figsize=(6.5,4),layout='constrained')
vals=[q['validation_q4']['mae'] for q in r['quantization_validation']]
bars=ax.bar(['8 bit / Q4','10 bit / Q6','12 bit / Q8'],vals,color=['#aab4c0','#4e79a7','#138a70'])
for b,v in zip(bars,vals):ax.text(b.get_x()+b.get_width()/2,v+.006,f'{v:.4f}',ha='center')
ax.set_ylim(0,max(vals)*1.2);ax.set_ylabel('Validation MAE (vehicles/s)');ax.set_title('Parameter and activation quantization ablation')
fig.savefig(ROOT/'results/quantization_accuracy.png');plt.close(fig)
print('PREDICTION_FIGURES_CREATED')
