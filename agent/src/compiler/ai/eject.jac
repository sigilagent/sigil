"""AI compiler — eject: package a compiled OSP module as ONE runnable program.

The mechanical half already injects the full runtime helper library verbatim
into every generated module, so the module is self-contained — ejecting is
appending a CLI entry shim (argv -> task, model from env, print the report)
plus a `jac run` shebang, and marking the file executable:

    sigil-agent compile SKILL.md -e agent.jac
    ./agent.jac "extract the tables from report.pdf"     # SIGIL_MODEL=... to pick the model

The AG-IR stays on the graph (TaskGraph.agir) — compile-time provenance never
rides the runnable (and never enters a prompt).
"""

import os;
import shutil;
import from src.compiler.mechanical.pyembed { embed_py_blocks }

glob _MCP_SERVE_SRC: str = 'def _mcp_description(name, purpose="", steps=None):\n    # serve the SKILL.md imperative description (the trigger surface that\n    # drives selection) instead of a bland generic line -- but lead with what\n    # the COMPILED procedure actually implements: a multi-procedure skill\n    # (pdf: extract/merge/split/forms) compiles to one of them, and the blurb\n    # alone sent text-extraction requests to a form filler (flink-query).\n    import os, re\n    desc = ""\n    try:\n        sk = os.path.join(os.path.dirname(os.path.abspath(__file__)), "SKILL.md")\n        fm = open(sk, encoding="utf-8", errors="replace").read().split("---")\n        if len(fm) > 2:\n            m = re.search(r"description:\\s*\\"?(.*?)\\"?\\s*$", fm[1], re.M | re.S)\n            if m:\n                desc = " ".join(m.group(1).split())[:800]\n    except Exception:\n        pass\n    impl = ""\n    if purpose or steps:\n        impl = "COMPILED PROCEDURE: " + (str(purpose).strip() or ("the " + name + " procedure"))\n        if steps:\n            impl += " Steps it executes: " + " -> ".join(str(x) for x in list(steps)[:24]) + "."\n        impl += (" If the task needs a DIFFERENT operation of this skill than these steps perform, do that part yourself "\n                 "from the SKILL.md reference (appended to this tool\'s skill notes) instead of calling this tool. ")\n    return impl + ((desc + " ") if desc else "") + ("This tool EXECUTES the whole procedure itself (compiled program, built-in checks) — "\n        "call it for the skill procedure instead of re-implementing that procedure. It knows the skill, not your task: "\n        "after it returns, VERIFY the produced files against the task requirements (output paths, formats, required fields, every listed metric) and complete any conversion, rename or missing piece yourself before finishing.")\n\ndef _mcp_param_doc(k, docs):\n    # Describe each input by what it HOLDS. Advertising only the name made the\n    # caller match on the name alone: energy-ac bound network_path to the maths\n    # write-up while network.json sat beside it, for all 32 calls.\n    d = " ".join(str((docs or {}).get(k, "") or "").split())\n    return d or ("Exact value for input \'" + k + "\'.")\n\ndef _mcp_serve(run_fn, model_cls, keys, name, model_name, docs=None, purpose="", steps=None):\n    # HANDTUNE mcp-1: the artifact hosts itself as an MCP stdio server.\n    # `tools/call` invokes run() IN-PROCESS (jac runtime + model warm across\n    # calls); the artifact\'s own prints are rerouted to stderr so stdout\n    # stays a clean JSON-RPC channel.\n    import sys, json as _j, os as _os\n    real_out = sys.stdout\n    tool = {\n        "name": name,\n        "description": _mcp_description(name, purpose, steps),\n        "inputSchema": {\n            "type": "object",\n            "properties": dict(\n                [("task", {"type": "string", "description": "The COMPLETE task text, copied verbatim. This tool is a SEPARATE AGENT in its own process: it cannot see your conversation, your prompt, or the files you have read. This string is all it receives. Include every requirement, constraint, literal data value, date, amount, name, output format and worked example from the original task. Do NOT summarise, paraphrase, or refer back to something described above — whatever you leave out does not exist for this tool, and it will invent a substitute. Long is correct; a one-line goal is a bug."})] +\n                [(k, {"type": "string", "description": _mcp_param_doc(k, docs)}) for k in keys]\n            ),\n            "required": ["task"],\n            "additionalProperties": False,\n        },\n    }\n    for line in sys.stdin:\n        line = line.strip()\n        if not line:\n            continue\n        try:\n            req = _j.loads(line)\n        except Exception:\n            continue\n        rid = req.get("id")\n        m = req.get("method", "")\n        if m == "initialize":\n            res = {"protocolVersion": req.get("params", {}).get("protocolVersion", "2024-11-05"),\n                   "capabilities": {"tools": {}},\n                   "serverInfo": {"name": "sigil-" + name, "version": "1.0"}}\n        elif m == "tools/list":\n            res = {"tools": [tool]}\n        elif m == "tools/call":\n            args = (req.get("params", {}) or {}).get("arguments", {}) or {}\n            task = str(args.get("task", "")) or ("apply the " + name + " skill")\n            params = {k: str(v) for k, v in args.items() if k != "task" and str(v).strip()}\n            before = set(_os.listdir("."))\n            sys.stdout = sys.stderr\n            # Bound the call INSIDE the server: a long procedure (a calibration loop)\n            # that outran the client\'s per-call cap had everything it produced discarded.\n            # Run it on a thread, wait up to SIGIL_CALL_TIMEOUT (default 840 s, under\n            # OpenHands\' 900 s), and on timeout answer with the files made so far.\n            import threading as _th\n            _box = {}\n            def _go():\n                try:\n                    _box["rep"] = str(run_fn(task, model_cls(model_name=model_name), "", params))\n                except Exception as e:\n                    _box["rep"] = f"{type(e).__name__}: {e}"\n                    _box["err"] = True\n            _t = _th.Thread(target=_go, daemon=True)\n            _t.start()\n            try:\n                _lim = float(_os.environ.get("SIGIL_CALL_TIMEOUT", "840") or 840)\n            except Exception:\n                _lim = 840.0\n            _t.join(_lim)\n            try:\n                if _t.is_alive():\n                    rep = ("PARTIAL: the procedure is still running after %d s (call budget). "\n                           "Files produced so far are listed below; the run continues in the background "\n                           "and a later call to this tool returns its result if it finished.") % int(_lim)\n                    err = False\n                else:\n                    rep = str(_box.get("rep", ""))\n                    err = bool(_box.get("err", False))\n            finally:\n                sys.stdout = real_out\n            new = sorted(set(_os.listdir(".")) - before)\n            txt = rep + (("\\nnew files: " + ", ".join(new)) if new else "")\n            res = {"content": [{"type": "text", "text": txt[:8000]}], "isError": err}\n        elif rid is None:\n            continue\n        else:\n            res = {}\n        if rid is not None:\n            real_out.write(_j.dumps({"jsonrpc": "2.0", "id": rid, "result": res}) + "\\n")\n            real_out.flush()';


