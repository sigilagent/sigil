"""The Studio editor's backend: gate, save, run and agent edits on an AG-IR that
the browser holds.

The editor (web/builder/) keeps the document; nothing here stores a draft. The
browser sends the whole text with every request, and what comes back is a
verdict, a saved version, a run's trace or an edited text.

    gate_report   COMPILE + G4 + G2_OVERLOAD on a text: the `gate` verb's checks
    save          gate, then register as the next version of its `name`
    run_*         a detached `api solve` job; the compiled agent appends one line
                  per node it enters to $AGIR_PROGRESS, which is the live trace
    edit_*        a detached job where an authoring agent (the built-in Claude
                  Code runner or any ACP agent) edits the text as `agent.ir` in a
                  scratch workspace, running `sigil gate` until it passes

Jobs live in $SIGIL_HOME/builder/<id>/ and the page polls *_status. The chat's
own agent edits the canvas too, without a job: see the agir_* tools in
src/chat_agent.jac, which call gate_report here.
"""

import os;
import re;
import json;
import time;
import uuid;
import shutil;
import subprocess;
import from .sigil_runtime { sigil_home, _jac_bin, entry_script, project_root, repo_root }
import from .sigil_api { child_env, JSON_MARKER }

glob EDIT_TURNS: int = 60;

# The name sigil files an AG-IR under: its frontmatter `name`, slugged.
def agir_name(agir: str) -> str {
    for line in str(agir).splitlines() {
        s = line.strip();
        if s.startswith("name:") {
            raw = s.split(":", 1)[1].strip().strip("\"").strip("'");
            return re.sub(r"[^a-z0-9_]+", "_", raw.lower()).strip("_") or "untitled_agent";
        }
    }
    return "untitled_agent";
}

# The compile oracle on one text: {ok, report}. The `gate` verb prints this
# report, so the editor, the chat's tools and an authoring agent running
# `sigil gate` all judge an AG-IR the same way.
def gate_report(ir_src: str, name: str = "") -> dict[str, any] {
    import from .compiler.ai.gates { compile_gate, gate_type_unification, det_overloaded }
    import from .compiler.ai.author_direct { _views_from_ir }
    gname = name or agir_name(ir_src);
    try {
        gv = compile_gate(ir_src, gname);
    } except Exception as e {
        return {"ok": False, "report": "gate: FAILED\n" + str(e)[:2000]};
    }
    if not gv.ok {
        return {"ok": False, "report": "gate: FAILED\n" + str(gv.errors)};
    }
    g9 = gate_type_unification(ir_src);
    if g9 {
        return {"ok": False, "report": "gate: FAILED  (COMPILE ok, G4 found " + str(len(g9)) + " issue(s))\n"
                                       + "\n".join(["  - " + str(i) for i in g9])};
    }
    (wf, vb) = _views_from_ir(ir_src);
    det = det_overloaded(wf);
    if det {
        return {"ok": False, "report": "gate: FAILED  (G2_OVERLOAD: mega-slot lumping, " + str(len(det)) + " node(s))\n"
                                       + "\n".join(["  - " + str(d) for d in det])};
    }
    return {"ok": True, "report": "gate: ok  (" + str(len(gv.module_src.splitlines())) + " lines lowered)"};
}

# Gate, then register as the next version of `name`. A failing gate saves nothing.
def save(agir: str) -> dict[str, any] {
    import from .sigil_api_dispatch { api_dispatch }
    g = gate_report(agir);
    if not g["ok"] { return {"ok": False, "gate": g, "error": "the gate failed; nothing was saved"}; }
    r: dict[str, any] = dict(api_dispatch("register_skill", {"source": agir, "kind": "agir"}));
    if not r.get("ok", True) {
        return {"ok": False, "gate": g, "error": str(r.get("error") or "Sigil refused the skill")};
    }
    d: dict[str, any] = dict(r.get("data") or {});
    if d.get("error") { return {"ok": False, "gate": g, "error": str(d["error"])}; }
    return {"ok": True, "gate": g, "signature": str(d.get("signature") or agir_name(agir)),
            "version": int(d.get("version") or 1)};
}

