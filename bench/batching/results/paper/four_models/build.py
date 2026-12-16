"""Recreate the 50-item, four-model comparison. Requires matplotlib and numpy."""
from pathlib import Path
import csv
from statistics import mean, stdev
import numpy as np
import matplotlib.pyplot as plt
from matplotlib.backends.backend_pdf import PdfPages
from matplotlib.patches import Patch, Rectangle
from matplotlib.lines import Line2D
from matplotlib.ticker import MaxNLocator

OUT = Path(__file__).resolve().parent
ROOT = OUT.parents[1]
TASKS = ['review_sentiment','field_extract']
LABELS = ['Review sentiment','Email extraction']
MODELS = ['GPT-5.6 Luna','GPT-6 Luna','GPT-6.2 Sol','Claude Haiku*']
KS = [1,2,4,8,16,50]
# USD per million tokens, ordinary input / cache read / output.
RATES = [(.2,.02,1.2),(.1,.01,.5),(2,.1,10),(.1,.01,.5)]
def read(path):
    with path.open() as f:
        return list(csv.DictReader(f))

def save(name, rows):
    with (OUT/name).open('w',newline='') as f:
        w=csv.DictWriter(f,fieldnames=list(rows[0]),lineterminator='\n')
        w.writeheader()
        for row in rows:
            w.writerow({k:round(v,11) if isinstance(v,float) else v for k,v in row.items()})

def load():
    runs={}
    for m,slug in enumerate(['gpt-5.6-luna','gpt-6-luna','gpt-6.2-sol','haiku']):
        if m==3:
            # Replace Step 7's previous K=1 with the baseline used in the paper.
            files=[(ROOT/'sweep-live-step7/sweep.csv',{2,4,8,50},677),
                   (OUT/'haiku_supplement.csv',{1,16},684)]
        else:
            files=[(ROOT/f'sweep-{slug}-medium-n50/metrics.csv',set(KS),None)]
        for path,selected,prefix in files:
            for r in read(path):
                k=int(r['k'] if r['k']!='all' else 50)
                if int(r.get('size',50))!=50 or k not in selected:
                    continue
                p=TASKS.index(r['program'])
                rep=int(r['run'])
                n=int(r['calls'])
                a,b,c=RATES[m]
                if m==3:
                    assert r['mode']=='live' and r['tokens_estimated']=='False' and not r['error'] and r['model']=='claude-cc/haiku'
                    i,o=int(r['prompt_tokens']),int(r['completion_tokens'])
                    assert i-int(r['prompt_tokens_adjusted'])==(prefix+2)*n
                    cache=prefix*n
                else:
                    i,o,cache=[int(r[x]) for x in ('input_tokens','output_tokens','cached_input')]
                assert 0<=cache<=i
                ic=((i-cache)*a+cache*b)/1e6
                oc=o*c/1e6
                if m!=3:
                    assert abs(ic+oc-float(r['api_equivalent_usd']))<1e-9
                key=m,p,k,rep
                assert key not in runs
                runs[key]=dict(model=MODELS[m],task=LABELS[p],K=k,run=rep,
                    source=str(path.relative_to(ROOT)),cache_basis='prefix scenario' if m==3 else 'reported',
                    seconds=float(r['latency_s']),accuracy_pct=100*float(r['accuracy']),
                    calls=n,fallback_calls=int(r['fallback_calls']),input_tokens=i,output_tokens=o,
                    cached_input=cache,input_usd=ic,output_usd=oc,total_usd=ic+oc,
                    uncached_usd=(i*a+o*c)/1e6)
    assert len(runs)==240
    save('runs.csv',[runs[key] for key in sorted(runs)])
    return runs

