"""Eval runner: lower a bench program, run it at several list sizes, write metrics.

    # dry run (default): KeyedMock, no model, nothing spent
    jac run --no-serve bench/batching/tools/run_eval.jac -- \
        --ir bench/batching/fixtures/review_sentiment.agir --sizes 5,20,50

    # live: REAL model calls on the configured model (default claude-cc/haiku, the
    # Claude Code login). Refuses unless --max-calls covers the expected count.
    jac run --no-serve bench/batching/tools/run_eval.jac -- \
        --ir bench/batching/fixtures/review_sentiment.agir --sizes 5 --runs 1 \
        --live --calibrate --max-calls 6

Options:
  --ir A[,B...]     programs to run (default: the two positive fixtures)
  --data PATH       data file (default: fixtures/data/<stem>.json); only with one --ir
  --sizes 5,20,50   list sizes (each run uses the first N items)
  --runs N          repetitions per (program, size); default 1
  --live            real model calls; without it every run is a KeyedMock dry run
  --model NAME      live model (default claude-cc/haiku)
  --k N|all         run batched at this K (sets SIGIL_BATCH=1, SIGIL_BATCH_K); 1 = per-item path
  --calibrate       one extra live call measuring the fixed per-call overhead
  --max-calls N     refuse a live invocation whose planned calls exceed N (required
                    with --live); checked once before the run, so retries and
                    per-item fallbacks come on top
  --out DIR         metrics directory (default results/dryrun or results/live/<time>)

Each run is its own process (run_one.jac) with its own scratch working directory
under ~/.cache/sigil-batching/runs. A dry run strips API keys and points
SIGIL_CLAUDE_BIN at a path that does not exist, so it cannot reach a model even
by mistake. SIGIL_BATCH / SIGIL_BATCH_K set in the caller's environment pass
through to the child, so the same runner measures batched programs (Steps 3-5).
"""

import os;
import sys;
import json;
import time;
import tempfile;
import math;
import subprocess;
import from programs { repo_root, fixtures_dir }
import from src.sigil_agir_yaml { load_agir }
import from src.compiler.mechanical.concurrency { batch_candidates }

glob POSITIVE_FIXTURES: list[str] = ["review_sentiment", "field_extract"];
glob SECRETS: list[str] = ["OPENAI_API_KEY", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN",
                           "CLAUDE_CODE_OAUTH_TOKEN", "ZAI_API_KEY", "OLLAMA_API_KEY", "SIGIL_CLAUDE"];

def _opt(args: list[str], name: str, dflt: str) -> str {
    if name in args {
        i = args.index(name);
        if i + 1 < len(args) { return str(args[i + 1]); }
    }
    return dflt;
}

def cache_root() -> str {
    return os.path.join(os.path.expanduser("~"), ".cache", "sigil-batching");
}

# Model calls ONE run of a program makes at list size n: one worker call per item,
# or, with SIGIL_BATCH on and the program's PARALLEL eligible, ceil(n / K) batched
# calls (K = SIGIL_BATCH_K, "all", or the IR's k; K <= 1 runs per-item). Retries
# and per-item fallbacks are on top of this. It counts the first batchable
# PARALLEL only, which is exact for the fixtures (one PARALLEL, no other model
# call); a program with further model calls is underestimated.
# `k` ("" = take SIGIL_BATCH / SIGIL_BATCH_K from the environment) is the sweep's
# explicit K: a given k means batching on at that K.
def calls_per_run(ir_path: str, n: int, k: str = "") -> int {
    if (not k) and (not str(os.environ.get("SIGIL_BATCH") or "").strip().lower() in ["1", "true", "yes", "on"]) { return n; }
    with open(ir_path, encoding="utf-8") as fh { ir = load_agir(fh.read()); }
    elig = [c for c in batch_candidates(ir) if dict(c["decision"]).get("eligible")];
    if (not elig) or (n == 0) { return n; }
    raw = str(k or os.environ.get("SIGIL_BATCH_K") or "").strip().lower();
    kk = int(dict(elig[0]["decision"]).get("k") or 1);
    digits = raw[1:] if raw[:1] in ["+", "-"] else raw;
    if raw == "all" { kk = n; } elif digits.isdecimal() { kk = int(raw); }
    return n if kk <= 1 else int(math.ceil(n / kk));
}

def expected_calls(irs: list[str], sizes: list[int], runs: int, calibrate: bool, k: str = "") -> int {
    tot = 0;
    for ir in irs {
        for n in sizes { tot += calls_per_run(ir, n, k) * runs; }
    }
    return tot + (1 if calibrate else 0);
}

