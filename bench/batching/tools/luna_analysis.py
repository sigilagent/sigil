"""Rebuild the 50-item Luna and Sol metrics and figures from archived data, without inference."""
import csv
import json
from collections import defaultdict
from pathlib import Path
from statistics import mean, stdev

from live_analysis_py import classify

TASKS = ("review_sentiment", "field_extract")
KS = ("1", "2", "4", "8", "16", "all")
# Standard USD per million tokens, ordered as uncached input, cached input, output.
PRICES = {
    "chatgpt-plan/gpt-6-luna": (0.10, 0.01, 0.50),
    "chatgpt-plan/gpt-5.6-luna": (0.20, 0.02, 1.20),
    "chatgpt-plan/gpt-6.2-sol": (2.00, 0.10, 10.00),
}


def write_csv(root, name, rows):
    with (root / name).open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


def check_calls(calls, totals, model):
    assert len(calls) == int(totals["calls"])
    for key in ("prompt_tokens", "completion_tokens"):
        assert sum(c[key] for c in calls) == int(totals[key]) > 0
    for c in calls:
        assert c["model"] == model and not c["error"]
        assert c["total_tokens"] == c["prompt_tokens"] + c["completion_tokens"]
        assert 0 <= c["reasoning_tokens"] <= c["completion_tokens"]
        assert 0 <= c["cache_read_tokens"] <= c["prompt_tokens"]
        assert not c["cache_creation_tokens"]  # No write tariff modeled here.


def verify(root, model):
    input_rate, cached_rate, output_rate = PRICES[model]
    runs = json.loads((root / "measurements.json").read_text())
    logs = defaultdict(list)
    for line in (root / "calls.jsonl").read_text().splitlines():
        call = json.loads(line)
        logs[call["cell"]].append(call)
    calibration = json.loads((root / "calibration.json").read_text())
    assert calibration["model"] == model and not calibration["error"]
    check_calls(logs.pop("calibration"), calibration["obs"], model)
    assert logs.keys() == runs.keys()
    with (root / "sweep.csv").open() as f:
        rows = list(csv.DictReader(f))
    assert len(rows) == len(runs) == 60
    assert {(r["program"], r["k"], int(r["run"])) for r in rows} == {
        (p, k, rep) for p in TASKS for k in KS for rep in range(5)}
    fixtures = {p: json.loads((root.parents[1] / "fixtures/data" / (p + ".json")).read_text())
                for p in TASKS}
    metrics = []
    for r in rows:
        p, k, rep = r["program"], r["k"], int(r["run"])
        key = f"{p}_n50_k{k}_r{rep}"
        run, calls = runs[key], logs[key]
        check_calls(calls, r, model)
        assert run["fixture"] == p and run["k"] == k and run["run"] == rep
        assert r["mode"] == run["mode"] == "live" and run["model"] == r["model"] == model
        assert r["tokens_estimated"] == "False" and not run["tokens"]["estimated"]
        assert not run["error"] and not run["worker_errors"] and not run["calls"]["errors"]
        assert run["gold"] == fixtures[p]["gold"] and len(run["outputs"]) == len(run["gold"]) == 50
        marks = [classify(a, b, fixtures[p]["verify"]) in ("bare", "wordy")
                 for a, b in zip(run["outputs"], run["gold"])]
        assert marks == run["correct"] and sum(marks) / 50 == float(r["accuracy"])
        prompt, output = int(r["prompt_tokens"]), int(r["completion_tokens"])
        cached = sum(c["cache_read_tokens"] for c in calls)
        reasoning = sum(c["reasoning_tokens"] for c in calls)
        assert (prompt, output, cached) == tuple(run["tokens"][x] for x in ("prompt", "completion", "cache_read"))
        # Standard USD per million tokens. Reasoning is included in output.
        cost = ((prompt - cached) * input_rate + cached * cached_rate + output * output_rate) / 1e6
        stats = run["batch"]["stats"]
        metrics.append(dict(program=p, k=k, run=rep, calls=len(calls),
                            fallback_calls=int(r["fallback_calls"]), items_rerun=int(r["items_rerun"]),
                            recovered_chunks=stats.get("recovered_chunks", 0),
                            correct=sum(marks), accuracy=sum(marks) / 50,
                            wrong_items_one_based=" ".join(str(i+1) for i, ok in enumerate(marks) if not ok),
                            latency_s=float(r["latency_s"]), input_tokens=prompt, cached_input=cached,
                            output_tokens=output, reasoning_tokens=reasoning, nonreasoning_output=output-reasoning,
                            api_equivalent_usd=round(cost, 8)))
    return metrics