# ------------------------------------------------------------------ jobs

def _root() -> str {
    d = os.path.join(sigil_home(), "builder");
    os.makedirs(d, exist_ok=True);
    return d;
}

def _dir(job: str) -> str {
    # Job ids are ours; refuse anything else so a request cannot name a path.
    if not re.fullmatch(r"[0-9]{10,16}-[0-9a-f]{6}", str(job)) { return ""; }
    return os.path.join(_root(), str(job));
}

def _new_job(kind: str, meta: dict[str, any]) -> tuple[str, str] {
    job = str(int(time.time() * 1000)) + "-" + uuid.uuid4().hex[:6];
    d = os.path.join(_root(), job);
    os.makedirs(d, exist_ok=True);
    m: dict[str, any] = {**meta, "kind": kind, "job": job, "started": time.time()};
    _write(os.path.join(d, "job.json"), json.dumps(m));
    return (job, d);
}

def _write(path: str, text: str) -> None {
    tmp = path + ".tmp";
    with open(tmp, "w", encoding="utf-8") as f { f.write(text); }
    os.replace(tmp, path);
}

def _read(path: str) -> str {
    try {
        with open(path, encoding="utf-8", errors="replace") as f { return str(f.read()); }
    } except Exception { return ""; }
}

def _json(path: str) -> dict[str, any] {
    try { return dict(json.loads(_read(path) or "{}")); } except Exception { return {}; }
}

# A detached `jac run main.jac -- <args>`: its output goes to out.txt and its
# exit code to `exit`, so the job outlives the request and the server.
def _spawn(d: str, args: list[str], extra_env: dict[str, str]) -> dict[str, any] {
    env = child_env();
    for k in extra_env { env[k] = extra_env[k]; }
    argv = [_jac_bin(), "run", "--no-serve", entry_script(), "--"] + args;
    script = "\"$@\" >\"$0/out.txt\" 2>&1; echo $? >\"$0/exit\"";
    try {
        subprocess.Popen(["sh", "-c", script, d] + argv, cwd=project_root(), env=env,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True);
    } except Exception as e {
        return {"ok": False, "error": "could not start the job: " + str(e)[:200]};
    }
    return {"ok": True};
}

def _done(d: str) -> tuple[bool, int] {
    ex = _read(os.path.join(d, "exit")).strip();
    return (ex != "", int(ex) if ex.lstrip("-").isdigit() else -1);
}

def _payload(out: str) -> dict[str, any] {
    if JSON_MARKER not in out { return {"ok": False, "error": "no reply from Sigil:\n" + out[-1500:]}; }
    tail = out.split(JSON_MARKER, 1)[1].strip();
    try { return dict(json.loads(tail.splitlines()[0])); }
    except Exception as e { return {"ok": False, "error": "unreadable reply from Sigil: " + str(e)}; }
}

# ------------------------------------------------------------------ run

def run_start(signature: str, task: str) -> dict[str, any] {
    if not str(signature).strip() { return {"ok": False, "error": "save the agent before running it"}; }
    if not str(task).strip() { return {"ok": False, "error": "give the run a task"}; }
    (job, d) = _new_job("run", {"signature": signature, "task": task});
    progress = os.path.join(d, "progress.jsonl");
    _write(progress, "");
    s = _spawn(d, ["api", "solve", json.dumps({"task": task, "skill": signature})], {"AGIR_PROGRESS": progress});
    if not s["ok"] { return s; }
    return {"ok": True, "job": job};
}

