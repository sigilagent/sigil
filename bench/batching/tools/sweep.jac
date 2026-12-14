"""Batch-size sweep: programs x list sizes x K x runs, one CSV row per run.

    # dry run (KeyedMock, no model): the whole pipeline, nothing spent
    jac run --no-serve bench/batching/tools/sweep.jac

    # LIVE: real calls. Prints the expected call count first and refuses unless
    # --max-calls covers it (planned calls only: per-item fallbacks come on top).
    # Resumable with the same --out: cells already in its sweep.csv are skipped
    # (without --out a live sweep writes a new timestamped directory each time).
    jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls 1471 --out bench/batching/results/sweep-live-new

Options:
  --programs P[,P...]  .agir files and/or directories of them (default: the two
                       positive fixtures). Programs with no batchable PARALLEL, or
                       no data file, are listed as skipped.
  --data-dir D         where <stem>.json lives (default bench/batching/fixtures/data)
  --sizes 5,20,50      list sizes (each run uses the first N items)
  --ks 1,2,4,8,all     batch sizes; K = 1 is the baseline and is always included
  --runs 5             runs per (program, size, K)
  --live / --model M / --calibrate / --max-calls N   as in run_eval.jac
  --out DIR            default results/sweep-dry, or results/sweep-live-<time>
  --fresh              ignore an existing sweep.csv instead of resuming it

A sweep resumes only a sweep.csv of its own mode (dry or live); pointed at the
other kind it refuses. A cell whose child process fails is not written to the CSV,
so the next run of the same command retries it; the sweep then exits 1.

Every cell is one process (run_one.jac) compiled batched (SIGIL_BATCH=1) and run
at its K, so one artifact per program serves every K and K = 1 runs that
artifact's own per-item path: the unbatched baseline.

Accuracy: a program whose data file carries gold answers is scored by its
verifier (run_one). One without gold is scored against the K = 1 baseline of the
same (program, size, run): an item passes when its output matches the baseline's
under `norm` (case, surrounding whitespace and quotes, inner whitespace runs and
trailing punctuation ignored).
"""

import os;
import re;
import csv;
import sys;
import json;
import time;
import tempfile;
import from programs { repo_root, fixtures_dir }
import from run_eval { run_child, calls_per_run, cache_root, POSITIVE_FIXTURES }
import from src.sigil_agir_yaml { load_agir }
import from src.compiler.mechanical.concurrency { batch_candidates }

glob CSV_COLS: list[str] = ["program", "size", "k", "run", "mode", "model", "calls", "batched_calls",
                            "fallback_calls", "items_rerun", "fallback_rate", "prompt_tokens",
                            "completion_tokens", "prompt_tokens_adjusted", "tokens_estimated",
                            "latency_s", "accuracy", "accuracy_basis", "worker_errors", "error"];

def _opt(args: list[str], name: str, dflt: str) -> str {
    if name in args {
        i = args.index(name);
        if i + 1 < len(args) { return str(args[i + 1]); }
    }
    return dflt;
}

# The matching rule for programs without gold: two outputs agree when they are
# equal after lowercasing, trimming whitespace and surrounding quotes, collapsing
# inner whitespace, and dropping trailing punctuation.
def norm(s: str) -> str {
    t = str(s or "").strip().lower();
    t = t.strip("\"'" + chr(96));   # quotes and backticks
    t = re.sub(r"\s+", " ", t);
    t = re.sub(r"[\s.!?,;:]+$", "", t);
    return t.strip();
}

def baseline_accuracy(outputs: list[str], base: list[str]) -> float {
    if not base { return 1.0; }
    ok = 0;
    for (i, b) in enumerate(base) {
        if (i < len(outputs)) and (norm(outputs[i]) == norm(b)) { ok += 1; }
    }
    return ok / len(base);
}

# .agir files from files and directories, in a stable order.
def discover(paths: list[str]) -> list[str] {
    out: list[str] = [];
    for p in paths {
        ap = os.path.abspath(p);
        if os.path.isdir(ap) {
            for f in sorted(os.listdir(ap)) {
                if f.endswith(".agir") and (not f.endswith(".FAILED.agir")) { out.append(os.path.join(ap, f)); }
            }
        } elif ap.endswith(".agir") { out.append(ap); }
    }
    return out;
}

# [eligible program paths with their data file], [[path, why skipped]]
def select(paths: list[str], data_dir: str) -> list[any] {
    keep: list[list[str]] = [];
    skipped: list[list[str]] = [];
    for p in paths {
        stem = os.path.splitext(os.path.basename(p))[0];
        try {
            with open(p, encoding="utf-8") as fh { ir = load_agir(fh.read()); }
        } except Exception as e {
            skipped.append([p, "does not load: " + str(e)[:120]]);
            continue;
        }
        dec = batch_candidates(ir);
        if not [c for c in dec if dict(c["decision"]).get("eligible")] {
            why = "no PARALLEL" if not dec else ("no batchable PARALLEL (" + "; ".join([str(dict(c["decision"]).get("reason"))[:60] for c in dec]) + ")");
            skipped.append([p, why]);
            continue;
        }
        data = os.path.join(data_dir, stem + ".json");
        if not os.path.exists(data) {
            skipped.append([p, "no data file " + data + " (needs {input, items, task}; gold optional)"]);
            continue;
        }
        keep.append([p, data]);
    }
    return [keep, skipped];
}