def aggregate(runs):
    data={}
    choices=[]
    alternatives=[]
    for m in range(4):
        for p in range(2):
            for k in KS:
                group=[runs[m,p,k,j] for j in range(5)]
                d={key:group[0][key] for key in ('model','task','K','cache_basis')}
                for key in list(group[0])[6:]:
                    vals=[row[key] for row in group]
                    d[key]=mean(vals)
                    d[key+'_sd']=stdev(vals)
                d['output_cost_share_pct']=100*d['output_usd']/d['total_usd']
                if k==1:
                    base=d
                for key in ('total_usd','seconds','input_tokens','output_tokens','uncached_usd'):
                    d[key+'_delta_pct']=100*(d[key]/base[key]-1)
                d['accuracy_delta_pp']=d['accuracy_pct']-base['accuracy_pct']
                data[m,p,k]=d
            group=[data[m,p,k] for k in KS]
            eligible=[d for d in group if d['accuracy_delta_pp']>=-1e-9]
            within=[d for d in eligible if d['seconds']<=base['seconds']]
            for criterion,subset,key in [('Fastest',eligible,'seconds'),('Lowest cost',eligible,'total_usd'),
                                         ('Lowest cost within baseline time',within,'total_usd')]:
                d=min(subset,key=lambda row:row[key])
                choices.append(dict(objective=criterion,**{key:d[key] for key in
                    ('model','task','K','seconds','seconds_delta_pct','accuracy_pct','total_usd','total_usd_delta_pct')}))
            if m==3:
                for scenario,rate in [('all input uncached',1),('calibrated prefix as reads',None),
                                      ('all input at cache read rate',.1)]:
                    def price(d):
                        return d['total_usd'] if rate is None else (d['input_tokens']*rate*.1+d['output_tokens']*.5)/1e6
                    for d in group:
                        alternatives.append(dict(task=LABELS[p],scenario=scenario,K=d['K'],
                            haiku55_usd=price(d),haiku45_usd=price(d)*10,
                            change_pct=100*(price(d)/price(base)-1)))
    save('means.csv',list(data.values()))
    save('choices.csv',choices)
    save('haiku_sensitivity.csv',alternatives)
    return data

D=aggregate(load())
INK='#172d42'
GRAY='#465e71'
GRID='#dce4e9'
TEAL='#006963'
RUST='#ae4229'
INP='#216689'
OUTP='#da712c'
COLORS=['#af5123','#096e85','#704398','#427b3c']
plt.rcParams.update({'pdf.fonttype':42,'font.size':9,'text.color':INK,'axes.labelcolor':GRAY,
                     'xtick.color':GRAY,'ytick.color':GRAY,'axes.titleweight':'bold',
                     'axes.titlecolor':INK,'axes.spines.top':False,'axes.spines.right':False,
                     'axes.spines.bottom':False,'axes.spines.left':False})
X=np.arange(6)
def vec(m,p,key):
    return np.array([D[m,p,k][key] for k in KS])

def page(idx,title,sub):
    f=plt.figure(figsize=(9,8.65))
    f.text(.055,.955,'SIGIL    /    BATCHING STUDY',color=TEAL,fontsize=9,weight='bold')
    f.text(.945,.955,f'50 ITEMS     /     5 REPETITIONS         {idx:02d}',ha='right',color=GRAY,fontsize=8)
    f.text(.055,.904,title,fontsize=19,weight='bold')
    f.text(.055,.866,sub,fontsize=10,color=GRAY)
    return f

def finish(f,name,notes):
    f.add_artist(Line2D([.055,.945],[.087,.087],transform=f.transFigure,color=GRID))
    for j,line in enumerate(notes):
        f.text(.055,.061-j*.021,line,fontsize=8.15,color=GRAY)
    pdf.savefig(f)
    f.savefig(OUT/(name+'.pdf'))
    f.savefig(OUT/(name+'.png'),dpi=210)
    plt.close(f)

def tidy(ax):
    ax.set_axisbelow(True)
    ax.grid(axis='y',color=GRID,lw=.7)
    ax.tick_params(length=0,pad=4,labelsize=8.5)
    ax.set_xticks(X,KS)
    ax.set_xlim(-.55,5.55)