def run_status(job: str) -> dict[str, any] {
    d = _dir(job);
    if (not d) or (not os.path.isdir(d)) { return {"ok": False, "error": "no such run"}; }
    trace: list[str] = [];
    for ln in _read(os.path.join(d, "progress.jsonl")).splitlines() {
        try { trace.append(str(json.loads(ln)["node"])); } except Exception { }
    }
    (done, code) = _done(d);
    out: dict[str, any] = {"ok": True, "done": done, "trace": trace, "result": "", "succeeded": False, "log": ""};
    if done {
        p = _payload(_read(os.path.join(d, "out.txt")));
        data: dict[str, any] = dict(p.get("data") or {});
        out["result"] = str(data.get("result") or p.get("error") or "");
        out["log"] = str(data.get("trace") or "")[-4000:];
        out["succeeded"] = bool(p.get("ok")) and ("DONE ok" in str(data.get("trace") or ""));
    }
    return out;
}

# ------------------------------------------------------------------ agent edits

# Who may edit: the built-in Claude Code runner and the ACP agents Sigil knows.
# The browser may pick only from this list, so a request never names a command.
def agents() -> dict[str, any] {
    import from .sigil_acp { author_agents, author_spec }
    return {"ok": True, "current": author_spec(), "agents": author_agents()};
}

def _known(spec: str) -> bool {
    import from .sigil_acp { author_agents }
    return spec in [str(a.get("spec") or "") for a in author_agents() if a.get("available")];
}

def edit_start(agir: str, message: str, transcript: list[any], engine: str, selected: str = "") -> dict[str, any] {
    if not str(message).strip() { return {"ok": False, "error": "say what to change"}; }
    if not _known(str(engine)) { return {"ok": False, "error": "unknown or unavailable agent: " + str(engine)}; }
    (job, d) = _new_job("edit", {"engine": engine, "selected": str(selected or ""), "name": agir_name(agir)});
    _write(os.path.join(d, "request.json"), json.dumps({
        "agir": str(agir), "message": str(message), "selected": str(selected or ""),
        "transcript": [dict(t) for t in list(transcript or [])[-12:] if isinstance(t, dict)]
    }));
    _write(os.path.join(d, "events.jsonl"), "");
    s = _spawn(d, ["api", "console", json.dumps({"op": "builder_edit_run", "args": {"job": job}})], {});
    if not s["ok"] { return s; }
    return {"ok": True, "job": job};
}

def _brief(name: str, message: str, selected: str, transcript: list[any], gate: str) -> str {
    talk: list[str] = [];
    for t in transcript {
        who = "Person" if str(t.get("role")) == "user" else "You";
        text = str(t.get("text") or "").strip();
        if text { talk.append(who + ": " + text[:1200]); }
    }
    return (
        "You are editing an AG-IR (a Sigil agent's typed graph) together with a person in Sigil Studio. "
        + "They see `agent.ir` drawn as a graph on a canvas, and your edit lands there when you finish.\n\n"
        + "Before your first edit, read `writing-agir/SKILL.md` (how an AG-IR is written) and "
        + "`agir-template.md` (its exact YAML shape).\n\n"
        + (("The conversation so far:\n" + "\n".join(talk) + "\n\n") if talk else "")
        + (("On the canvas they have selected the step `" + selected + "`.\n\n") if selected else "")
        + "Their request:\n" + str(message).strip() + "\n\n"
        + "Make the change by editing `agent.ir` only. Change what the request needs and nothing else: "
        + "keep the other steps, their ids and the `studio:` block (canvas positions) as they are; a step "
        + "you add needs no position. After every edit run\n\n"
        + "    " + _sigil_bin() + " gate agent.ir " + name + "\n\n"
        + "and keep going until it prints `gate: ok`. "
        + ("Right now the gate says:\n" + gate + "\n\n" if gate else "\n\n")
        + "If the request is a question rather than a change, answer it and leave the file alone. "
        + "End with a short reply to the person (two to four sentences) saying what you changed and why."
    );
}

def _sigil_bin() -> str {
    import from .compiler.ai.repair { _sigil_bin as sb }
    return sb();
}

