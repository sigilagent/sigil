"""Run from the repository root with matplotlib. Cost units assume output costs 5x input."""
import csv
import statistics as stats
import subprocess
from pathlib import Path

import matplotlib.pyplot as plt

out = Path(__file__).resolve().parents[1] / 'results' / 'paper'
out.mkdir(exist_ok=True)
runs = {}
# Use the same-day baseline and K=16 supplement as in Riley's plot_revised.py.
for ref, suffix in [('186d085', ''), ('f850743', '-k1-k16')]:
    path = ref + ':bench/batching/results/sweep-live-step7' + suffix + '/sweep.csv'
    for r in csv.DictReader(subprocess.check_output(['git', 'show', path], text=True).splitlines()):
        if r['size'] == '50':
            assert r['mode'] == 'live' and r['tokens_estimated'] == 'False' and not r['error']
            runs[r['program'], r['k'], r['run']] = dict(r, commit=ref)
assert len(runs) == 60
ks = '1 2 4 8 16 all'.split()
fig, axes = plt.subplots(1, 2, figsize=(8, 3.6), sharey=True)
rows = []
for ax, p, title in zip(axes, ['review_sentiment', 'field_extract'], ['Review sentiment', 'Email extraction']):
    groups = []
    for k in ks:
        rs = [r for (a, b, c), r in runs.items() if a == p and b == k]
        assert len(rs) == 5
        d = dict(task=p, K=k, commit=rs[0]['commit'], runs=len(rs))
        for col in ['prompt_tokens', 'prompt_tokens_adjusted', 'completion_tokens', 'accuracy', 'latency_s', 'fallback_calls']:
            vals = [float(r[col]) for r in rs]
            d[col + '_mean'] = stats.mean(vals)
            d[col + '_sd'] = round(stats.stdev(vals), 5)
        for key in ['prompt_tokens', 'prompt_tokens_adjusted']:
            d[key + '_cost_units_5x'] = round(d[key + '_mean'] + 5 * d['completion_tokens_mean'], 3)
        groups.append(d)
        rows.append(d)
    for i, (key, color, label) in enumerate([('prompt_tokens', '#176181', 'Input (including overhead)'),
                                             ('completion_tokens', '#bb531f', 'Output')]):
        ax.bar([j + (i - .5) * .39 for j in range(6)], [d[key + '_mean'] / 1000 for d in groups],
               width=.37, color=color, label=label, yerr=[d[key + '_sd'] / 1000 for d in groups],
               error_kw=dict(lw=.8, capsize=1.8))
    ax.set(xticks=range(6), xticklabels=ks, xlabel='Batch size (K)', title=title, ylim=(0, 47))
    ax.spines[['top', 'right', 'left']].set_visible(False)
    ax.set_axisbelow(True)
    ax.grid(axis='y', color='#e0e5ea')
    ax.tick_params(length=0, pad=5)
axes[0].set_ylabel('Tokens per 50 items (thousands)')
fig.legend(*axes[0].get_legend_handles_labels(), loc='upper center', frameon=False, ncol=2)
fig.text(.5, .025, 'Mean ± 1 sample SD across five runs per setting.  All = 50 items in one call.', ha='center', fontsize=9)
fig.subplots_adjust(left=.09, right=.99, bottom=.24, top=.79, wspace=.09)
for ext in ('pdf', 'png'):
    fig.savefig(out / ('tokens.' + ext), dpi=250)
with (out / 'results.csv').open('w', newline='') as f:
    writer = csv.DictWriter(f, fieldnames=rows[0])
    writer.writeheader()
    writer.writerows(rows)