def heat(f,x0,y0,w,h,get,limits,fmt,labels,diverging=True):
    ax=f.add_axes([x0,y0,w,h])
    ax.set(xlim=(0,6),ylim=(8,0))
    ax.axis('off')
    for j,k in enumerate(KS):
        ax.text(j+.5,-.27,str(k),ha='center',fontsize=9,weight='bold')
    from matplotlib.colors import to_rgb
    for row in range(8):
        m,p=divmod(row,2)
        if labels:
            ax.text(-.17,row+.53,MODELS[m] if not p else '',ha='right',va='center',weight='bold',fontsize=9)
            ax.text(-.17,row+.83 if not p else row+.53,'Sentiment' if not p else 'Extraction',ha='right',va='center',fontsize=8,color=GRAY)
        for j,k in enumerate(KS):
            v=get(D[m,p,k])
            strength=min(1,abs(v)/limits)
            rgb=np.array(to_rgb(TEAL if (v<0 or not diverging) else RUST))
            bg=1-(1-rgb)*(.055+.945*strength**.7)
            ax.add_patch(Rectangle((j+.012,row+.028),.976,.944,fc=bg))
            ax.text(j+.5,row+.52,fmt(v,j),va='center',ha='center',fontsize=8.3,
                    weight='bold' if strength>.4 else 'normal',color='white' if bg.mean()<.52 else INK)

def overview():
    f=page(1,'Which batch size fits the objective?',
           'Each choice preserves or improves mean accuracy relative to the unbatched run (K = 1).')
    ax=f.add_axes([.055,.335,.89,.47])
    ax.axis('off')
    xs=[.012,.225,.495,.69,.89]
    for x,label in zip(xs,['MODEL','TASK','FASTEST','LOWEST COST','COST + TIME¹']):
        ax.text(x,1.015,label,ha='left' if x<.4 else 'center',weight='bold',color=GRAY,fontsize=8)
    for m in range(4):
        ax.add_patch(Rectangle((0,.75-.25*m),1,.247,fc='#f0f5f6' if m%2==0 else '#fafbfc'))
        ax.add_patch(Rectangle((0,.75-.25*m),.005,.247,fc=COLORS[m]))
        for p in range(2):
            y=.934-(2*m+p)*.125
            if not p: ax.text(xs[0]+.008,y,MODELS[m],va='center',weight='bold',fontsize=10)
            ax.text(xs[1],y,['Sentiment','Extraction'][p],va='center',fontsize=9.5)
            choices=[D[m,p,k] for k in KS if D[m,p,k]['accuracy_delta_pp']>=0]
            for j,(key,opts) in enumerate([('seconds',choices),('total_usd',choices),
                                  ('total_usd',[d for d in choices if d['seconds_delta_pct']<=0])]):
                d=min(opts,key=lambda z:z[key])
                ax.text(xs[j+2],y+.018,'K = '+str(d['K']),ha='center',weight='bold',fontsize=11)
                v=d[key+'_delta_pct']
                ax.text(xs[j+2],y-.032,'Baseline' if d['K']==1 else f'{v:+.1f}% '+('time' if j==0 else 'cost'),
                        ha='center',color=TEAL if v<0 else GRAY,fontsize=8.7)
    f.text(.055,.295,'¹ Lowest estimated cost among settings no slower than the mean K = 1 time for that model and task.',fontsize=8.7,color=GRAY)
    f.text(.055,.234,'K = 8 lowered both time and cost for all six OpenAI comparisons',weight='bold',fontsize=12)
    f.text(.055,.201,'The smallest time improvement was 2.9% for Sol extraction. Its timing varied widely across runs.',fontsize=9.5)
    f.text(.055,.155,'K = 50 minimized mean cost in the reference scenario, but took longer than K = 1 in all eight cases.',fontsize=9.5)
    finish(f,'01_choices',['Changes compare five-run means. These choices apply to the tested batch sizes and the same 50 examples per task.',
      '* Haiku is a scenario using 5.5 prices and a calibrated cache prefix. Its actual version and per-run cache mix are unknown.',
      'Cost means API-equivalent token charges. The experiments used subscriptions. See page 5 for the pricing assumptions.'])

