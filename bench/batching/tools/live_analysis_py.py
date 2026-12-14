"""Cost and failure analysis of a batch-size sweep, for the report.

    python3 -I bench/batching/tools/live_analysis_py.py <sweep_dir>

Reads <sweep_dir>/sweep.csv, <sweep_dir>/calibration.json (if any) and the per-run
metrics in <sweep_dir>/runs/*.json (kept locally: gitignored), plus each fixture's
`verify` rule from fixtures/data/<program>.json. Writes <sweep_dir>/analysis.md:

1. totals: calls, provider-reported tokens (cache read / write split) over all runs;
2. per (program, size, K), relative to K = 1: calls, preamble-adjusted prompt
   tokens, completion tokens, latency;
3. every scored item by kind (below), per (program, K), and the batched chunks
   whose items ALL came back without an answer;
4. fallback events by reason, per (program, K);
5. every wrong output, grouped per run.

Item kinds, from the verifier's point of view (the extraction mirrors
run_one.jac `extract_answer`; the script checks it agrees with each run's
recorded `correct` marks):
- bare: correct, and the output is the answer alone (after trimming case,
  quotes and trailing punctuation);
- wordy: correct, but the answer is wrapped in other text;
- answer_not_first: the gold answer is in the output, but another candidate
  comes first, so the first-match verifier scores it wrong;
- no_answer: no candidate answer at all (no label word / no email);
- wrong_answer: candidates, none of them gold.

Plain python3 (no jac): the bench's other sidecar, plots_py.py, runs the same way.
"""

import csv
import glob
import json
import os
import re
import sys
from collections import Counter, defaultdict

KINDS = ["bare", "wordy", "answer_not_first", "no_answer", "wrong_answer"]
DATA_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "fixtures", "data")


def k_order(k):
    return (1, 0) if str(k) == "all" else (0, int(k))


def candidates(text, verify):
    """Every candidate answer in `text`, in order of position (normalized)."""
    text = str(text or "")
    kind = str(verify.get("kind") or "")
    if kind == "one_of":
        low = text.lower()
        found = []
        for c in verify.get("choices") or []:
            for m in re.finditer(r"\b" + re.escape(str(c).lower()) + r"\b", low):
                found.append((m.start(), str(c).lower()))
        return [c for _, c in sorted(found)]
    if kind == "regex":
        got = re.findall(str(verify.get("pattern") or ""), text)
        return [g.lower() for g in got] if verify.get("lower") else got
    return [text.strip()] if text.strip() else []


def want_of(gold, verify):
    lower = verify.get("lower") or str(verify.get("kind")) == "one_of"
    return str(gold).lower() if lower else str(gold)


def norm(s):
    s = re.sub(r"\s+", " ", str(s or "").strip().lower())
    return s.strip("\"'` ").rstrip(".!?,;:").strip()


def classify(out, gold, verify):
    want = want_of(gold, verify)
    cands = candidates(out, verify)
    if not cands:
        return "no_answer"
    if cands[0] == want:
        return "bare" if norm(out) == norm(want) else "wordy"
    return "answer_not_first" if want in cands else "wrong_answer"


def load_runs(sweep_dir):
    verify_of = {}
    runs = []
    for f in sorted(glob.glob(os.path.join(sweep_dir, "runs", "*.json"))):
        d = json.load(open(f))
        prog = os.path.splitext(os.path.basename(str(d.get("fixture") or "")))[0]
        if prog not in verify_of:
            verify_of[prog] = json.load(open(os.path.join(DATA_DIR, prog + ".json")))["verify"]
        d["_program"] = prog
        d["_verify"] = verify_of[prog]
        d["_file"] = os.path.basename(f)
        runs.append(d)
    return runs


def mean(xs):
    xs = [x for x in xs if x is not None]
    return sum(xs) / len(xs) if xs else None


def fnum(x, fmt="%.0f"):
    return "–" if x is None else fmt % x


def pct(x, base):
    if x is None or not base:
        return "–"
    return "%+.0f%%" % (100.0 * (x / base - 1.0))


def section_totals(runs, sweep_dir):
    t = Counter()
    for d in runs:
        tok = d.get("tokens") or {}
        for key in ("prompt", "completion", "cache_read", "cache_creation"):
            t[key] += int(tok.get(key) or 0)
        calls = d.get("calls") or {}
        t["calls"] += int(calls.get("total") or 0)
        t["call_errors"] += int(calls.get("errors") or 0)
        t["worker_errors"] += int(d.get("worker_errors") or 0)
    cal = None
    cal_path = os.path.join(sweep_dir, "calibration.json")
    if os.path.exists(cal_path):
        cal = json.load(open(cal_path)).get("obs")
    fresh = t["prompt"] - t["cache_read"] - t["cache_creation"]
    out = ["## 1. Totals", ""]
    out.append("| runs | calls | call errors | worker errors | prompt tok | of which cache read | cache write | uncached | completion tok |")
    out.append("|---|---|---|---|---|---|---|---|---|")
    out.append("| %d | %d | %d | %d | %d | %d | %d | %d | %d |" % (
        len(runs), t["calls"], t["call_errors"], t["worker_errors"], t["prompt"], t["cache_read"],
        t["cache_creation"], fresh, t["completion"]))
    out.append("")
    if cal:
        out.append("Calibration call (not in the runs above): %d prompt tokens (%d cache read, %d cache write), %d completion, %.0f ms. "
                   "Its prompt tokens are the per-call overhead subtracted in `prompt_tokens_adjusted`." % (
                       int(cal.get("prompt_tokens") or 0), int(cal.get("cache_read_tokens") or 0),
                       int(cal.get("cache_creation_tokens") or 0), int(cal.get("completion_tokens") or 0),
                       float(cal.get("duration_ms") or 0)))
        out.append("")
    return out


