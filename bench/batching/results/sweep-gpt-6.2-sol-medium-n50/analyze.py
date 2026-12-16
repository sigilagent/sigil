"""Verify the Sol and Luna archives and rebuild their comparison offline."""
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
OLDER = HERE.parent / "sweep-gpt-5.6-luna-medium-n50"
PREVIOUS = HERE.parent / "sweep-gpt-6-luna-medium-n50"
sys.path.insert(0, str(HERE.parents[1] / "tools"))
from luna_analysis import TASKS, KS, analyze, summarize, verify, write_csv


def error_table():
    errors = []
    for label, folder in [("GPT-5.6 Luna", OLDER), ("GPT-6 Luna", PREVIOUS), ("GPT-6.2 Sol", HERE)]:
        runs = json.loads((folder / "measurements.json").read_text())
        for run in runs.values():
            for index, ok in enumerate(run["correct"]):
                if not ok:
                    errors.append(dict(model=label, task=run["fixture"], k=run["k"], run=run["run"],
                                       item_one_based=index+1, gold=run["gold"][index],
                                       predicted=run["outputs"][index]))
    if errors:
        write_csv(HERE, "errors.csv", errors)


def compare(older, newer, sol):
    import matplotlib.pyplot as plt
    import numpy as np
    from matplotlib.ticker import MaxNLocator

    models = [("GPT-5.6 Luna", older, "#b54922", "o"), ("GPT-6 Luna", newer, "#13627a", "s"),
              ("GPT-6.2 Sol", sol, "#7251a3", "^")]
    comparison = []
    for label, rows, _, _ in models:
        for row in rows:
            comparison.append({"model": label, **row})
    write_csv(HERE, "comparison.csv", comparison)

    fig, axes = plt.subplots(3, 2, figsize=(8, 7.4), sharex=True, sharey="row")
    x = np.arange(len(KS))
    measures = [("accuracy", "Accuracy (%)", 100),
                ("latency_s", "Time (seconds)", 1),
                ("api_equivalent_usd", "Cost (% of K=1)", 100)]
    for col, (task, title) in enumerate(zip(TASKS, ("Review sentiment", "Email extraction"))):
        axes[0, col].set_title(title, weight="bold", pad=9)
        for ax, (field, ylabel, scale) in zip(axes[:, col], measures):
            for idx, (label, rows, color, marker) in enumerate(models):
                group = [r for r in rows if r["program"] == task]
                assert [r["k"] for r in group] == list(KS)
                # Divide each cost and its SD by that model's mean unbatched cost.
                factor = scale / group[0][field+"_mean"] if field == "api_equivalent_usd" else scale
                ax.errorbar(x + (idx-1)*.10, [factor*r[field+"_mean"] for r in group],
                            yerr=[factor*r[field+"_sd"] for r in group], label=label, color=color,
                            capsize=2.5, elinewidth=.9, lw=1.4, marker=marker, markersize=4.5,
                            linestyle=("-", "--", "-.")[idx])
            if col == 0:
                ax.set_ylabel(ylabel)
            ax.yaxis.set_major_locator(MaxNLocator(nbins=5))
            ax.set_axisbelow(True)
            ax.spines[["left", "right", "top"]].set_visible(False)
            ax.grid(axis="y", color="#e0e6e8")
            ax.tick_params(length=0, pad=4, labelsize=9, labelbottom=True)
            ax.margins(y=.13, x=.065)
        axes[-1, col].set(xticks=x, xticklabels=["1", "2", "4", "8", "16", "50"], xlabel="Batch size (K)")
    for ax in axes[-1]:
        ax.axhline(100, color="#555555", lw=.75, ls=":", zorder=1)
    for ax in axes[1:, 0]:
        ax.set_ylim(bottom=0)
    fig.legend(*axes[0, 0].get_legend_handles_labels(), loc="upper center", ncol=3, frameon=False)
    fig.subplots_adjust(left=.11, right=.98, top=.9, bottom=.11, hspace=.28, wspace=.10)
    fig.text(.5, .018, "Medium reasoning effort  ·  50 items  ·  Mean ± 1 sample SD over five runs per setting, including fallbacks",
             ha="center", fontsize=8.5)
    for suffix in ("pdf", "png"):
        fig.savefig(HERE / ("comparison." + suffix), dpi=240)


if __name__ == "__main__":
    for folder in (OLDER, PREVIOUS):
        assert (HERE / "provenance.txt").read_text().splitlines()[1:] == (
            folder / "provenance.txt").read_text().splitlines()[1:]
    sol = analyze(HERE, "chatgpt-plan/gpt-6.2-sol")
    older = summarize(verify(OLDER, "chatgpt-plan/gpt-5.6-luna"))
    newer = summarize(verify(PREVIOUS, "chatgpt-plan/gpt-6-luna"))
    compare(older, newer, sol)
    error_table()