def performance():
    f=page(2,'Latency and accuracy by model','Sol and GPT-5.6 Luna were fastest at K = 4 on both tasks. GPT-6 Luna was fastest at K = 8.')
    for j,m in enumerate(MODELS):
        x=.093+j*.221
        f.add_artist(Line2D([x,x+.032],[.816]*2,transform=f.transFigure,color=COLORS[j],marker='os^D'[j],ms=4))
        f.text(x+.045,.81,m,fontsize=9)
    for p in range(2):
        ax=f.add_axes([.085+.465*p,.485,.394,.26])
        tidy(ax)
        ax.set_title(LABELS[p],fontsize=11,pad=10)
        if not p: ax.set_ylabel('Seconds per 50 items')
        for m in range(4):
            ax.errorbar(X+(m-1.5)*.084,vec(m,p,'seconds'),yerr=vec(m,p,'seconds_sd'),
                        color=COLORS[m],marker='os^D'[m],lw=1.45,ms=4,elinewidth=.8,capsize=1.7,
                        linestyle=['-','--','-.',':'][m])
        ax.set_ylim(0,26)
        ax.set_xlabel('Batch size (K)')
    f.text(.055,.382,'Accuracy by batch size',weight='bold',fontsize=12)
    f.text(.055,.353,'Only sentiment had errors. At K ≥ 4 all four models scored 250/250 per task, including any retries.',fontsize=9.5)
    ax=f.add_axes([.055,.115,.89,.207]); ax.set_ylim(0,1)
    ax.axis('off')
    for i,label in enumerate(['Review sentiment']+[f'K = {k}' for k in KS]+['Extraction, all K']):
        x=[.01,.26,.35,.44,.53,.62,.71,.885][i]
        ax.text(x,.92,label,weight='bold',ha='left' if not i else 'center',fontsize=8.6,color=GRAY)
        for m in range(4):
            y=.738-.21*m
            if not i:
                ax.text(x,y,MODELS[m],weight='bold',color=COLORS[m],va='center')
                ax.axhline(y+.102,color=GRID,lw=.8)
            else:
                a=D[m,0,KS[i-1]]['accuracy_pct'] if i<=6 else mean(vec(m,1,'accuracy_pct'))
                ax.text(x,y,f'{a:g}%',ha='center',va='center',color=RUST if a<100 else INK,weight='bold' if a<100 else 'normal')
    finish(f,'02_performance',['Lines show means ± one sample SD across five runs. Latency includes fallback work. K = 50 sends one initial batch.',
        'The two tasks reuse 100 distinct inputs. Repeating each setting measures run variation on those same examples.',
        '* Claude Code used the Haiku alias. The OpenAI models used medium effort. Timing includes provider differences.'])

