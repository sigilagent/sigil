"""Run ONE bench program at ONE list size in THIS process and write its metrics.

Not meant to be called by hand: run_eval.jac launches one process per run, because
the lowered module keeps per-process state (the AGIR step budget, by-llm globals),
and a fresh process also gives each run a clean timing.

    jac run --no-serve bench/batching/tools/run_one.jac -- <spec.json>

spec.json: {ir, data, size, run, mode: dry|live|calibrate, model, workdir,
            mod_root, out, sig}

  dry        KeyedMock answers every slot from the fixture's gold data, so no
             model is reached (the parent also points SIGIL_CLAUDE_BIN at a path
             that does not exist and strips API keys). Call counts are exact; token
             counts are ESTIMATES (litellm.token_counter over the rendered prompts
             and replies), and dry accuracy is 1.0 by construction.
  live       the real model (default claude-cc/haiku on the Claude Code login),
             every call recorded by sigil_observe into <workdir>/obs.jsonl.
  calibrate  one trivial live call, to measure the fixed per-call overhead
             (Claude Code's preamble) that run_eval subtracts in its adjusted view.
"""

import os;
import re;
import sys;
import json;
import time;
import hashlib;
import importlib;
import from jaclang.byllm.lib { Model }
import from src.compiler.mechanical.scenarios.keyed_mock { KeyedMock }
import from src.compiler.mechanical.compiler { transpile_ir }
import from src.sigil_observe { install as install_observe }
import from src.sigil_claude_cc { install as install_claude_cc, is_claude_cc }
import from src.sigil_chatgpt { install as install_chatgpt, is_chatgpt, plan_model }

glob TAG_RE: any = re.compile(r"\[([a-z]\d{2})\]");

def _load_json(path: str) -> dict[str, any] {
    with open(path, encoding="utf-8") as fh {
        return dict(json.load(fh));
    }
}

# The gold reply for the item a slot call is about (found by its [r07]-style tag),
# else a neutral "ok" (a slot the fixture has no gold for).
def make_responder(data: dict[str, any]) -> any {
    tags = [str(TAG_RE.search(str(s)).group(1)) for s in list(data.get("items") or []) if TAG_RE.search(str(s))];
    gold_by_tag = dict(zip(tags, [str(g) for g in list(data.get("gold") or [])]));
    def respond(slot: str, args: dict[str, any]) -> any {
        # a batched slot: one {id, result} per item, each item answered from gold
        if isinstance(args.get("items"), list) {
            rows: list[dict[str, any]] = [];
            for it in list(args.get("items")) {
                mi = TAG_RE.search(str(getattr(it, "item", "")));
                got = gold_by_tag.get(str(mi.group(1)), "ok") if mi else "ok";
                rows.append({"id": int(getattr(it, "id", -1)), "result": got});
            }
            return rows;
        }
        for v in args.values() {
            if isinstance(v, str) {
                m = TAG_RE.search(v);
                if m and (str(m.group(1)) in gold_by_tag) { return gold_by_tag[str(m.group(1))]; }
            }
        }
        return "ok";
    }
    return respond;
}

# The answer a verifier compares: the first label word (one_of) or the first
# regex match (regex), normalized. "" when the output holds none.
def extract_answer(out: str, verify: dict[str, any]) -> str {
    text = str(out or "");
    kind = str(verify.get("kind") or "");
    if kind == "one_of" {
        low = text.lower();
        best = "";
        best_at = -1;
        for c in list(verify.get("choices") or []) {
            m = re.search(r"\b" + re.escape(str(c).lower()) + r"\b", low);
            if m and ((best_at < 0) or (m.start() < best_at)) { best = str(c).lower(); best_at = m.start(); }
        }
        return best;
    }
    if kind == "regex" {
        m = re.search(str(verify.get("pattern") or ""), text);
        if not m { return ""; }
        got = str(m.group(0));
        return got.lower() if verify.get("lower") else got;
    }
    return text.strip();
}

def score(outputs: list[str], gold: list[str], verify: dict[str, any]) -> list[bool] {
    marks: list[bool] = [];
    for (i, g) in enumerate(gold) {
        got = extract_answer(outputs[i], verify) if i < len(outputs) else "";
        want = str(g).lower() if verify.get("lower") or (str(verify.get("kind")) == "one_of") else str(g);
        marks.append(bool(got) and (got == want));
    }
    return marks;
}

def _tok(text: str) -> int {
    try {
        import litellm;
        return int(litellm.token_counter(model="gpt-4o-mini", text=str(text)));
    } except Exception {
        return int(len(str(text)) / 4);
    }
}