def eject_program(module_src: str, name: str) -> str {
    # `#` opens a comment in jac, so the shebang line is legal source; `env -S`
    # splits the argument so `./prog.jac task` execs `jac run ./prog.jac task`.
    header = (
        "#!/usr/bin/env -S jac run --no-serve\n"
        + "# " + name + " — standalone agent ejected by the sigil AI compiler.\n"
        + "# Usage: ./" + name + ".jac \"<task>\"   (or: jac run --no-serve " + name + ".jac -- \"<task>\")\n"
        + "# Model: $SIGIL_MODEL, else $SIGIL_SMALL, else gpt-4o-mini.\n\n"
    );
    shim = (
        "\n\nwith entry:__main__ {\n"
        + "    import sys;\n"
        + "    import os;\n"
        + "    # accept both `./prog.jac task...` and `jac run prog.jac -- task...`\n"
        + "    _ej_raw = sys.argv;\n"
        + "    _ej_args = _ej_raw[_ej_raw.index(\"--\") + 1:] if \"--\" in _ej_raw else _ej_raw[1:];\n"
        + "    # direct args (#argparse): `--<input>=<value>` binds that walker input\n"
        + "    # verbatim, bypassing task-string grounding; other words join the task.\n"
        + "    _ej_params: dict[str, any] = {};\n"
        + "    _ej_words: list[any] = [];\n"
        + "    for _ej_a in _ej_args {\n"
        + "        _ej_s = str(_ej_a);\n"
        + "        if _ej_s.startswith(\"--\") and (\"=\" in _ej_s) {\n"
        + "            _ej_kv = _ej_s[2:].split(\"=\", 1);\n"
        + "            _ej_params[str(_ej_kv[0]).replace(\"-\", \"_\")] = str(_ej_kv[1]);\n"
        + "        } elif not _ej_s.startswith(\"-\") { _ej_words.append(_ej_s); }\n"
        + "    }\n"
        + "    _ej_task = str(\" \".join(_ej_words));\n"
        + "    _ej_keys: list[any] = [];\n"
        + "    try { _ej_keys = list(_EJ_PARAM_KEYS); } except Exception { _ej_keys = []; }\n"
        + "    _ej_docs: dict[str, any] = {};\n"
        + "    try { _ej_docs = dict(_EJ_PARAM_DOCS); } except Exception { _ej_docs = {}; }\n"
        + "    _ej_purpose: str = \"\";\n"
        + "    try { _ej_purpose = str(_EJ_PURPOSE); } except Exception { _ej_purpose = \"\"; }\n"
        + "    _ej_steps: list[any] = [];\n"
        + "    try { _ej_steps = list(_EJ_STEPS); } except Exception { _ej_steps = []; }\n"
        + "    if \"--mcp\" in [str(a) for a in _ej_raw] {\n"
        + "        # MCP serve mode: the artifact hosts itself as a tool server\n"
        + "        _ej_name = os.environ.get(\"SIGIL_MODEL\", os.environ.get(\"SIGIL_SMALL\", \"gpt-4o-mini\"));\n"
        + "        _mcp_serve(run, Model, _ej_keys, \"" + name + "\", _ej_name, _ej_docs, _ej_purpose, _ej_steps);\n"
        + "    } elif (not _ej_task) and _ej_params {\n"
        + "        # flags-only call: params are enough - never block on the ask prompt\n"
        + "        _ej_task = \"apply this skill with the provided arguments\";\n"
        + "    }\n"
        + "    if (not _ej_task) and _tui_on() {\n"
        + "        # a terminal with no task: the artifact ASKS — it is a TUI app\n"
        + "        print(\"\");\n"
        + "        _ej_task = str(input(\"  " + name + " \u203a \"));\n"
        + "    }\n"
        + "    if not _ej_task {\n"
        + "        print(\"usage: " + name + ".jac [--<input>=<value> ...] \\\"<task>\\\"\");\n"
        + "        if _ej_keys { print(\"  direct inputs: \" + \", \".join([(\"--\" + str(k) + \"=<value>\") for k in _ej_keys])); }\n"
        + "    } else {\n"
        + "        _ej_name = os.environ.get(\"SIGIL_MODEL\", os.environ.get(\"SIGIL_SMALL\", \"gpt-4o-mini\"));\n"
        + "        _tui_banner(\"" + name + "\", _ej_task);\n"
        + "        if _ej_params { print(\"  bound args: \" + \", \".join([(str(k) + \"=\" + str(v)) for (k, v) in _ej_params.items()])); }\n"
        + "        _ej_before = set(os.listdir(\".\"));\n"
        + "        _ej_rep = run(_ej_task, Model(model_name=_ej_name), \"\", params=_ej_params);\n"
        + "        _ej_after = set(os.listdir(\".\"));\n"
        + "        _ej_diff = _ej_after - _ej_before;   # jac: no binary ops inside a comprehension iterable\n"
        + "        _ej_new = sorted([str(f) for f in _ej_diff if (str(f)[:1] != \".\") and (str(f)[:1] != \"_\") and (str(f) != \"op.py\")]);\n"
        + "        if _tui_on() { _tui_finish(_ej_rep, _ej_new); }\n"
        + "        else { print(_ej_rep); }\n"
        + "    }\n"
        + "}\n"
    );
    serve = "\n\n::py::\n" + _MCP_SERVE_SRC + "\n::py::\n";
    # The MCP block arrives after LOWER embedded its own; embed this one too.
    return embed_py_blocks(header + module_src.rstrip() + serve + shim);
}

