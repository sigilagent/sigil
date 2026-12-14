"""Summarize a sweep CSV: per (program, size, K) means, and the K where accuracy falls.

    jac run --no-serve bench/batching/tools/summarize.jac -- bench/batching/results/sweep-dry/sweep.csv

Writes summary.md and summary.json next to the CSV and prints the markdown.

Where accuracy starts to fall, per (program, size): the smallest K > 1 whose MEAN
pass rate over its runs is below the LOWEST pass rate of any K = 1 run. Using the
baseline's minimum, not its mean, keeps ordinary run-to-run variation at K = 1
from being reported as a batching effect: a K only "falls" when it does worse on
average than the baseline ever did. With one baseline run the minimum is that run.
Per program, the reported K is the smallest one that falls at any size.
"""

import os;
import csv;
import sys;
import json;

# K labels in increasing batch size: numbers ascending, then "all".
def k_order(k: str) -> int {
    s = str(k).strip().lower();
    if s == "all" { return 1000000000; }
    return int(s) if s.isdigit() else 999999999;
}

def _size_key(s: str) -> int {
    return int(s);
}

def _f(v: any) -> float {
    try { return float(v); } except Exception { return 0.0; }
}

def load_rows(path: str) -> list[dict[str, any]] {
    with open(path, newline="", encoding="utf-8") as fh { return [dict(r) for r in csv.DictReader(fh)]; }
}

# {program: {size: {k: {runs, acc_mean, acc_min, acc_max, calls, prompt, completion, latency, fallback_rate, items_rerun}}}}
def aggregate(rows: list[dict[str, any]]) -> dict[str, any] {
    groups: dict[str, any] = {};
    for r in rows {
        p = str(r["program"]);
        n = str(r["size"]);
        k = str(r["k"]);
        if p not in groups { groups[p] = {}; }
        if n not in groups[p] { groups[p][n] = {}; }
        if k not in groups[p][n] { groups[p][n][k] = []; }
        groups[p][n][k].append(r);
    }
    out: dict[str, any] = {};
    for (p, by_n) in groups.items() {
        out[p] = {};
        for (n, by_k) in by_n.items() {
            out[p][n] = {};
            for (k, rs) in by_k.items() {
                accs = [_f(x["accuracy"]) for x in rs if str(x.get("accuracy", "")) != ""];
                m = len(rs);
                out[p][n][k] = {
                    "runs": m,
                    "acc_mean": (sum(accs) / len(accs)) if accs else None,
                    "acc_min": min(accs) if accs else None,
                    "acc_max": max(accs) if accs else None,
                    "calls": sum([_f(x["calls"]) for x in rs]) / m,
                    "prompt": sum([_f(x["prompt_tokens"]) for x in rs]) / m,
                    "completion": sum([_f(x["completion_tokens"]) for x in rs]) / m,
                    "latency": sum([_f(x["latency_s"]) for x in rs]) / m,
                    "fallback_rate": sum([_f(x["fallback_rate"]) for x in rs]) / m,
                    "items_rerun": sum([_f(x["items_rerun"]) for x in rs]) / m,
                    "estimated": any([str(x.get("tokens_estimated")) == "True" for x in rs])
                };
            }
        }
    }
    return out;
}

# The K where accuracy starts to fall for one (program, size): {k, threshold, why}.
# k is "" when no K falls (or there is no K = 1 baseline / no accuracy to compare).
def fall_k(by_k: dict[str, any]) -> dict[str, any] {
    base = by_k.get("1");
    if (not base) or (base.get("acc_min") is None) {
        return {"k": "", "threshold": None, "why": "no K = 1 baseline with an accuracy"};
    }
    thr = float(base["acc_min"]);
    for k in sorted([x for x in by_k.keys() if x != "1"], key=k_order) {
        m = by_k[k].get("acc_mean");
        if (m is not None) and (float(m) < thr - 1e-9) {
            return {"k": k, "threshold": thr,
                    "why": "mean pass rate " + str(round(float(m), 4)) + " at K=" + k + " < lowest K=1 run " + str(round(thr, 4))};
        }
    }
    return {"k": "", "threshold": thr, "why": "no K falls below the lowest K=1 run (" + str(round(thr, 4)) + ")"};
}

def _fmt(v: any, nd: int = 1) -> str {
    if v is None { return "-"; }
    return str(round(float(v), nd));
}

def render(agg: dict[str, any]) -> list[any] {
    md: list[str] = ["# Batch-size sweep summary", ""];
    falls: dict[str, any] = {};
    for p in sorted(agg.keys()) {
        md.append("## " + p);
        md.append("");
        md.append("| size | K | runs | calls | prompt tok | completion tok | latency s | pass rate mean [min, max] | fallback rate | items re-run |");
        md.append("|---|---|---|---|---|---|---|---|---|---|");
        falls[p] = {"by_size": {}, "first": ""};
        for n in sorted(agg[p].keys(), key=_size_key) {
            by_k = agg[p][n];
            for k in sorted(by_k.keys(), key=k_order) {
                a = by_k[k];
                md.append("| " + n + " | " + k + " | " + str(a["runs"]) + " | " + _fmt(a["calls"]) + " | " + _fmt(a["prompt"], 0)
                          + (" (est.)" if a["estimated"] else "") + " | " + _fmt(a["completion"], 0) + " | " + _fmt(a["latency"], 2)
                          + " | " + _fmt(a["acc_mean"], 3) + " [" + _fmt(a["acc_min"], 3) + ", " + _fmt(a["acc_max"], 3) + "]"
                          + " | " + _fmt(a["fallback_rate"], 3) + " | " + _fmt(a["items_rerun"], 1) + " |");
            }
            f = fall_k(by_k);
            falls[p]["by_size"][n] = f;
        }
        md.append("");
        md.append("**Where accuracy starts to fall** (first K whose mean pass rate is below the lowest K=1 run):");
        md.append("");
        firsts = [str(falls[p]["by_size"][n]["k"]) for n in falls[p]["by_size"].keys() if falls[p]["by_size"][n]["k"]];
        falls[p]["first"] = sorted(firsts, key=k_order)[0] if firsts else "";
        for n in sorted(falls[p]["by_size"].keys(), key=_size_key) {
            f2 = falls[p]["by_size"][n];
            md.append("- size " + n + ": " + ("**K = " + str(f2["k"]) + "**: " if f2["k"] else "") + str(f2["why"]));
        }
        md.append("- overall: " + (("accuracy starts to fall at **K = " + falls[p]["first"] + "**") if falls[p]["first"] else "no drop observed at any size"));
        md.append("");
    }
    return [md, falls];
}

with entry:__main__ {
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:];
    if not args { print("usage: summarize.jac -- <sweep.csv>"); sys.exit(2); }
    csv_path = os.path.abspath(args[0]);
    agg = aggregate(load_rows(csv_path));
    out = render(agg);
    md = "\n".join(list(out[0])) + "\n";
    d = os.path.dirname(csv_path);
    with open(os.path.join(d, "summary.md"), "w", encoding="utf-8") as fh { fh.write(md); }
    with open(os.path.join(d, "summary.json"), "w", encoding="utf-8") as fh {
        fh.write(json.dumps({"aggregate": agg, "falls": out[1]}, indent=1, sort_keys=True) + "\n");
    }
    print(md);
}