# The structured-output schema a call sends as response_format (a batched slot
# sends its list-of-results schema; a plain str slot sends none). It is prompt
# input like the messages, so a dry-run estimate that skipped it would flatter
# batching.
def _schema_text(params: any) -> str {
    rf = dict(params).get("response_format") if isinstance(params, dict) else None;
    return json.dumps(rf) if rf else "";
}

# Sum the sigil_observe records: one JSON line per model call.
def read_obs(path: str) -> dict[str, any] {
    tot = {"calls": 0, "errors": 0, "prompt_tokens": 0, "completion_tokens": 0,
           "cache_read_tokens": 0, "cache_creation_tokens": 0, "duration_ms": 0.0};
    if not os.path.exists(path) { return tot; }
    with open(path, encoding="utf-8") as fh {
        for line in fh {
            if not line.strip() { continue; }
            r = dict(json.loads(line));
            tot["calls"] = int(tot["calls"]) + 1;
            if r.get("error") { tot["errors"] = int(tot["errors"]) + 1; }
            for k in ["prompt_tokens", "completion_tokens", "cache_read_tokens", "cache_creation_tokens"] {
                tot[k] = int(tot[k]) + int(r.get(k) or 0);
            }
            tot["duration_ms"] = float(tot["duration_ms"]) + float(r.get("duration_ms") or 0.0);
        }
    }
    return tot;
}

# What a batched run reports: the per-run totals the batched module keeps, the
# fallback events it logged, the chunks parse recovery unpacked (Step 7b; not
# fallbacks), and the fallback rate (items re-run per batched item).
def _batch_metrics(mod: any) -> dict[str, any] {
    stats = dict(getattr(mod, "_BATCH_STATS", {}) or {});
    events: list[dict[str, any]] = [];
    lp = str(os.environ.get("SIGIL_BATCH_LOG") or "");
    if lp and os.path.exists(lp) {
        events = [dict(json.loads(l)) for l in open(lp, encoding="utf-8") if l.strip()];
    }
    fb = [e for e in events if e.get("event") == "fallback"];
    rec = [e for e in events if e.get("event") == "recovered"];
    items = int(stats.get("batched_items", 0) or 0);
    rerun = int(stats.get("items_rerun", 0) or 0);
    return {"stats": stats, "fallback_events": fb, "recovered_events": rec, "items_rerun": rerun,
            "fallback_rate": (rerun / items) if items else 0.0};
}

def live_model(name: str) -> Model {
    if is_chatgpt(name) {
        install_chatgpt();
        return Model(model_name=plan_model(name), config={"native_tools": False});
    }
    if is_claude_cc(name) {
        install_claude_cc();
        return Model(model_name=name, config={"native_tools": False});
    }
    return Model(model_name=name);
}

def calibrate(spec: dict[str, any]) -> dict[str, any] {
    obs = os.path.join(str(spec["workdir"]), "obs.jsonl");
    install_observe(obs, "batching-calibrate");
    name = str(spec.get("model") or "claude-cc/haiku");
    if is_claude_cc(name) { install_claude_cc(); }
    if is_chatgpt(name) {
        install_chatgpt();
        name = plan_model(name);
    }
    import litellm;
    t0 = time.perf_counter();
    err = "";
    try {
        litellm.completion(model=name, messages=[{"role": "user", "content": "Reply with the single word OK."}]);
    } except Exception as e {
        err = str(e)[:300];
    }
    return {"mode": "calibrate", "model": name, "latency_s": round(time.perf_counter() - t0, 3),
            "obs": read_obs(obs), "error": err};
}