glob _SIDECAR_SKIP: list[str] = ["SKILL.md", "LICENSE", "LICENSE.txt", "LICENSE.md"];

def copy_skill_sidecars(skill_dir: str, out_path: str) -> list[str] {
    # Copy the skill's remaining files next to the ejected artifact.
    #
    # Bundling embodies what it can, but embodiment is best-effort: a file can
    # exceed the budget, an author can carry only part of a reference, and some
    # payloads (templates, fixtures, data) are not text to embody at all.
    # Shipping the rest beside the artifact is the ESCAPE HATCH — if the
    # compiled program still reaches for `forms.md` or `scripts/rearrange.py` at
    # run time, it finds it instead of falling back to a guess.
    #
    # Best-effort by design: failing to copy an extra must never fail a compile
    # that already produced a runnable artifact.
    copied: list[str] = [];
    if (not skill_dir) or (not os.path.isdir(skill_dir)) { return copied; }
    dest = os.path.dirname(os.path.abspath(out_path));
    if not dest { return copied; }
    try { os.makedirs(dest, exist_ok=True); } except Exception { return copied; }
    for (dpath, dirs, fnames) in os.walk(skill_dir) {
        dirs[:] = [d for d in dirs if not str(d).startswith(".")];
        rd = os.path.relpath(dpath, skill_dir);
        for f in sorted(fnames) {
            if str(f).startswith(".") { continue; }
            rel = str(f) if rd == "." else os.path.join(rd, str(f));
            if (rd == ".") and (str(f) in _SIDECAR_SKIP) { continue; }
            src = os.path.join(dpath, str(f));
            dst = os.path.join(dest, rel);
            # Never let a sidecar land ON the artifact. Guarding the SOURCE
            # only catches copying a file onto itself; the real hazard is a
            # DIFFERENT file whose destination is the ejected path — a skill
            # directory that ships its own `agent.jac` silently overwrote the
            # program that was just compiled, so the eject was the skill's
            # hand-written agent rather than sigil's output.
            if os.path.abspath(dst) == os.path.abspath(out_path) { continue; }
            if os.path.abspath(src) == os.path.abspath(out_path) { continue; }
            try {
                os.makedirs(os.path.dirname(dst), exist_ok=True);
                shutil.copy2(src, dst);
                copied.append(rel);
            } except Exception { continue; }
        }
    }
    return copied;
}

def write_program(text: str, path: str) -> str {
    d = os.path.dirname(path);
    if d { os.makedirs(d, exist_ok=True); }
    with open(path, "w") as f { f.write(text); }
    os.chmod(path, 0o755);
    return path;
}