def section_relative(rows):
    cells = defaultdict(list)
    for r in rows:
        cells[(r["program"], int(r["size"]), r["k"])].append(r)

    def m(cell, col):
        return mean([float(r[col]) for r in cell if r.get(col) not in (None, "")])

    out = ["## 2. Cost relative to K = 1 (means over runs)", "",
           "Prompt tokens are preamble-adjusted (`prompt_tokens_adjusted`: raw minus calls × the calibrated per-call overhead). "
           "Deltas are against K = 1 at the same program and size.", ""]
    for prog in sorted({p for p, _, _ in cells}):
        out += ["### " + prog, "",
                "| size | K | calls | adj. prompt tok | Δ adj. prompt | completion tok | × completion | latency s | Δ latency | pass rate |",
                "|---|---|---|---|---|---|---|---|---|---|"]
        for size in sorted({s for p, s, _ in cells if p == prog}):
            base = cells.get((prog, size, "1"), [])
            bp, bc, bl = m(base, "prompt_tokens_adjusted"), m(base, "completion_tokens"), m(base, "latency_s")
            for k in sorted({k for p, s, k in cells if p == prog and s == size}, key=k_order):
                c = cells[(prog, size, k)]
                p, comp, lat = m(c, "prompt_tokens_adjusted"), m(c, "completion_tokens"), m(c, "latency_s")
                out.append("| %d | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                    size, k, fnum(m(c, "calls"), "%.1f"), fnum(p), pct(p, bp), fnum(comp),
                    ("×%.1f" % (comp / bc)) if (comp is not None and bc) else "–",
                    fnum(lat, "%.2f"), pct(lat, bl), fnum(m(c, "accuracy"), "%.3f")))
        out.append("")
    return out


def section_kinds(runs):
    kinds = defaultdict(Counter)        # (program, k) -> kind -> items
    blank = defaultdict(lambda: [0, 0])  # (program, k) -> [blank chunks, chunks]
    disagree = 0
    for d in runs:
        prog, k, size = d["_program"], str(d["k"]), int(d["size"])
        ks = []
        for i, g in enumerate(d["gold"]):
            out = d["outputs"][i] if i < len(d["outputs"]) else ""
            kind = classify(out, g, d["_verify"])
            ks.append(kind)
            kinds[(prog, k)][kind] += 1
            if (kind in ("bare", "wordy")) != bool(d["correct"][i]):
                disagree += 1
        eff = size if k == "all" else int(k)
        if eff > 1:
            for start in range(0, size, eff):
                chunk = ks[start:start + eff]
                blank[(prog, k)][1] += 1
                if chunk and all(x == "no_answer" for x in chunk):
                    blank[(prog, k)][0] += 1
    out = ["## 3. Items by kind (all sizes and runs)", "",
           "`bare` and `wordy` are scored correct; the rest wrong. `lenient` also counts `answer_not_first` as correct "
           "(the answer is there, a first-match verifier just reads another candidate first). A blank chunk is a batched "
           "chunk whose items all came back as `no_answer`.", "",
           "| program | K | items | bare | wordy | answer_not_first | no_answer | wrong_answer | strict pass | lenient pass | blank chunks |",
           "|---|---|---|---|---|---|---|---|---|---|---|"]
    for (prog, k) in sorted(kinds, key=lambda pk: (pk[0], k_order(pk[1]))):
        c = kinds[(prog, k)]
        n = sum(c.values())
        strict = (c["bare"] + c["wordy"]) / n
        lenient = (c["bare"] + c["wordy"] + c["answer_not_first"]) / n
        b = blank.get((prog, k))
        out.append("| %s | %s | %d | %s | %.4f | %.4f | %s |" % (
            prog, k, n, " | ".join(str(c[x]) for x in KINDS), strict, lenient,
            ("%d of %d" % (b[0], b[1])) if b else "–"))
    out.append("")
    out.append("Verifier check: the kinds above disagree with the runs' recorded `correct` marks on %d item(s)." % disagree)
    out.append("")
    return out