def run_program(spec: dict[str, any]) -> dict[str, any] {
    ir_path = str(spec["ir"]);
    stem = os.path.splitext(os.path.basename(ir_path))[0];
    data = _load_json(str(spec["data"]));
    size = int(spec["size"]);
    items = [str(s) for s in list(data["items"])][:size];
    # gold is optional: a program from another set may come with inputs only, and
    # is then scored against the K = 1 baseline by the sweep (accuracy None here)
    gold = [str(g) for g in list(data.get("gold") or [])][:size];
    mode = str(spec.get("mode") or "dry");

    # Lower with whatever SIGIL_BATCH* flags the parent set, and import the module
    # from a folder keyed by the lowered text: jac caches compiles by absolute
    # path, so identical lowerings compile once. The file is named agent.jac
    # because the module's _ensure_path stages the files beside it into the cwd
    # and skips that one name.
    with open(ir_path, encoding="utf-8") as fh { src = transpile_ir(fh.read(), stem); }
    digest = hashlib.sha256(src.encode("utf-8")).hexdigest()[:12];
    mod_dir = os.path.join(str(spec["mod_root"]), stem + "_" + digest);
    os.makedirs(mod_dir, exist_ok=True);
    mod_file = os.path.join(mod_dir, "agent.jac");
    if not os.path.exists(mod_file) {
        with open(mod_file, "w", encoding="utf-8") as fh { fh.write(src); }
    }
    os.chdir(str(spec["workdir"]));
    sys.path.insert(0, mod_dir);
    mod = importlib.import_module("agent");

    mock: any = None;
    obs = os.path.join(str(spec["workdir"]), "obs.jsonl");
    if mode == "live" {
        install_observe(obs, "batching-" + stem);
        model = live_model(str(spec.get("model") or "claude-cc/haiku"));
    } else {
        mock = KeyedMock(model_name="mockllm", responder=make_responder(data));
        model = mock;
    }

    err = "";
    rep = "";
    t0 = time.perf_counter();
    try {
        rep = str(mod.run(str(data.get("task") or ""), model, "", {str(data["input"]): items}));
    } except Exception as e {
        err = (type(e).__name__ + ": " + str(e))[:500];
    }
    latency = time.perf_counter() - t0;

    outputs: list[str] = [];
    if os.path.exists("outputs.json") {
        outputs = [str(o) for o in list(json.load(open("outputs.json", encoding="utf-8")))];
    }
    marks = score(outputs, gold, dict(data.get("verify") or {}));
    nodes: list[str] = [];
    prog = os.environ.get("AGIR_PROGRESS") or "";
    if prog and os.path.exists(prog) {
        nodes = [str(json.loads(l).get("node")) for l in open(prog, encoding="utf-8") if l.strip()];
    }

    calls: dict[str, any] = {};
    tokens: dict[str, any] = {};
    if mock is not None {
        # distinct inputs per slot: a fan-out over N distinct items must show N
        # here; fewer means siblings were handed the same item
        seen_args: dict[str, list[str]] = {};
        for e in list(mock.arg_log) {
            s = str(e["slot"]);
            if s not in seen_args { seen_args[s] = []; }
            seen_args[s].append(json.dumps(e["args"], sort_keys=True));
        }
        calls = {"total": mock.total_calls(), "by_slot": dict(mock.calls_by_slot),
                 "distinct_args_by_slot": {s: len(set(v)) for (s, v) in seen_args.items()},
                 "arg_log": list(mock.arg_log)};
        tokens = {"estimated": True,
                  "prompt": sum([_tok(p) for p in mock.prompts]) + sum([_tok(_schema_text(sp)) for sp in mock.seen]),
                  "completion": sum([_tok(r) for r in mock.replies])};
    } else {
        o = read_obs(obs);
        calls = {"total": o["calls"], "errors": o["errors"]};
        tokens = {"estimated": False, "prompt": o["prompt_tokens"], "completion": o["completion_tokens"],
                  "cache_read": o["cache_read_tokens"], "cache_creation": o["cache_creation_tokens"],
                  "model_ms_sum": o["duration_ms"]};
    }
    return {
        "fixture": stem, "size": size, "run": int(spec.get("run") or 0), "mode": mode,
        "model": "KeyedMock (dry)" if mock is not None else str(spec.get("model")),
        "batch_flag": str(os.environ.get("SIGIL_BATCH") or ""), "k": str(os.environ.get("SIGIL_BATCH_K") or ""),
        "lowered_sha12": digest, "cpu_count": os.cpu_count(),
        "calls": calls, "tokens": tokens, "latency_s": round(latency, 3),
        "accuracy": (sum([1 for m in marks if m]) / len(marks)) if marks else (None if not gold else 0.0),
        # The sibling walker turns a worker exception into this text instead of
        # failing the run, so a run can finish "cleanly" with every item failed.
        "worker_errors": len([o for o in outputs if o.startswith("spawn worker error")]),
        "correct": marks, "outputs": outputs, "gold": gold, "nodes": nodes,
        # batched runs: the module's own totals (_BATCH_STATS) and the fallback
        # log it wrote (SIGIL_BATCH_LOG, set per run by run_eval); empty unbatched
        "batch": _batch_metrics(mod),
        "report": rep[:500], "error": err
    };
}

with entry:__main__ {
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:];
    spec = _load_json(args[0]);
    res = calibrate(spec) if str(spec.get("mode")) == "calibrate" else run_program(spec);
    with open(str(spec["out"]), "w", encoding="utf-8") as fh {
        fh.write(json.dumps(res, indent=1) + "\n");
    }
    print(json.dumps({k: res.get(k) for k in ["fixture", "size", "mode", "calls", "latency_s", "accuracy", "error"]}));
}
