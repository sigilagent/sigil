impl eject_program(module_src: str, name: str) -> str {
    header = (
        "#!/usr/bin/env -S jac run --no-serve\n"
        + "# "
        + name
        + " — standalone agent ejected by the sigil AI compiler.\n"
        + "# Usage: ./"
        + name
        + ".jac \"<task>\"   (or: jac run --no-serve "
        + name
        + ".jac -- \"<task>\")\n"
        + "# Model: $SIGIL_MODEL, else $SIGIL_SMALL, else gpt-4o-mini.\n\n"
    );
    shim = (
        "\n\nwith entry:__main__ {\n"
        + "    import sys;\n"
        + "    import os;\n"
        + "    # accept both `./prog.jac task...` and `jac run prog.jac -- task...`\n"
        + "    _ej_raw = sys.argv;\n"
        + "    _ej_args = _ej_raw[_ej_raw.index(\"--\") + 1:] if \"--\" in _ej_raw else "
            "_ej_raw[1:];\n"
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
        + "        _ej_name = os.environ.get(\"SIGIL_MODEL\", os.environ.get(\"SIGIL_SMALL\", "
            "\"gpt-4o-mini\"));\n"
        + "        _mcp_serve(run, Model, _ej_keys, \""
        + name
        + "\", _ej_name, _ej_docs, _ej_purpose, _ej_steps);\n"
        + "    } elif (not _ej_task) and _ej_params {\n"
        + "        # flags-only call: params are enough - never block on the ask prompt\n"
        + "        _ej_task = \"apply this skill with the provided arguments\";\n"
        + "    }\n"
        + "    if (not _ej_task) and _tui_on() {\n"
        + "        # a terminal with no task: the artifact ASKS — it is a TUI app\n"
        + "        print(\"\");\n"
        + "        _ej_task = str(input(\"  "
        + name
        + " \u203a \"));\n"
        + "    }\n"
        + "    if not _ej_task {\n"
        + "        print(\"usage: "
        + name
        + ".jac [--<input>=<value> ...] \\\"<task>\\\"\");\n"
        + "        if _ej_keys { print(\"  direct inputs: \" + \", \".join([(\"--\" + str(k) + "
            "\"=<value>\") for k in _ej_keys])); }\n"
        + "    } else {\n"
        + "        _ej_name = os.environ.get(\"SIGIL_MODEL\", os.environ.get(\"SIGIL_SMALL\", "
            "\"gpt-4o-mini\"));\n"
        + "        _tui_banner(\""
        + name
        + "\", _ej_task);\n"
        + "        if _ej_params { print(\"  bound args: \" + \", \".join([(str(k) + \"=\" + "
            "str(v)) for (k, v) in _ej_params.items()])); }\n"
        + "        _ej_before = set(os.listdir(\".\"));\n"
        + "        _ej_rep = run(_ej_task, Model(model_name=_ej_name), \"\", params=_ej_params);\n"
        + "        _ej_after = set(os.listdir(\".\"));\n"
        + "        _ej_diff = _ej_after - _ej_before;   # jac: no binary ops inside a "
            "comprehension iterable\n"
        + "        _ej_new = sorted([str(f) for f in _ej_diff if (str(f)[:1] != \".\") and "
            "(str(f)[:1] != \"_\") and (str(f) != \"op.py\")]);\n"
        + "        if _tui_on() { _tui_finish(_ej_rep, _ej_new); }\n"
        + "        else { print(_ej_rep); }\n"
        + "    }\n"
        + "}\n"
    );
    serve = "\n\n::py::\n" + _MCP_SERVE_SRC + "\n::py::\n";
    return embed_py_blocks(header + module_src.rstrip() + serve + shim);
}

impl write_program(text: str, path: str) -> str {
    d = os.path.dirname(path);
    if d {
        os.makedirs(d, exist_ok=True);
    }
    with open(path, "w", encoding="utf-8") as f {
        f.write(text);
    }
    os.chmod(path, 0o755);
    return path;
}