def section_fallback(runs):
    by = defaultdict(Counter)    # (program, k) -> reason -> ids named by fallback events
    st_sum = defaultdict(Counter)  # (program, k) -> runtime counters (_BATCH_STATS)
    events = Counter()
    for d in runs:
        key = (d["_program"], str(d["k"]))
        b = d.get("batch") or {}
        for f in ("batched_calls", "batched_items", "fallback_calls", "items_rerun", "fallback_failed",
                  "recovered_chunks", "recovered_items"):
            st_sum[key][f] += int((b.get("stats") or {}).get(f) or 0)
        for e in b.get("fallback_events") or []:
            events[key] += 1
            by[key][str(e.get("reason"))] += len(e.get("ids") or [])
    reasons = sorted({r for c in by.values() for r in c})
    out = ["## 4. Fallbacks (all sizes and runs)", "",
           "Reason columns count the item ids each fallback event names (`unknown_id` is logged only: it re-runs nothing; "
           "`uniform_checked` is the one item re-run to check a chunk of identical answers that then stood, "
           "`uniform` every item of such a chunk when the check disagreed). "
           "`items re-run`, `batched calls` and `fallback calls` are the runtime's own counters (`_BATCH_STATS`). "
           "`calls given back` is fallback calls ÷ batched calls: the share of the batched path's calls spent on fallbacks. "
           "`chunks recovered` (Step 7b) counts replies that failed to convert but held well-formed JSON (in a code fence, "
           "under another wrapper key, ...), which parse recovery unpacked so their items were validated one by one instead "
           "of failing the whole chunk as `parse_error`; runs from before Step 7b have no such counter and show 0.", ""]
    if not reasons and not any(s["recovered_chunks"] for s in st_sum.values()):
        return out + ["No fallbacks.", ""]
    out.append("| program | K | items batched | fallback events" + "".join(" | " + r for r in reasons)
               + " | items re-run | re-run failed | batched calls | fallback calls | calls given back | chunks recovered |")
    out.append("|---|---|---|---|" + "---|" * len(reasons) + "---|---|---|---|---|---|")
    for key in sorted(st_sum, key=lambda pk: (pk[0], k_order(pk[1]))):
        if key[1] == "1":
            continue
        c, s = by[key], st_sum[key]
        given = (s["fallback_calls"] / s["batched_calls"]) if s["batched_calls"] else 0.0
        out.append("| %s | %s | %d | %d%s | %d | %d | %d | %d | %.0f%% | %d |" % (
            key[0], key[1], s["batched_items"], events[key], "".join(" | " + str(c[r]) for r in reasons),
            s["items_rerun"], s["fallback_failed"], s["batched_calls"], s["fallback_calls"], 100.0 * given,
            s["recovered_chunks"]))
    out.append("")
    return out


def section_wrong(runs):
    out = ["## 5. Every wrong output", "",
           "Grouped per run; identical outputs are listed once with their item indices (0-based). Outputs cut at 160 characters.", ""]
    any_wrong = False
    for d in sorted(runs, key=lambda d: (d["_program"], int(d["size"]), k_order(str(d["k"])), int(d["run"]))):
        groups = defaultdict(list)
        for i, g in enumerate(d["gold"]):
            out_i = d["outputs"][i] if i < len(d["outputs"]) else ""
            kind = classify(out_i, g, d["_verify"])
            if kind in ("bare", "wordy"):
                continue
            text = " ".join(str(out_i).split())[:160]
            groups[(kind, text)].append((i, g))
        if not groups:
            continue
        any_wrong = True
        n_wrong = sum(len(v) for v in groups.values())
        out.append("- **%s n=%s K=%s run=%s**: %d of %s wrong" % (
            d["_program"], d["size"], d["k"], d["run"], n_wrong, len(d["gold"])))
        for (kind, text), items in sorted(groups.items(), key=lambda kv: kv[1][0][0]):
            idx = [str(i) for i, _ in items]
            gold = "" if len(items) > 1 else " (gold `%s`)" % items[0][1]
            out.append("  - `%s` items %s%s: \"%s\"" % (kind, ",".join(idx), gold, text.replace("|", "\\|")))
    if not any_wrong:
        out.append("None.")
    out.append("")
    return out


def main(argv):
    if len(argv) != 2:
        print(__doc__.strip().splitlines()[2].strip())
        return 2
    sweep_dir = argv[1]
    rows = list(csv.DictReader(open(os.path.join(sweep_dir, "sweep.csv"))))
    runs = load_runs(sweep_dir)
    if not runs:
        print("no per-run metrics in %s/runs/ (they are kept locally, not committed)" % sweep_dir)
        return 1
    md = ["# Sweep analysis: %s" % os.path.basename(os.path.normpath(sweep_dir)), "",
          "Generated by `python3 -I bench/batching/tools/live_analysis_py.py %s` from `sweep.csv`, "
          "`calibration.json` and the %d per-run metrics files in `runs/`." % (sweep_dir, len(runs)), ""]
    md += section_totals(runs, sweep_dir)
    md += section_relative(rows)
    md += section_kinds(runs)
    md += section_fallback(runs)
    md += section_wrong(runs)
    path = os.path.join(sweep_dir, "analysis.md")
    with open(path, "w") as f:
        f.write("\n".join(md))
    print("wrote " + os.path.abspath(path))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