def _key(program: str, n: int, k: str, r: int) -> str {
    return program + "|" + str(n) + "|" + str(k) + "|" + str(r);
}

def done_keys(csv_path: str) -> list[str] {
    if not os.path.exists(csv_path) { return []; }
    with open(csv_path, newline="", encoding="utf-8") as fh {
        return [_key(row["program"], int(row["size"]), row["k"], int(row["run"])) for row in csv.DictReader(fh)];
    }
}

# the modes (dry / live) of the rows already in a sweep.csv
def csv_modes(csv_path: str) -> list[str] {
    if not os.path.exists(csv_path) { return []; }
    with open(csv_path, newline="", encoding="utf-8") as fh {
        return sorted(set([str(row.get("mode") or "") for row in csv.DictReader(fh)]));
    }
}

def append_row(csv_path: str, row: dict[str, any]) -> None {
    fresh = not os.path.exists(csv_path);
    with open(csv_path, "a", newline="", encoding="utf-8") as fh {
        w = csv.DictWriter(fh, fieldnames=CSV_COLS, extrasaction="ignore");
        if fresh { w.writeheader(); }
        w.writerow(row);
    }
}

def to_row(res: dict[str, any], program: str, n: int, k: str, r: int, per_call: int, acc: any, basis: str) -> dict[str, any] {
    calls = dict(res.get("calls") or {});
    toks = dict(res.get("tokens") or {});
    bat = dict(res.get("batch") or {});
    stats = dict(bat.get("stats") or {});
    total = int(calls.get("total") or 0);
    prompt = int(toks.get("prompt") or 0);
    return {"program": program, "size": n, "k": k, "run": r, "mode": res.get("mode"), "model": res.get("model"),
            "calls": total, "batched_calls": int(stats.get("batched_calls") or 0),
            "fallback_calls": int(stats.get("fallback_calls") or 0), "items_rerun": int(bat.get("items_rerun") or 0),
            "fallback_rate": round(float(bat.get("fallback_rate") or 0.0), 4),
            "prompt_tokens": prompt, "completion_tokens": int(toks.get("completion") or 0),
            "prompt_tokens_adjusted": (prompt - per_call * total) if per_call else "",
            "tokens_estimated": bool(toks.get("estimated")), "latency_s": res.get("latency_s"),
            "accuracy": "" if acc is None else round(float(acc), 4), "accuracy_basis": basis,
            "worker_errors": int(res.get("worker_errors") or 0), "error": str(res.get("error") or "")[:200]};
}