def breakdown(cost=False):
    f=page(4 if cost else 3,'What do input and output tokens cost?' if cost else 'How many tokens go in and come out?',
        'At K = 4, Sol saved input tokens on both tasks, but the extra output cost more than those savings.' if cost else
        'Haiku’s input count includes the Claude Code preamble. Compare bar heights within each model row.')
    handles=[Patch(color=INP,label='Input'),Patch(color=OUTP,label='Output')]
    if cost: handles.append(Line2D([],[],ls='',marker='D',mfc='white',mec=INK,label='Haiku if all input is uncached',ms=5))
    f.legend(handles=handles,loc='upper center',ncol=3,bbox_to_anchor=(.5,.848),frameon=False,fontsize=9)
    for p,label in enumerate(LABELS):
        f.text(.35+.405*p,.773,label,weight='bold',ha='center',fontsize=11)
    for m,model in enumerate(MODELS):
        y=.625-.165*m
        f.text(.035,y+.077,model,weight='bold',fontsize=9.3,color=COLORS[m])
        f.text(.035,y+.05,'USD × 10⁻³' if cost else 'Tokens (k)',fontsize=8.4,color=GRAY)
        pair=[]
        for p in range(2):
            ax=f.add_axes([.186+.402*p,y,.35,.125])
            pair.append(ax)
            tidy(ax)
            kw=dict(elinewidth=.8,ecolor=INK,capsize=1.65)
            if cost:
                ax.bar(X,vec(m,p,'input_usd')*1000,.65,color=INP)
                ax.bar(X,vec(m,p,'output_usd')*1000,.65,bottom=vec(m,p,'input_usd')*1000,
                       color=OUTP,yerr=vec(m,p,'total_usd_sd')*1000,error_kw=kw)
                if m==3:
                    ax.plot(X,vec(m,p,'uncached_usd')*1000,ls='',marker='D',ms=4,mfc='white',mec=INK)
            else:
                for j,key in enumerate(['input_tokens','output_tokens']):
                    ax.bar(X+(j-.5)*.38,vec(m,p,key)/1000,.365,color=[INP,OUTP][j],
                           yerr=vec(m,p,key+'_sd')/1000,error_kw=kw)
            ax.yaxis.set_major_locator(MaxNLocator(nbins=3,steps=[1,2,2.5,5,10]))
        top=max(ax.get_ylim()[1] for ax in pair)
        for ax in pair: ax.set_ylim(0,top*1.04)
    f.text(.56,.097,'Batch size (K)',ha='center',fontsize=8.5)
    if cost:
        finish(f,'04_cost',['Mean API-equivalent cost per 50 items, in thousandths of a dollar. Whiskers show one sample SD of total cost.',
            'Scale varies by model. Output includes reasoning once. Input includes cache reads where reported.',
            '* Haiku uses 5.5 rates with a calibrated prefix. Diamonds show an alternative at the same rates with no cache discount.'])
    else:
        finish(f,'03_tokens',['Means ± one sample SD per 50 items. Both tasks share a scale within each row. Input includes cached tokens.',
           'Prompt structure, provider overhead and tokenization differ. Output includes any reasoning counted by the provider.',
           '* Haiku used Claude Code and a calibration of 679 or 686 prompt tokens per call, depending on the source sweep.'])

def changes():
    f=page(5,'Where does batching save time and money?',
           'Each cell shows the percentage change from K = 1. Teal means lower, rust means higher.')
    for j,(label,key) in enumerate([('Mean time','seconds_delta_pct'),('Estimated token cost','total_usd_delta_pct')]):
        x=.203+j*.38
        f.text(x+.175,.786,label,ha='center',weight='bold',fontsize=11)
        heat(f,x,.405,.354,.346,lambda d:d[key],110,lambda v,i:'—' if not i else f'{v:+.1f}%' if abs(v)<1 else f'{v:+.0f}%',j==0)
    f.text(.055,.365,'Columns show batch size (K). Color intensity saturates at 110%. Changes below 1% retain one decimal.',fontsize=8.5,color=GRAY)
    f.text(.055,.309,'Reference rates per million tokens',fontsize=12,weight='bold')
    for x,h in zip([.055,.32,.47,.635,.765],['MODEL','INPUT','CACHED INPUT','OUTPUT','OUTPUT / INPUT']):
        f.text(x,.27,h,color=GRAY,weight='bold',fontsize=8)
    for m,model in enumerate(MODELS):
        a,b,c=RATES[m]
        for x,s in zip([.055,.32,.47,.635,.765],[model,f'${a:.2f}',f'${b:.2f}',f'${c:.2f}',f'{c/a:.0f}×']):
            f.text(x,.232-.035*m,s,fontsize=9.5)
    finish(f,'05_changes',['Standard list prices in USD. Each run includes retries. Cached input is a subset of input. No separate OpenAI writes were logged.',
          '* Haiku 5.5 scenario uses 677 or 684 cached prefix tokens per call, all other input at the regular rate. Haiku 4.5 costs 10×',
          'as much at the same cache mix. Relative changes are identical. See haiku_sensitivity.csv for other cache scenarios.'])

if __name__=='__main__':
    with PdfPages(OUT/'batching_results.pdf',metadata={'Title':'Batch size, accuracy, latency and token costs'}) as pdf:
        overview()
        performance()
        breakdown()
        breakdown(True)
        changes()