def _stage(work: str, agir: str) -> None {
    os.makedirs(os.path.join(work, "writing-agir"), exist_ok=True);
    contracts = os.path.join(repo_root(), "contracts");
    shutil.copy(os.path.join(contracts, "writing-agir", "SKILL.md"), os.path.join(work, "writing-agir", "SKILL.md"));
    for ref in ["agir-template.md", "agir-standard.md", "agir-primitives.md"] {
        src = os.path.join(contracts, ref);
        if os.path.exists(src) { shutil.copy(src, os.path.join(work, ref)); }
    }
    _write(os.path.join(work, "agent.ir"), agir);
}

# Runs in the detached `api console builder_edit_run` child.
def edit_run(job: str) -> dict[str, any] {
    import from .sigil_acp { author_run }
    import from .sigil_claude_cc { AUTHOR }
    d = _dir(job);
    if (not d) or (not os.path.isdir(d)) { return {"ok": False, "error": "no such edit"}; }
    meta = _json(os.path.join(d, "job.json"));
    req = _json(os.path.join(d, "request.json"));
    before = str(req.get("agir") or "");
    name = agir_name(before);
    work = os.path.join(d, "work");
    events = os.path.join(d, "events.jsonl");
    out: dict[str, any] = {"ok": False, "reply": "", "agir": before, "changed": False, "gate": None, "error": ""};
    def on_event(u: any) -> None {
        # The canvas shows what the agent is doing: each tool call as it starts.
        try {
            if str(u.get("sessionUpdate") or "") != "tool_call" { return; }
            rec = {"title": str(u.get("title") or u.get("kind") or "tool")[:160], "kind": str(u.get("kind") or ""),
                   "at": time.time()};
            with open(events, "a", encoding="utf-8") as f { f.write(json.dumps(rec) + "\n"); }
        } except Exception { }
    }
    try {
        _stage(work, before);
        g0 = gate_report(before, name) if before.strip() else {"ok": False, "report": ""};
        prompt = _brief(name, str(req.get("message") or ""), str(req.get("selected") or ""),
                        list(req.get("transcript") or []), "" if g0["ok"] else str(g0["report"]));
        r: dict[str, any] = dict(author_run(prompt=prompt, cwd=work, max_turns=EDIT_TURNS, persona=AUTHOR,
                                            model=os.getenv("SIGIL_CLAUDE_FRONTIER", "claude-cc/opus"),
                                            spec=str(meta.get("engine") or ""), on_event=on_event));
        after = _read(os.path.join(work, "agent.ir"));
        out["reply"] = str(r.get("result") or "").strip();
        out["agent"] = str(r.get("agent") or meta.get("engine") or "");
        out["turns"] = r.get("num_turns");
        out["denied"] = list(r.get("denied") or []);
        if after.strip() and after != before {
            out["agir"] = after;
            out["changed"] = True;
            out["gate"] = gate_report(after, name);
        }
        out["ok"] = True;
    } except Exception as e {
        out["error"] = str(e)[:600];
    } finally {
        shutil.rmtree(work, ignore_errors=True);
    }
    _write(os.path.join(d, "result.json"), json.dumps(out));
    return out;
}

def edit_status(job: str, since: int = 0) -> dict[str, any] {
    d = _dir(job);
    if (not d) or (not os.path.isdir(d)) { return {"ok": False, "error": "no such edit"}; }
    lines = [ln for ln in _read(os.path.join(d, "events.jsonl")).splitlines() if ln.strip()];
    evs: list[any] = [];
    for ln in lines[int(since or 0):] {
        try { evs.append(json.loads(ln)); } except Exception { }
    }
    (done, code) = _done(d);
    res = _json(os.path.join(d, "result.json"));
    out: dict[str, any] = {"ok": True, "done": done, "events": evs, "count": len(lines),
                           "engine": str(_json(os.path.join(d, "job.json")).get("engine") or "")};
    if done {
        if res {
            out["result"] = res;
        } else {
            tail = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", _read(os.path.join(d, "out.txt")))[-1200:];
            out["result"] = {"ok": False, "error": "the edit stopped without a result (exit " + str(code) + "):\n" + tail,
                             "changed": False, "reply": ""};
        }
    }
    return out;
}