def summarize(metrics):
    summary = []
    for p in TASKS:
        for k in KS:
            group = [r for r in metrics if r["program"] == p and r["k"] == k]
            row = dict(program=p, k=k, runs=len(group), runs_with_fallback=sum(r["fallback_calls"] > 0 for r in group))
            for field in group[0]:
                if field in ("program", "k", "run", "wrong_items_one_based"):
                    continue
                values = [r[field] for r in group]
                row[field + "_mean"] = round(mean(values), 10)
                row[field + "_sd"] = round(stdev(values), 10)
            if k == "1":
                baseline = row
            for field in ("api_equivalent_usd", "latency_s", "input_tokens", "output_tokens"):
                row[field + "_change_pct"] = round(100 * (row[field+"_mean"] / baseline[field+"_mean"] - 1), 2)
            summary.append(row)
    return summary


def plot(root, model, summary):
    input_rate, cached_rate, output_rate = PRICES[model]
    version, family = model.split("/")[1].rsplit("-", 1)
    title_model = f"{version.upper()} {family.title()}"
    import matplotlib.pyplot as plt
    import numpy as np

    plt.rcParams.update({"font.size": 9, "pdf.fonttype": 42})
    fig, axes = plt.subplots(2, 2, figsize=(8, 5.6), sharex=True, sharey="row")
    x = np.arange(len(KS))
    for col, (task, title) in enumerate(zip(TASKS, ("Review sentiment", "Email extraction"))):
        rows = [r for r in summary if r["program"] == task]

        def values(key):
            return np.array([r[key] for r in rows])

        ax, lower = axes[:, col]
        ax.set_title(title, weight="bold", pad=10)
        style = dict(capsize=2, error_kw={"lw": 0.9}, width=0.36)
        ax.bar(x-.19, values("input_tokens_mean")/1000, color="#20647d", label="Input",
               yerr=values("input_tokens_sd")/1000, **style)
        ax.bar(x+.19, values("output_tokens_mean")/1000, color="#bf5425", label="Output",
               yerr=values("output_tokens_sd")/1000, **style)
        # USD x 10^-3, split into input, reasoning and other completion costs.
        bottom = np.zeros(len(rows))
        for label, color, amount in [
            ("Input", "#20647d", input_rate*values("input_tokens_mean") - (input_rate-cached_rate)*values("cached_input_mean")),
            ("Reasoning output", "#bf5425", output_rate*values("reasoning_tokens_mean")),
            ("Other output", "#f3be65", output_rate*values("nonreasoning_output_mean")),
        ]:
            lower.bar(x, amount/1000, bottom=bottom, width=.64, color=color, label=label)
            bottom += amount/1000
        assert np.allclose(bottom, 1000*values("api_equivalent_usd_mean"))
        lower.errorbar(x, bottom, 1000*values("api_equivalent_usd_sd"), fmt="none",
                       color="#19242b", lw=.9, capsize=2)
        lower.set(xticks=x, xticklabels=["1", "2", "4", "8", "16", "50"], xlabel="Batch size (K)")
        for panel in (ax, lower):
            panel.set_axisbelow(True)
            panel.grid(axis="y", color="#e1e6e9")
            panel.spines[["left", "top", "right"]].set_visible(False)
            panel.tick_params(length=0, pad=4, labelbottom=True)
            panel.margins(y=.12)
    axes[0, 0].set_ylabel("Tokens (thousands)")
    axes[1, 0].set_ylabel("API-equivalent USD × 10⁻³")
    for i, y in enumerate((1, .526)):
        fig.legend(*axes[i, 0].get_legend_handles_labels(), loc="upper center", bbox_to_anchor=(.5, y),
                   ncol=3, frameon=False)
    fig.subplots_adjust(top=.86, left=.09, right=.985, bottom=.14, hspace=.53, wspace=.1)
    fig.text(.5, .02, f"{title_model}  ·  Medium effort  ·  50 items  ·  Mean ± 1 sample SD over five runs, including fallbacks",
             ha="center", fontsize=8.5)
    for suffix in ("pdf", "png"):
        fig.savefig(root / ("tokens_and_cost." + suffix), dpi=240)


def analyze(root: Path, model: str):
    metrics = verify(root, model)
    summary = summarize(metrics)
    write_csv(root, "metrics.csv", metrics)
    write_csv(root, "summary.csv", summary)
    plot(root, model, summary)
    return summary