with entry:__main__ {
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:];
    live = "--live" in args;
    calibrate = "--calibrate" in args;
    model = _opt(args, "--model", "claude-cc/haiku");
    runs = int(_opt(args, "--runs", "5"));
    sizes = [int(s) for s in _opt(args, "--sizes", "5,20,50").split(",") if s.strip()];
    ks = [s.strip().lower() for s in _opt(args, "--ks", "1,2,4,8,all").split(",") if s.strip()];
    if "1" in ks { ks.remove("1"); }
    ks = ["1"] + ks;   # the baseline runs first in every (program, size, run)
    max_calls = int(_opt(args, "--max-calls", "0"));
    data_dir = os.path.abspath(_opt(args, "--data-dir", os.path.join(fixtures_dir(), "data")));
    progs_raw = _opt(args, "--programs", "");
    paths = discover(progs_raw.split(",")) if progs_raw else [os.path.join(fixtures_dir(), f + ".agir") for f in POSITIVE_FIXTURES];
    out_dir = os.path.abspath(_opt(args, "--out", os.path.join(repo_root(), "bench", "batching", "results",
                                   ("sweep-live-" + time.strftime("%Y%m%d-%H%M%S")) if live else "sweep-dry")));
    csv_path = os.path.join(out_dir, "sweep.csv");
    os.makedirs(os.path.join(out_dir, "runs"), exist_ok=True);
    if ("--fresh" in args) and os.path.exists(csv_path) { os.remove(csv_path); }

    sel = select(paths, data_dir);
    keep = list(sel[0]);
    for sk in list(sel[1]) { print("skipped " + os.path.relpath(str(sk[0]), repo_root()) + ": " + str(sk[1])); }
    if not keep { print("no batchable program with a data file; nothing to sweep"); sys.exit(2); }

    mode_now = "live" if live else "dry";
    other_modes = [m for m in csv_modes(csv_path) if m != mode_now];
    if other_modes {
        print("REFUSING: " + os.path.relpath(csv_path, repo_root()) + " holds " + ", ".join(other_modes)
              + " rows; a " + mode_now + " sweep needs --fresh or another --out");
        sys.exit(2);
    }
    done = done_keys(csv_path);
    cells: list[list[any]] = [];
    for pd in keep {
        stem = os.path.splitext(os.path.basename(str(pd[0])))[0];
        for n in sizes {
            for r in range(runs) {
                for k in ks {
                    if _key(stem, n, k, r) not in done { cells.append([pd[0], pd[1], stem, n, k, r]); }
                }
            }
        }
    }
    exp = sum([calls_per_run(str(c[0]), int(c[3]), str(c[4])) for c in cells]) + (1 if (live and calibrate and cells) else 0);
    print(("LIVE" if live else "DRY RUN") + " sweep: " + str(len(keep)) + " program(s) x sizes " + str(sizes) + " x K "
          + str(ks) + " x " + str(runs) + " run(s) = " + str(len(cells)) + " cell(s) to run (" + str(len(done))
          + " already in " + os.path.relpath(csv_path, repo_root()) + ") -> expected model calls: " + str(exp)
          + (" on " + model + ", plus retries and per-item fallbacks" if live else " (KeyedMock; no model is reachable)"));
    if live and cells and ((max_calls <= 0) or (exp > max_calls)) {
        print("REFUSING live sweep: expected " + str(exp) + " calls exceeds --max-calls " + str(max_calls)
              + ". Re-run with --max-calls >= " + str(exp) + " once the spend is approved.");
        sys.exit(3);
    }

    per_call = 0;
    if live and calibrate and cells {
        wd0 = tempfile.mkdtemp(prefix="calibrate-", dir=os.path.join(cache_root(), "runs"));
        cal = run_child({"mode": "calibrate", "model": model, "workdir": wd0, "out": os.path.join(out_dir, "calibration.json")}, True);
        per_call = int(((cal.get("obs") or {}).get("prompt_tokens")) or 0);
        print("calibration: " + json.dumps(cal.get("obs") or cal));
    }
    os.makedirs(os.path.join(cache_root(), "runs"), exist_ok=True);
    failed: list[str] = [];
    for c in cells {
        (ir, data, stem, n, k, r) = (str(c[0]), str(c[1]), str(c[2]), int(c[3]), str(c[4]), int(c[5]));
        wd = tempfile.mkdtemp(prefix=stem + "-n" + str(n) + "-k" + k + "-r" + str(r) + "-", dir=os.path.join(cache_root(), "runs"));
        out_json = os.path.join(out_dir, "runs", stem + "_n" + str(n) + "_k" + k + "_r" + str(r) + ".json");
        res = run_child({"ir": ir, "data": data, "size": n, "run": r, "mode": "live" if live else "dry", "model": model,
                         "workdir": wd, "mod_root": os.path.join(cache_root(), "mods"), "sig": "batching-sweep-" + stem,
                         "out": out_json}, live, k);
        cell = stem + " n=" + str(n) + " K=" + k + " run=" + str(r);
        # a child that failed (compile, import, crash) produced no run: record
        # nothing, so it is never scored and the next run retries it
        if "calls" not in res {
            failed.append(cell);
            print("  " + cell + ": FAILED, not recorded (" + str(res.get("error") or "")[:160] + ")");
            continue;
        }
        acc = res.get("accuracy");
        basis = "gold";
        if acc is None {
            basis = "baseline";
            if k == "1" { acc = 1.0; }
            else {
                bpath = os.path.join(out_dir, "runs", stem + "_n" + str(n) + "_k1_r" + str(r) + ".json");
                if not os.path.exists(bpath) {
                    failed.append(cell);
                    print("  " + cell + ": FAILED, not recorded (no K = 1 baseline run to score it against)");
                    continue;
                }
                base = list(dict(json.load(open(bpath, encoding="utf-8"))).get("outputs") or []);
                acc = baseline_accuracy(list(res.get("outputs") or []), [str(b) for b in base]);
            }
        }
        row = to_row(res, stem, n, k, r, per_call, acc, basis);
        append_row(csv_path, row);
        print("  " + stem + " n=" + str(n) + " K=" + k + " run=" + str(r) + ": calls=" + str(row["calls"])
              + " prompt_tok=" + str(row["prompt_tokens"]) + " compl_tok=" + str(row["completion_tokens"])
              + " latency_s=" + str(row["latency_s"]) + " acc=" + str(row["accuracy"])
              + " rerun=" + str(row["items_rerun"]) + ((" ERROR " + row["error"][:120]) if row["error"] else ""));
    }
    print("sweep -> " + os.path.relpath(csv_path, repo_root()));
    if failed {
        print(str(len(failed)) + " cell(s) FAILED and were not recorded; re-run the same command to retry them: "
              + "; ".join(failed[:10]) + ("; ..." if len(failed) > 10 else ""));
        sys.exit(1);
    }
    print("next: jac run --no-serve bench/batching/tools/summarize.jac -- " + os.path.relpath(csv_path, repo_root())
          + "   and   python3 bench/batching/tools/plots_py.py " + os.path.relpath(csv_path, repo_root()));
}