# The child's environment. A given `k` compiles the program batched
# (SIGIL_BATCH=1) and runs it at that K; K = 1 then takes the per-item path of
# the same artifact, which is the sweep's baseline.
def child_env(live: bool, workdir: str, k: str = "") -> dict[str, str] {
    env = dict(os.environ);
    if k {
        env["SIGIL_BATCH"] = "1";
        env["SIGIL_BATCH_K"] = str(k);
    }
    env["AGIR_TUI"] = "0";
    env["AGIR_STEP_BUDGET"] = "100000";
    env["AGIR_PROGRESS"] = os.path.join(workdir, "progress.jsonl");
    env["SIGIL_BATCH_LOG"] = os.path.join(workdir, "batch_log.jsonl");
    env["SIGIL_NO_DAEMON"] = "1";
    env["SIGIL_NO_SERVE"] = "1";
    if not live {
        for k in SECRETS {
            if k in env { del env[k]; }
        }
        env["SIGIL_CLAUDE_BIN"] = "/nonexistent";
    }
    return env;
}

def run_child(spec: dict[str, any], live: bool, k: str = "") -> dict[str, any] {
    wd = str(spec["workdir"]);
    spec_path = os.path.join(wd, "spec.json");
    with open(spec_path, "w", encoding="utf-8") as fh { fh.write(json.dumps(spec, indent=1)); }
    runner = os.path.join(repo_root(), "bench", "batching", "tools", "run_one.jac");
    jac = os.environ.get("SIGIL_JAC") or "jac";
    p = subprocess.run([jac, "run", "--no-serve", runner, "--", spec_path], cwd=repo_root(),
                       env=child_env(live, wd, k), capture_output=True, text=True, timeout=3600);
    with open(os.path.join(wd, "child.log"), "w", encoding="utf-8") as fh {
        fh.write(str(p.stdout) + "\n----- stderr -----\n" + str(p.stderr));
    }
    if (p.returncode != 0) or (not os.path.exists(str(spec["out"]))) {
        return {"error": "child exit " + str(p.returncode) + ": " + str(p.stderr)[-600:], "workdir": wd};
    }
    return dict(json.load(open(str(spec["out"]), encoding="utf-8")));
}

