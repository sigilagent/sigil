"""Create publication figures from the three-model summaries."""
from pathlib import Path
import csv
import numpy as np
import matplotlib as mpl
mpl.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.patches import Rectangle, Patch
from matplotlib.lines import Line2D
from matplotlib.ticker import MaxNLocator

out=Path(__file__).resolve().parent
def read(name):
    with (out.parent/name).open() as f:
        return list(csv.DictReader(f))

models=['GPT-6 Luna','GPT-6.2 Sol','Claude Haiku']
tasks=['Review sentiment','Email extraction']
ks=[1,2,4,8,16,50]
x=np.arange(len(ks))
colors=['#096e85','#704398','#427b3c']
ink='#172d42'
muted='#365162'
grid='#d5dfe4'
blue,orange='#216689','#da712c'
mpl.rcParams.update({'pdf.fonttype':42,'svg.fonttype':'none','font.size':8.5,'text.color':ink,
    'axes.labelcolor':ink,'xtick.color':ink,'ytick.color':ink,'axes.titlecolor':ink,
    'axes.spines.top':False,'axes.spines.right':False,'axes.spines.left':False,
    'axes.spines.bottom':False,'axes.titleweight':'bold','axes.titlesize':9.5,
    'xtick.major.size':0,'ytick.major.size':0,'legend.frameon':False})
data={(r['model'].rstrip('*'),r['task'],int(r['K'])):r for r in read('means.csv')}
options={(r['model'].rstrip('*'),r['task'],r['objective']):r for r in read('choices.csv')}
assert len(data)==36 and len(options)==18
def vec(m,t,col):
    return np.array([float(data[m,t,k][col]) for k in ks])
def save(fig,name):
    for ext in ['pdf','png','svg']:
        fig.savefig(out/(name+'.'+ext),dpi=600,bbox_inches='tight',pad_inches=.04,facecolor='white')
    plt.close(fig)

# Batch sizes and changes relative to each model's own K=1.
fig=plt.figure(figsize=(7.1,2.76))
ax=fig.add_axes([0,0,1,1])
ax.set(xlim=(0,1),ylim=(0,7))
ax.axis('off')
centers=[.463,.649,.867]
for xx,label in zip([.015,.204]+centers,['Model','Task','Fastest','Lowest cost','Lowest cost within\nbaseline time']):
    ax.text(xx,6.52,label,ha='left' if xx<.4 else 'center',va='center',weight='bold')
for i,m in enumerate(models):
    low=4-2*i
    ax.add_patch(Rectangle((0,low),1,2,fc=['#eff5f7','#f9fafb'][i%2]))
    ax.add_patch(Rectangle((0,low),.005,2,fc=colors[i]))
    ax.text(.015,low+1,m,va='center',weight='bold')
    ax.hlines(low+.999,.196,.99,color=grid,lw=.5)
    for j,t in enumerate(tasks):
        y=low+1.5-j
        ax.text(.204,y,['Sentiment','Extraction'][j],va='center')
        for q,(xx,obj) in enumerate(zip(centers,['Fastest','Lowest cost','Lowest cost within baseline time'])):
            r=options[m,t,obj]
            delta=float(r['seconds_delta_pct' if q==0 else 'total_usd_delta_pct'])
            ax.text(xx,y+.158,'K = '+r['K'],va='center',ha='center',weight='bold',fontsize=9)
            label='Baseline' if r['K']=='1' else f'−{abs(delta):.1f}% '+('time' if q==0 else 'cost')
            ax.text(xx,y-.194,label,va='center',ha='center',color=muted,fontsize=7.8)
ax.hlines([0,6],0,1,lw=.7,color=ink)
save(fig,'01_batch_size')

def tidy(ax):
    ax.set_xticks(x,ks)
    ax.set_xlim(-.48,5.48)
    ax.set_axisbelow(True)
    ax.grid(axis='y',lw=.55,color=grid)
    ax.axhline(0,color=muted,lw=.7)
    ax.tick_params(pad=3,labelsize=8)