with entry:__main__ {
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:];
    live = "--live" in args;
    calibrate = "--calibrate" in args;
    # --k N|all: run the batched program at that K (SIGIL_BATCH=1, SIGIL_BATCH_K=N);
    # K = 1 runs the same artifact's per-item path
    k_opt = _opt(args, "--k", "");
    if k_opt {
        os.environ["SIGIL_BATCH"] = "1";
        os.environ["SIGIL_BATCH_K"] = k_opt;
    }
    model = _opt(args, "--model", "claude-cc/haiku");
    runs = int(_opt(args, "--runs", "1"));
    sizes = [int(s) for s in _opt(args, "--sizes", "5,20,50").split(",") if s.strip()];
    max_calls = int(_opt(args, "--max-calls", "0"));
    irs_raw = _opt(args, "--ir", "");
    irs = [os.path.abspath(s) for s in irs_raw.split(",") if s.strip()] if irs_raw
          else [os.path.join(fixtures_dir(), f + ".agir") for f in POSITIVE_FIXTURES];
    data_opt = _opt(args, "--data", "");
    if data_opt and (len(irs) != 1) {
        print("--data needs exactly one --ir");
        sys.exit(2);
    }
    stamp = time.strftime("%Y%m%d-%H%M%S");
    out_dir = os.path.abspath(_opt(args, "--out", os.path.join(repo_root(), "bench", "batching", "results",
                                                         ("live/" + stamp) if live else "dryrun")));

    exp = expected_calls(irs, sizes, runs, calibrate and live);
    batch_note = (" (SIGIL_BATCH=" + str(os.environ.get("SIGIL_BATCH")) + ", SIGIL_BATCH_K=" + str(os.environ.get("SIGIL_BATCH_K") or "IR default")
                  + ")") if os.environ.get("SIGIL_BATCH") else "";
    print(("LIVE" if live else "DRY RUN") + ": " + str(len(irs)) + " program(s) x sizes " + str(sizes) + " x "
          + str(runs) + " run(s)" + batch_note + " -> expected model calls: " + str(exp)
          + (" (on " + model + "; a failed call is retried by byLLM, so failures add attempts)" if live
             else " (KeyedMock; no model is reachable)"));
    if live and ((max_calls <= 0) or (exp > max_calls)) {
        print("REFUSING live run: expected " + str(exp) + " calls exceeds --max-calls " + str(max_calls)
              + ". Re-run with --max-calls >= " + str(exp) + " once the spend is approved.");
        sys.exit(3);
    }

    os.makedirs(out_dir, exist_ok=True);
    os.makedirs(os.path.join(cache_root(), "runs"), exist_ok=True);
    mod_root = os.path.join(cache_root(), "mods");
    results: list[dict[str, any]] = [];
    calib: dict[str, any] = {};
    if live and calibrate {
        wd = tempfile.mkdtemp(prefix="calibrate-", dir=os.path.join(cache_root(), "runs"));
        calib = run_child({"mode": "calibrate", "model": model, "workdir": wd,
                           "out": os.path.join(out_dir, "calibration.json")}, True);
        print("calibration: " + json.dumps(calib.get("obs") or calib));
    }
    for ir in irs {
        stem = os.path.splitext(os.path.basename(ir))[0];
        data = data_opt or os.path.join(fixtures_dir(), "data", stem + ".json");
        for n in sizes {
            for r in range(runs) {
                wd = tempfile.mkdtemp(prefix=stem + "-n" + str(n) + "-r" + str(r) + "-",
                                      dir=os.path.join(cache_root(), "runs"));
                spec = {"ir": ir, "data": os.path.abspath(data), "size": n, "run": r,
                        "mode": "live" if live else "dry", "model": model, "workdir": wd,
                        "mod_root": mod_root, "sig": "batching-" + stem,
                        "out": os.path.join(out_dir, stem + "_n" + str(n) + "_r" + str(r) + ".json")};
                res = run_child(spec, live);
                res["workdir"] = wd;
                results.append(res);
                dist = (res.get("calls") or {}).get("distinct_args_by_slot");
                print("  " + stem + " n=" + str(n) + " run=" + str(r) + ": calls=" + str((res.get("calls") or {}).get("total"))
                      + ((" distinct_inputs=" + json.dumps(dist)) if dist else "")
                      + " prompt_tok=" + str((res.get("tokens") or {}).get("prompt"))
                      + " latency_s=" + str(res.get("latency_s")) + " accuracy=" + str(res.get("accuracy"))
                      + ((" worker_errors=" + str(res.get("worker_errors"))) if res.get("worker_errors") else "")
                      + ((" items_rerun=" + str((res.get("batch") or {}).get("items_rerun")) + " fallback_rate="
                          + str(round(float((res.get("batch") or {}).get("fallback_rate") or 0.0), 3)))
                         if (res.get("batch") or {}).get("stats") else "")
                      + ((" ERROR " + str(res.get("error"))[:200]) if res.get("error") else ""));
            }
        }
    }
    # The preamble-adjusted view: claude-cc carries a fixed Claude Code preamble on
    # every call, so subtract calls x the calibrated per-call prompt tokens.
    per_call = int(((calib.get("obs") or {}).get("prompt_tokens")) or 0) if calib else 0;
    summary = {"live": live, "model": model if live else "KeyedMock (dry)", "sizes": sizes, "runs": runs,
               "expected_calls": exp, "calibration_prompt_tokens_per_call": per_call,
               "runs_detail": [{"fixture": x.get("fixture"), "size": x.get("size"), "run": x.get("run"),
                                "calls": (x.get("calls") or {}).get("total"),
                                "distinct_inputs_by_slot": (x.get("calls") or {}).get("distinct_args_by_slot"),
                                "prompt_tokens": (x.get("tokens") or {}).get("prompt"),
                                "completion_tokens": (x.get("tokens") or {}).get("completion"),
                                "tokens_estimated": (x.get("tokens") or {}).get("estimated"),
                                "prompt_tokens_adjusted": (int((x.get("tokens") or {}).get("prompt") or 0)
                                                           - per_call * int((x.get("calls") or {}).get("total") or 0)) if per_call else None,
                                "latency_s": x.get("latency_s"), "accuracy": x.get("accuracy"),
                                "worker_errors": x.get("worker_errors"),
                                "items_rerun": (x.get("batch") or {}).get("items_rerun"),
                                "fallback_rate": (x.get("batch") or {}).get("fallback_rate"),
                                "fallback_calls": ((x.get("batch") or {}).get("stats") or {}).get("fallback_calls"),
                                "batched_calls": ((x.get("batch") or {}).get("stats") or {}).get("batched_calls"),
                                "error": x.get("error")} for x in results]};
    with open(os.path.join(out_dir, "summary.json"), "w", encoding="utf-8") as fh {
        fh.write(json.dumps(summary, indent=1) + "\n");
    }
    print("metrics -> " + out_dir);
    if any([bool(x.get("error")) for x in results]) { sys.exit(1); }
}