fig=plt.figure(figsize=(7.1,3.68))
for j,t in enumerate(tasks):
    ax=fig.add_axes([.072+.479*j,.449,.434,.385])
    tidy(ax)
    ax.set_title(t,pad=6)
    for i,m in enumerate(models):
        ax.errorbar(x+(i-1)*.09,vec(m,t,'seconds'),yerr=vec(m,t,'seconds_sd'),
                    color=colors[i],marker='s^D'[i],ms=4,ls=['-','--','-.'][i],
                    lw=1.35,capsize=2,elinewidth=.85,label=m)
    ax.set(ylim=(0,26),yticks=[0,5,10,15,20,25],xlabel='Batch size (K)')
    if not j:
        ax.set_ylabel('Latency (s)')
        fig.legend(*ax.get_legend_handles_labels(),loc='upper center',ncol=3,bbox_to_anchor=(.52,1.018))
ax=fig.add_axes([.005,0,.99,.301])
ax.set(xlim=(0,1),ylim=(0,4.75))
ax.axis('off')
ax.hlines([0,3.12,4.69],0,1,lw=.65,color=muted)
ax.text(.009,3.89,'Model',va='center',weight='bold')
ax.text(.49,4.21,'Sentiment accuracy',ha='center',va='center',weight='bold')
ax.text(.891,3.89,'Extraction accuracy\n(all K)',ha='center',va='center',weight='bold',fontsize=8)
for k,xx in zip(ks,np.linspace(.249,.731,6)):
    ax.text(xx,3.52,f'K = {k}',ha='center',va='center',fontsize=7.7)
for i,m in enumerate(models):
    yy=2.6-i*1.04
    ax.text(.009,yy,m,va='center',color=colors[i],weight='bold')
    for xx,val in zip(np.linspace(.249,.731,6),vec(m,tasks[0],'accuracy_pct')):
        ax.text(xx,yy,f'{val:g}%',ha='center',va='center',weight='bold' if val<100 else 'normal')
    assert (vec(m,tasks[1],'accuracy_pct')==100).all()
    ax.text(.891,yy,'100%',ha='center',va='center')
save(fig,'02_latency_accuracy')

fig=plt.figure(figsize=(7.1,4.9))
handles=[Patch(color=blue,label='Input'),Patch(color=orange,label='Output'),
         Line2D([],[],ls='',marker='D',mfc='white',mec=ink,ms=4,label='Haiku, uncached estimate')]
fig.legend(handles=handles,ncol=3,loc='upper center',bbox_to_anchor=(.55,1.02))
for i,m in enumerate(models):
    bottom=.096+(2-i)*.295
    fig.text(.01,bottom+.105,m,weight='bold',color=colors[i],va='center',fontsize=9)
    for j,t in enumerate(tasks):
        ax=fig.add_axes([.212+.415*j,bottom,.364,.217])
        tidy(ax)
        if not i: ax.set_title(t,pad=6)
        a=vec(m,t,'input_usd')*1000
        b=vec(m,t,'output_usd')*1000
        assert np.allclose(a+b,vec(m,t,'total_usd')*1000)
        ax.bar(x,a,.65,color=blue)
        ax.bar(x,b,.65,bottom=a,color=orange,yerr=vec(m,t,'total_usd_sd')*1000,
               error_kw={'lw':.8,'ecolor':ink,'capsize':1.9})
        if i==2:
            ax.plot(x,vec(m,t,'uncached_usd')*1000,ls='',marker='D',ms=4,mfc='white',mec=ink)
        ax.set_ylim(0,[2.4,34,7.6][i])
        ax.yaxis.set_major_locator(MaxNLocator(nbins=4,steps=[1,2,2.5,5,10]))
        if i==2: ax.set_xlabel('Batch size (K)')
fig.text(.01,.91,'Est. cost per run\n(USD × 10⁻³)',va='center',fontsize=8.2,color=muted)
save(fig,'04_token_cost')
