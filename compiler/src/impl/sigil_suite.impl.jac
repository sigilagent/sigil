impl _write(text: str, name: str = "greet.agir") -> str {
    d = tempfile.mkdtemp(prefix="sigil_test_");
    p = os.path.join(d, name);
    with open(p, "w", encoding="utf-8") as f {
        f.write(text);
    }
    return p;
}

impl _run(argv: list[str]) -> tuple[int, str, str] {
    out = io.StringIO();
    err = io.StringIO();
    with contextlib.redirect_stdout(out) {
        with contextlib.redirect_stderr(err) {
            rc = main(argv);
        }
    }
    return (rc, out.getvalue(), err.getvalue());
}

impl test_check_passes_a_sound_agir_on_every_target -> None {
    r = check_report(LEAN_GOOD, "", [], jac_available());
    assert r["ok"], r["report"];
    assert r["report"].startswith("gate: ok");
    assert sorted([str(t["target"]) for t in r["targets"]]) == [
        "adk",
        "jac",
        "maf",
        "openai-agents",
    ];
    for t in r["targets"] {
        assert t["ok"], str(t);
    }
}

impl test_check_stops_at_the_gate_when_the_agir_is -> None {
    bad = check_report(LEAN_GOOD.replace("to: finish", "to: nowhere"), "", [], jac_available());
    assert not bad["ok"];
    assert "FAILED" in bad["report"];
    assert bad["targets"] == [];
}

impl test_check_without_a_type_check_still_gates_and -> None {
    r = gate_report(LEAN_GOOD, "greet_user", False);
    assert r["ok"], r["report"];
    assert "not type-checked" in r["report"];
    assert not gate_report(
        LEAN_GOOD.replace("to: finish", "to: nowhere"), "greet_user", False
    )["ok"];
}

impl test_the_check_verb_exit_0_ok_1_failed_2_bad -> None {
    good = _write(LEAN_GOOD);
    (rc, out, err) = _run(["check", good, "--target", "adk"]);
    assert rc == 0, out + err;
    assert "target adk: ok" in out;
    assert "target maf" not in out;
    (rc, out, err) = _run(["check", _write(LEAN_GOOD.replace("to: finish", "to: nowhere"))]);
    assert rc == 1;
    assert "FAILED" in out;
    (rc, out, err) = _run(["check", good, "--target", "langgraph"]);
    assert rc == 2;
    assert "unknown target" in err;
    (rc, out, err) = _run(["check", os.path.join(tempfile.mkdtemp(), "missing.agir")]);
    assert rc == 2;
    assert "no such file" in err;
    (rc, out, err) = _run(["check", good, "--targets", "jac"]);
    assert (rc == 2) and ("unknown option --targets" in err), out + err;
    (rc, out, err) = _run(["lower", good, "--target", "adk", "--ouput", tempfile.mkdtemp()]);
    assert (rc == 2) and ("unknown option --ouput" in err), out + err;
    (rc, out, err) = _run(["check"]);
    assert rc == 2;
}

impl test_check_json_is_one_json_document_on_stdout -> None {
    (rc, out, err) = _run(["check", _write(LEAN_GOOD), "--target", "maf", "--json"]);
    assert rc == 0, out + err;
    d = json.loads(out);
    assert d["ok"] and (d["name"] == "greet_user");
    assert [str(t["target"]) for t in d["targets"]] == ["maf"];
}

impl test_the_lower_verb_writes_a_package_whose_agent -> None {
    good = _write(LEAN_GOOD);
    for t in ["adk", "openai-agents", "maf"] {
        out_dir = tempfile.mkdtemp(prefix="sigil_out_");
        (rc, out, err) = _run(["lower", good, "--target", t, "-o", out_dir]);
        assert rc == 0, out + err;
        agent = os.path.join(out_dir, "greet_user", "agent.py");
        assert os.path.isfile(agent), out;
        with open(agent) as f {
            builtins.compile(f.read(), agent, "exec");
        }
        assert os.path.isfile(os.path.join(out_dir, "greet_user", "__init__.py"));
    }
    (rc, out, err) = _run(["lower", good]);
    assert rc == 2;
    (rc, out, err) = _run(["lower", good, "--target", "langgraph"]);
    assert rc == 2;
}

impl test_lower_target_jac_writes_one_runnable_jac -> None {
    out_dir = tempfile.mkdtemp(prefix="sigil_out_");
    (rc, out, err) = _run(["lower", _write(LEAN_GOOD), "--target", "jac", "-o", out_dir]);
    assert rc == 0, out + err;
    prog = os.path.join(out_dir, "greet_user.jac");
    assert os.path.isfile(prog), out;
    assert os.access(prog, os.X_OK);
    with open(prog, encoding="utf-8") as f {
        src = f.read();
    }
    assert src.startswith("#!/usr/bin/env -S jac run");
    assert ("def run(" in src) and ("with entry:__main__" in src);
    assert src == eject_program(transpile_ir(LEAN_GOOD, "greet_user"), "greet_user");
    (rc, out, err) = _run(["check", _write(LEAN_GOOD), "--target", "jac"]);
    assert (rc == 0) and ("target jac: ok" in out), out + err;
    named = os.path.join(tempfile.mkdtemp(prefix="sigil_out_"), "agent.jac");
    (rc, out, err) = _run(["lower", _write(LEAN_GOOD), "--target", "jac", "-o", named]);
    assert (rc == 0) and os.path.isfile(named), out + err;
    wide = LEAN_GOOD.replace("Greet a user by name.", "Greet a user by name — café, 你好, ✓.");
    assert wide != LEAN_GOOD;
    wide_out = tempfile.mkdtemp(prefix="sigil_out_");
    (rc, out, err) = _run(["lower", _write(wide), "--target", "jac", "-o", wide_out]);
    assert rc == 0, out + err;
    with open(os.path.join(wide_out, "greet_user.jac"), "rb") as fb {
        raw = fb.read();
    }
    assert "—".encode("utf-8") in raw;
    raw.decode("utf-8");
}

impl test_lower_module_writes_the_jac_module_alone -> None {
    out_dir = tempfile.mkdtemp(prefix="sigil_out_");
    (rc, out, err) = _run(["lower", _write(LEAN_GOOD), "--target", "jac", "--module", "-o", out_dir]);
    assert rc == 0, out + err;
    with open(os.path.join(out_dir, "greet_user.jac"), encoding="utf-8") as f {
        src = f.read();
    }
    assert src == transpile_ir(LEAN_GOOD, "greet_user");
    assert ("def run(" in src) and ("_mcp_serve" not in src);
    assert not src.startswith("#!");
    (rc, out, err) = _run(["lower", _write(LEAN_GOOD), "--target", "adk", "--module", "-o", out_dir]);
    assert (rc == 2) and ("--module is for --target jac only" in err), out + err;
    (rc, out, err) = _run(
        ["lower", _write("name: shout\ntools:\n  - notaname: upcase\nnodes: []\n"), "--target", "jac", "--module", "-o", out_dir]
    );
    assert (rc == 1) and ("has no name" in err) and ("[at " in err) and (" in _items]" in err), out + err;
}

impl test_check_gate_reports_every_gate_on_its_own -> None {
    traced = TY_CONFLICT.replace(
        "    writes: [proposed]\n", "    writes: [proposed]\n    traces_to: [R1, R2, R3, R4, R5, R6, R7]\n"
    );
    (rc, out, err) = _run(["check", _write(traced), "--gate", "--no-typecheck", "--json"]);
    assert rc == 1, out + err;
    v = json.loads(out);
    assert v["compile"]["ok"] and (not v["typechecked"]), out;
    assert "def run(" in v["module"];
    assert [i for i in v["type_unification"] if ("'proposed'" in i) and ("list[str]" in i)], out;
    assert [d for d in v["overloaded"] if "'decide'" in d], out;
    assert v["report"].startswith("gate: FAILED  (COMPILE ok, G4 found"), v["report"];
    fixes = list(v["carry_types"]["fixes"]);
    assert (len(fixes) == 1) and ("list[str]" in fixes[0]), out;
    (rc, out, err) = _run(["check", _write(v["carry_types"]["agir"]), "--gate", "--no-typecheck", "--json"]);
    w = json.loads(out);
    assert w["type_unification"] == [] and w["carry_types"]["fixes"] == [], out;
    assert "-> list[str] by llm" in w["module"];
    (rc, out, err) = _run(["check", _write(TY_CONFLICT), "--gate", "--no-typecheck"]);
    assert (rc == 1) and out.startswith("gate: FAILED  (COMPILE ok, G4 found"), out + err;
    (rc, out, err) = _run(["check", _write(LEAN_GOOD), "--gate", "--no-typecheck"]);
    assert (rc == 0) and out.startswith("gate: ok") and ("not type-checked" in out), out + err;
    (rc, out, err) = _run(["check", _write(LEAN_GOOD), "--gate", "--target", "adk"]);
    assert (rc == 2) and ("lowers to no target" in err), out + err;
    (rc, out, err) = _run(["check", _write(LEAN_GOOD), "--no-typecheck"]);
    assert (rc == 2) and ("goes with --gate" in err), out + err;
}

impl test_diagnostic_keeps_the_error_blocks -> None {
    out = "\u2716 Error: error[E1001]: Cannot assign <Unknown> to list[str]\n  --> m.jac:908:9\n"
        + ("\u26a0 warning[W3030]: noise\n  --> m.jac:1:1\n" * 60);
    d = _diagnostic(out);
    assert ("error[E1001]" in d) and ("Cannot assign" in d), d;
    assert "FAILED" in _diagnostic("some\noutput\nFAILED with no diagnostic codes at all\n");
    one = "\u2716 Error: error[E1001]: " + ("x" * 300) + "\n";
    d = _diagnostic(one * 20, budget=900);
    assert (len(d) < 1400) and ("more error(s)" in d), d;
}

impl test_embed_py_blocks_reads_back_byte_for_byte -> None {
    plain = "def f() -> int { return 1; }\n";
    assert (embed_py_blocks(plain) == plain) and (embedded_py(plain) == []);
    out = embed_py_blocks(PY_MOD);
    assert "::py::" not in [ln.strip() for ln in out.split("\n")];
    py: list[str] = embedded_py(out);
    assert (len(py) == 1) and (py[0] == "\n".join(PY_MOD.split("\n")[3:13]) + "\n"), repr(py);
    assert ("exec(compile(" in out) and ("globals());" in out);
    for body in [
        "x = '''a'''\ny = r\"\\n\"",
        "x = \"\"\"a\"\"\"\ny = 'b'",
        "x = '''a'''\ny = \"\"\"b\\d\"\"\"\nz = ''''''",
        "q = '\nr = \"\"\"''\"\"\"",
    ] {
        emb = embed_py_blocks("::py::\n" + body + "\n::py::\n");
        assert embedded_py(emb) == [body + "\n"], repr(embedded_py(emb));
        assert len(emb.split("\n")) >= len(body.split("\n")) + 2, emb;
    }
    twice = embed_py_blocks(out + "\n::py::\ndef _late():\n    return 2\n::py::\n");
    py2: list[str] = embedded_py(twice);
    assert (len(py2) == 2) and (py2[1] == "def _late():\n    return 2\n"), repr(py2);
    assert twice.count("glob _helper: any") == 1;
    tags: list[str] = [ln.split(":")[0] for ln in twice.split("\n") if ln.startswith("glob _PY_")];
    assert len(set(tags)) == 2, str(tags);
}

impl test_embed_py_blocks_binds_what_jac_does_not_own -> None {
    out = embed_py_blocks(PY_MOD);
    assert "glob _helper: any = globals()[\"_helper\"];" in out;
    assert "glob LIMIT: any = globals()[\"LIMIT\"];" in out;
    assert "glob jac_side:" not in out;
    assert "glob Model:" not in out;
    assert "glob visit:" not in out;
    assert "glob _late: any" not in out;
    twice = embed_py_blocks(out + "\n::py::\ndef _late():\n    return 2\n::py::\n");
    assert "glob _late: any = globals()[\"_late\"];" in twice;
}

impl test_targets_version_and_help -> None {
    (rc, out, err) = _run(["targets"]);
    assert (rc == 0) and (out.split() == ["adk", "jac", "maf", "openai-agents"]);
    (rc, out, err) = _run(["version"]);
    assert (rc == 0) and out.startswith("sigil ") and ("unknown" not in out);
    (rc, out, err) = _run([]);
    assert (rc == 0) and ("sigil check" in out);
    (rc, out, err) = _run(["solve", "something"]);
    assert (rc == 2) and ("sigil-agent solve" in err) and ("unknown command" not in err), err;
    (rc, out, err) = _run(["gate", "agent.ir"]);
    assert (rc == 2) and ("sigil-agent gate" in err) and ("sigil check" in err), err;
    (rc, out, err) = _run(["frobnicate"]);
    assert (rc == 2)
        and ("unknown command 'frobnicate'" in err)
        and ("sigil-agent" not in err), err;
}

impl test_structure_names_what_points_at_nothing -> None {
    assert structure(LEAN_GOOD) == [];
    r = structure(LEAN_GOOD.replace("reads: [name]", "reads: [name, mystery]"));
    assert (len(r) == 1) and ("reads 'mystery'" in r[0]);
    r = structure(LEAN_GOOD.replace("writes: [greeting]", "writes: [greting]"));
    assert (len(r) == 1) and ("writes 'greting'" in r[0]);
    r = structure(LEAN_GOOD + "  - { from: read_name, to: escalate }\n");
    assert (len(r) == 1) and ("'escalate' (to) is not a node id" in r[0]);
    r = structure(
        LEAN_GOOD.replace(
            "{ from: write_greeting, to: finish }",
            "{ from: write_greeting, to: finish, guard: \"greting != ''\" }",
        ),
    );
    assert (len(r) == 1) and ("reads 'greting'" in r[0]);
    r = structure(LEAN_GOOD.replace("produced_by: read_name", "produced_by: read_nam"));
    assert (len(r) == 1) and ("produced_by 'read_nam'" in r[0]);
    r = structure(LEAN_GOOD.replace("type: RETURN", "type: GENERATE"));
    assert "no RETURN node" in " ".join(r);
    for g in [
        "otherwise",
        "greeting",
        "not greeting",
        "greeting == true",
        "greeting != ''",
        "name == 'x'",
        "name == x",
        "greeting in {a, b}",
        "name != greeting",
        "task != ''",
    ] {
        ok = structure(
            LEAN_GOOD.replace(
                "{ from: write_greeting, to: finish }",
                "{ from: write_greeting, to: finish, guard: \"" + g + "\" }",
            ),
        );
        assert ok == [], g + ": " + str(ok);
    }
    for g in [
        "name != 'x' and greeting",
        "greeting or name",
        "len(greeting) > 0",
        "0 == name",
        "name == 'a' == greeting",
        "name + 'x' == greeting",
    ] {
        bad = structure(
            LEAN_GOOD.replace(
                "{ from: write_greeting, to: finish }",
                "{ from: write_greeting, to: finish, guard: \"" + g + "\" }",
            ),
        );
        assert (len(bad) == 1) and ("is not a portable guard" in bad[0]), g + ": " + str(bad);
    }
    assert structure("nodes: [") == [];
}

impl test_check_reports_structure_problems_and_exits_1 -> None {
    (rc, out, err) = _run([
        "check",
        _write(LEAN_GOOD.replace("reads: [name]", "reads: [name, mystery]")),
    ]);
    assert rc == 1;
    assert out.startswith("structure: FAILED");
    assert "reads 'mystery'" in out;
}

impl test_the_skill_file_ships_and_its_example_passes -> None {
    text = skill_text();
    assert text.startswith("---\nname: sigil\n");
    for verb in ["sigil check", "sigil lower", "sigil targets"] {
        assert verb in text, verb;
    }
    for t in ["`adk`", "`openai-agents`", "`maf`"] {
        assert t in text, t;
    }
    start = text.index("```yaml\n---\nname: ticket_triage");
    body = text[start + len("```yaml\n"):];
    example = body[:body.index("\n```")] + "\n";
    r = check_report(example, "", [], jac_available());
    assert r["ok"], r["report"];
    assert len(r["targets"]) == 4;
    with open(os.path.join(_examples(), "ticket-triage", "ticket-triage.agir")) as f {
        shipped = "\n".join([ln for ln in f.read().split("\n") if not ln.startswith("# ")]).rstrip()
            + "\n";
    }
    assert example == shipped;
}

impl test_the_skill_verb_prints_the_file_or_writes_it -> None {
    (rc, out, err) = _run(["skill"]);
    assert (rc == 0) and (out == skill_text());
    dest = os.path.join(tempfile.mkdtemp(prefix="sigil_skill_"), "nested", "SKILL.md");
    (rc, out, err) = _run(["skill", "-o", dest]);
    assert rc == 0, out + err;
    with open(dest) as f {
        assert f.read() == skill_text();
    }
    (rc, out, err) = _run(["skill", "extra"]);
    assert rc == 2;
}

impl _refuse_dial(*args: any, **kwargs: any) -> any {
    _DIALED.append(str(args[1:2] or args[:1]));
    raise OSError("sigil opened a network connection");
}

impl test_no_command_makes_a_model_call -> None {
    real_connect = socket.socket.connect;
    real_create = socket.create_connection;
    socket.socket.connect = _refuse_dial;
    socket.create_connection = _refuse_dial;
    _DIALED.clear();
    try {
        good = _write(LEAN_GOOD);
        (rc, out, err) = _run(["check", good]);
        assert rc == 0, out + err;
        (rc, out, err) = _run(["check", _write(LEAN_GOOD.replace("to: finish", "to: nowhere"))]);
        assert rc == 1;
        for t in ["adk", "openai-agents", "maf", "jac"] {
            (rc, out, err) = _run([
                "lower",
                good,
                "--target",
                t,
                "-o",
                tempfile.mkdtemp(prefix="sigil_out_"),
            ]);
            assert rc == 0, out + err;
        }
    } finally {
        socket.socket.connect = real_connect;
        socket.create_connection = real_create;
    }
    assert _DIALED == [], _DIALED;
    loaded: list[str] = [];
    for m in list(sys.modules) {
        for c in MODEL_CLIENTS {
            if m == c or m.startswith(c + ".") {
                loaded.append(m);
            }
        }
    }
    assert loaded == [], loaded;
}

impl test_checking_and_lowering_never_execute_the_agir -> None {
    marker = os.path.join(tempfile.mkdtemp(prefix="sigil_hostile_"), "ran");
    path = _write(LEAN_GOOD + HOSTILE_TOOLS.replace("MARKER", marker), "hostile.agir");
    (rc, out, err) = _run(["check", path]);
    assert "boom" not in err, err;
    for t in ["adk", "openai-agents", "maf", "jac"] {
        (rc2, out2, err2) = _run([
            "lower",
            path,
            "--target",
            t,
            "-o",
            tempfile.mkdtemp(prefix="sigil_out_"),
        ]);
        assert rc2 == 0, out2 + err2;
    }
    for suffix in [".top", ".default", ".call"] {
        assert not os.path.exists(marker + suffix), "sigil executed a tool body (" + suffix + ")";
    }
}

impl test_every_conformance_program_passes_sigil -> None {
    cases_dir = os.path.join(_root(), "src", "compiler", "conformance", "cases");
    cases: list[any] = [];
    for path in sorted([
        os.path.join(cases_dir, n)
        for n in os.listdir(cases_dir)
        if n.endswith(".yaml")
    ]) {
        with open(path, encoding="utf-8") as f {
            cs = yaml.safe_load(f);
        }
        cs.setdefault("name", os.path.splitext(os.path.basename(path))[0]);
        cases.append(cs);
    }
    assert len(cases) >= 10;
    for cs in cases {
        r = check_report(str(cs["agir"]), "conf_" + str(cs["name"]), [], jac_available());
        assert r["ok"], str(cs["name"]) + ": " + str(r["report"])[:600];
    }
}

impl _structure_of(text: str) -> str {
    r = check_report(text, "rec", [], False);
    return "\n".join([str(m) for m in list(r["structure"])]);
}

impl test_check_names_what_is_wrong_with_a_recover -> None {
    good = RECOVER_BASE.replace(
        "RECOVER", "recover: {attempts: 2, repair: {doc: \"correct the path\"}}"
    );
    assert _structure_of(good) == "", _structure_of(good);
    nodoc = RECOVER_BASE.replace("RECOVER", "recover: {attempts: 2}");
    assert "recover.repair.doc is required" in _structure_of(nodoc);
    writes_own = RECOVER_BASE.replace("RECOVER", "recover: {repair: {doc: \"x\", writes: [text]}}");
    assert "may not write text" in _structure_of(writes_own);
    idle = RECOVER_BASE.replace("RECOVER", "recover: {attempts: 0}");
    assert "does nothing" in _structure_of(idle);
    onret = RECOVER_BASE.replace("RECOVER", "recover: {attempts: 1, repair: {doc: \"x\"}}").replace(
        "- {id: done, type: RETURN, reads: [text]}",
        "- {id: done, type: RETURN, reads: [text], recover: {attempts: 1}}",
    );
    assert "applies to an executable instruction" in _structure_of(onret);
    act = RECOVER_BASE.replace("type: OBSERVE, tool: rt", "type: ACT, tool: rt").replace(
        "RECOVER", "recover: {attempts: 2, repair: {doc: \"x\"}}"
    );
    assert "not declared idempotent" in _structure_of(act);
    act_ok = act.replace("recover: {attempts: 2,", "idempotent: true, recover: {attempts: 2,");
    assert _structure_of(act_ok) == "", _structure_of(act_ok);
    act_ask = RECOVER_BASE.replace("type: OBSERVE, tool: rt", "type: ACT, tool: rt").replace(
        "RECOVER", "recover: {attempts: 0, escalate: {doc: \"it failed\"}}"
    );
    assert _structure_of(act_ask) == "", _structure_of(act_ask);
}

impl test_check_requires_an_escalate_s_outcome_to_be -> None {
    esc = '''walker:
  carries:
    task: {type: str, role: input}
    go: {type: bool, produced_by: ask}
nodes:
  - {id: ask, type: ESCALATE, reads: [task], writes: [go], doc: "Proceed?"}
  - {id: done, type: RETURN, reads: [go]}
edges:
  - EDGES
''';
    unrouted = esc.replace("EDGES", "{from: ask, to: done}");
    assert "no out-edge tests ask__status" in _structure_of(unrouted);
    routed = esc.replace(
        "  - EDGES",
        "  - {from: ask, to: done, guard: \"ask__status == answered\"}\n"
        "  - {from: ask, to: done, guard: \"ask__status in {timeout, unavailable, invalid}\"}",
    );
    assert _structure_of(routed) == "", _structure_of(routed);
    nodoc = routed.replace(", doc: \"Proceed?\"", "");
    assert "has no doc" in _structure_of(nodoc);
    num = routed.replace("go: {type: bool", "go: {type: int");
    assert "an answer is a str, a bool or an enum" in _structure_of(num);
}

impl _root -> str {
    return str(os.environ.get("SIGIL_SUITE_ROOT") or os.getcwd());
}

impl _examples -> str {
    for base in [_root(), os.path.dirname(os.path.abspath(_root()))] {
        d = os.path.join(base, "examples");
        if os.path.isdir(d) {
            return d;
        }
    }
    return os.path.join(_root(), "examples");
}

impl test_guard_paths_take_subscripts_and_get -> None {
    cs = {"ctx": {"type": "dict"}, "n": {"type": "int"}, "rows": {"type": "list"}};
    assert _guard_expr('ctx["mode"] == "fast"', {}, cs, {}) == 'self.ctx["mode"] == "fast"';
    assert _guard_expr("ctx.get('n') > 2", {}, cs, {}) == "self.ctx.get('n') > 2";
    assert _guard_expr("rows[0] != ''", {}, cs, {}) == "self.rows[0] != ''";
    assert _guard_expr("not ctx['done']", {}, cs, {}) == "not self.ctx['done']";
    assert _guard_expr("ctx['done']", {}, cs, {}) == "self.ctx['done']";
    assert _guard_expr("n < ctx['limit']", {}, cs, {}) == "self.n < self.ctx['limit']";
    assert _guard_expr("ctx['kind'] in {a, b}", {}, cs, {}) == "self.ctx['kind'] in [\"a\", \"b\"]";
    assert _guard_expr("n < 3", {}, cs, {}) == "self.n < 3";
    assert _guard_expr("spec.size == 4", {}, cs, {}) == "self.spec.size == 4";
}

impl test_a_css_at_rule_body_is_an_asset -> None {
    for css in [
        "@tailwind base;\n.btn { color: red; }",
        "@media (min-width: 640px) {\n  .x { display: none }\n}",
        "@font-face { font-family: X; src: url(x.woff2); }",
    ] {
        assert not _looks_python(css), css[:40];
        out = "\n".join(_body_lines(css, []));
        assert "raise SyntaxError" not in out, out;
        assert "non-Python tool body" in out, out;
    }
}

impl test_a_decorated_body_that_does_not_parse -> None {
    body = "@dataclass\nclass Row:\n    a: int =\n";
    assert not _py_ok(body);
    assert _looks_python(body);
    out = "\n".join(_body_lines(body, []));
    assert "raise SyntaxError" in out, out;
}

impl test_a_bare_string_in_a_sequence_section -> None {
    assert _items(["alpha", "beta"]) == [["alpha", {}], ["beta", {}]];
    assert _items({"a": 1, "b": 2}) == [["a", 1], ["b", 2]];
    assert _items(None) == [];
}

impl test_a_sys_executable_subprocess_is_rewritten -> None {
    body = "import subprocess, sys, os\n"
        + "proc = subprocess.run([sys.executable, script, pdf_path, out_pdf],\n"
        + "                      capture_output=True, text=True)\n"
        + "return proc.stdout if proc.returncode == 0 else proc.stderr";
    got = _rewrite_exec_subprocess(body);
    assert "_sigil_run_py([sys.executable, script, pdf_path, out_pdf]" in got, got;
    assert "subprocess.run(" not in got, got;
    assert "capture_output=True, text=True" in got, got;
    assert ("proc.returncode" in got) and ("proc.stdout" in got), got;
    import ast;
    ast.parse(got);
    aliased = "import subprocess as _sp, sys as _sys\nr = _sp.run([_sys.executable, s])";
    assert "_sigil_run_py([_sys.executable, s])" in _rewrite_exec_subprocess(aliased);
    binary = "import subprocess\nsubprocess.run([\"pdftotext\", p], capture_output=True)";
    assert _rewrite_exec_subprocess(binary) == binary;
}

impl _env_set(changes: dict[str, any]) -> dict[str, any] {
    before: dict[str, any] = {k: os.environ.get(k) for k in changes};
    for (k, v) in changes.items() {
        if v is None {
            os.environ.pop(k, None);
        } else {
            os.environ[k] = str(v);
        }
    }
    return before;
}

impl _failing_jac(rc: int) -> str {
    d = tempfile.mkdtemp(prefix="sigil_jac_");
    if sys.platform == "win32" {
        p = os.path.join(d, "jac.cmd");
        with open(p, "w") as f {
            f.write("@exit /b " + str(rc) + "\r\n");
        }
        return p;
    }
    p = os.path.join(d, "jac");
    with open(p, "w") as f {
        f.write("#!/bin/sh\nexit " + str(rc) + "\n");
    }
    os.chmod(p, 0o755);
    return p;
}

impl test_a_checker_that_fails_or_is_missing_does -> None {
    good = _write(LEAN_GOOD);
    for jac in [_failing_jac(1), _failing_jac(3), os.path.join(tempfile.mkdtemp(), "no-such-jac")] {
        before = _env_set({"SIGIL_JAC": jac});
        try {
            assert jac_available(), jac;
            r = gate_report(LEAN_GOOD, "greet_user", True);
            assert not r["ok"], r["report"];
            assert "could not" in r["report"], r["report"];
            (rc, out, err) = _run(["check", good, "--json"]);
            assert rc == 1, out + err;
            d = json.loads(out);
            assert not d["ok"], out;
            assert "gate: ok" not in d["report"], out;
        } finally {
            _env_set(before);
        }
    }
}

impl test_require_typecheck_fails_a_check_with_no_jac -> None {
    home = tempfile.mkdtemp(prefix="sigil_home_");
    before = _env_set(
        {"SIGIL_JAC": None, "PATH": home, "HOME": home, "USERPROFILE": home}
    );
    try {
        assert not jac_available(), "a jac was found with PATH and HOME empty";
        good = _write(LEAN_GOOD);
        (rc, out, err) = _run(["check", good]);
        assert rc == 0, out + err;
        assert "not type-checked" in out, out;
        (rc, out, err) = _run(["check", good, "--require-typecheck"]);
        assert rc == 1, out + err;
        assert "type-check: FAILED" in out, out;
        (rc, out, err) = _run(["check", good, "--require-typecheck", "--json"]);
        assert rc == 1, out + err;
        d = json.loads(out);
        assert (not d["ok"]) and (not d["typechecked"]), out;
        (rc, out, err) = _run(["check", good, "--gate"]);
        assert rc == 0, out + err;
        (rc, out, err) = _run(["check", good, "--gate", "--require-typecheck", "--json"]);
        assert rc == 1, out + err;
        d = json.loads(out);
        assert (not d["ok"]) and (not d["typechecked"]) and ("type-check: FAILED" in d["report"]), out;
        (rc, out, err) = _run(["check", good, "--gate", "--no-typecheck", "--require-typecheck"]);
        assert rc == 2, out + err;
    } finally {
        _env_set(before);
    }
}

impl test_an_input_file_that_cannot_be_read_exits_2 -> None {
    d = tempfile.mkdtemp(prefix="sigil_in_");
    for verb in [["check"], ["lower", "--target", "adk", "-o", tempfile.mkdtemp()]] {
        (rc, out, err) = _run([verb[0], d] + verb[1:]);
        assert rc == 2, verb[0] + " on a directory: " + str(rc) + " " + out + err;
        assert (d in err) and ("Traceback" not in err), err;
    }
    raw = os.path.join(d, "latin1.agir");
    with open(raw, "wb") as f {
        f.write(LEAN_GOOD.replace("Greet a user", "Gr\u00fc\u00dfe a user").encode("latin-1"));
    }
    for verb in [["check"], ["lower", "--target", "adk", "-o", tempfile.mkdtemp()]] {
        (rc, out, err) = _run([verb[0], raw] + verb[1:]);
        assert rc == 1, verb[0] + " on latin-1: " + str(rc) + " " + out + err;
        assert ("latin1.agir is not UTF-8 text" in err) and ("Traceback" not in err), err;
    }
    if sys.platform != "win32" {
        locked = _write(LEAN_GOOD, "locked.agir");
        os.chmod(locked, 0);
        try {
            if not os.access(locked, os.R_OK) {
                (rc, out, err) = _run(["check", locked]);
                assert rc == 2, str(rc) + " " + out + err;
                assert (locked in err) and ("Traceback" not in err), err;
            }
        } finally {
            os.chmod(locked, 0o644);
        }
    }
}

impl test_guard_values_lower_as_the_frameworks_compare -> None {
    ty = {
        "Kind": {"kind": "enum", "members": ["alpha", "beta", "gamma"]},
        "Rec": {"kind": "object", "fields": {"count": {"type": "int"}, "kind": {"type": "Kind"}}},
    };
    cs = {
        "n": {"type": "int"},
        "word": {"type": "str"},
        "pair": {"type": "str"},
        "tag": {"type": "str"},
        "kind": {"type": "Kind"},
        "rec": {"type": "Rec"},
    };
    m2e = {"alpha": "Kind", "beta": "Kind", "gamma": "Kind"};
    assert _guard_expr("word in {'blue', 'green'}", m2e, cs, ty) == "self.word in ['blue', 'green']";
    assert _guard_expr("n in {0, 1}", m2e, cs, ty) == "self.n in [0, 1]";
    assert _guard_expr("rec.count in {3, 4}", m2e, cs, ty) == "self.rec.count in [3, 4]";
    assert _guard_expr("pair in {'a,b', c}", m2e, cs, ty) == "self.pair in ['a,b', \"c\"]";
    assert _guard_expr("kind == Kind.beta", m2e, cs, ty) == "self.kind == Kind.beta";
    assert _guard_expr("kind != Kind.alpha", m2e, cs, ty) == "self.kind != Kind.alpha";
    assert _guard_expr("kind in {Kind.beta, 'gamma'}", m2e, cs, ty) == "self.kind in [Kind.beta, Kind.gamma]";
    assert _guard_expr("rec.kind == 'beta'", m2e, cs, ty) == "self.rec.kind == Kind.beta";
    assert _guard_expr("tag == beta", m2e, cs, ty) == "self.tag == \"beta\"";
    assert _guard_expr("tag == Kind.beta", m2e, cs, ty) == "self.tag == \"beta\"";
    assert _guard_to_cond("tag == beta", m2e, cs, ty) == "self.tag == \"beta\"";
    assert _guard_to_cond("kind == beta", m2e, cs, ty) == "self.kind == Kind.beta";
    assert _guard_to_cond("kind == Kind.beta", m2e, cs, ty) == "self.kind == Kind.beta";
    assert _guard_to_cond("word in {'blue', green}", m2e, cs, ty) == "self.word in ['blue', \"green\"]";
    assert _guard_to_cond("n in {0, 1}", m2e, cs, ty) == "self.n in [0, 1]";
}

impl test_a_carry_named_like_its_object_s_one_field -> None {
    import re;
    ns: dict[str, any] = {};
    for fn in ["_sigil_abi_fields", "_unwrap", "_unwrap_typed"] {
        m = re.search(r"\ndef " + fn + r"\(.*?(?=\ndef |\n_[A-Z_]+ = )", OSP_RUNTIME, re.S);
        assert m, fn + " must ship in the runtime asset";
        builtins.exec(str(m.group(0)), ns);
    }
    ut = ns["_unwrap_typed"];
    assert ut({"items": [1, 2]}, "items", 0, True, True) == {"items": [1, 2]};
    assert ut({"items": {"items": [1]}}, "items", 0, True, True) == {"items": [1]};
    assert ut({"items": [1, 2]}, "items", 0, True) == [1, 2];
    assert ut({"label": "x"}, "rec", 0, True) == {"label": "x"};
    ir = """types:
  Item: {kind: object, fields: {what: {type: str}}}
  ItemList: {kind: object, fields: {items: {type: "list[Item]"}}}
walker:
  name: W
  carries:
    task: {type: str, role: input}
    items: {type: ItemList, produced_by: mk}
    other: {type: ItemList, produced_by: mk2}
nodes:
  - {id: mk, type: COMPUTE, tool: mk, reads: [task], writes: [items]}
  - {id: mk2, type: COMPUTE, tool: mk, reads: [task], writes: [other]}
  - {id: done, type: RETURN, reads: [items]}
edges:
  - {from: mk, to: mk2}
  - {from: mk2, to: done}
tools:
  mk: {sig: "(task) -> dict", surface: OBSERVE, serves: [mk, mk2], body: "def mk(task):\\n    return {}\\n"}
""";
    src = str(transpile_ir(ir, "w"));
    assert "\"items\", 0, True, True), self.items)" in src, src;
    assert "\"other\", 0, True), self.other)" in src;
}

impl test_check_parses_the_ejected_jac_program -> None {
    if not jac_available() {
        return;
    }
    assert jac_parse_error("with entry {\n    print(1);\n}\n", "fine") == "";
    assert "does not parse" in jac_parse_error("with entry {\n    print(1\n}\n", "broken");
    (rc, out, err) = _run(["check", _write(LEAN_GOOD), "--target", "jac", "--name", "say \"hi\""]);
    assert (rc == 1) and ("target jac: FAILED" in out) and ("does not parse" in out), out + err;
}

impl test_a_program_is_named_by_its_document -> None {
    body = LEAN_GOOD.split("---\n", 2)[2];
    assert "  name: GreetUserAgent" in body;
    assert agir_name(body) == "untitled_agent";
    assert agir_name(LEAN_GOOD) == "greet_user";
    assert agir_name("name: Top Level\nwalker:\n  name: W\n") == "top_level";
    path = _write(body, "triage.agir");
    jac_dir = tempfile.mkdtemp(prefix="sigil_out_");
    (rc, out, err) = _run(["lower", path, "--target", "jac", "-o", jac_dir]);
    assert (rc == 0) and os.path.isfile(os.path.join(jac_dir, "triage.jac")), out + err;
    adk_dir = tempfile.mkdtemp(prefix="sigil_out_");
    (rc, out, err) = _run(["lower", path, "--target", "adk", "-o", adk_dir]);
    assert (rc == 0) and os.path.isfile(os.path.join(adk_dir, "triage", "agent.py")), out + err;
}

impl test_a_loop_at_its_cap_leaves_by_the_exit_that_applies -> None {
    ir = """walker:
  name: LoopCapForwardGuards
  carries:
    task: {type: str, role: input}
    target: {type: int, role: input}
    count: {type: int, produced_by: step}
    enough: {type: bool, produced_by: check}
    final: {type: str, produced_by: fine}
nodes:
  - {id: step, type: COMPUTE, tool: bump, reads: [count], writes: [count]}
  - {id: check, type: LOOP, cap: 3, tool: reached, reads: [count, target], writes: [enough]}
  - {id: fine, type: COMPUTE, tool: say_fine, reads: [count], writes: [final]}
  - {id: gave_up, type: COMPUTE, tool: say_gave_up, reads: [count], writes: [final]}
  - {id: done, type: RETURN, reads: [final]}
edges:
  - {from: step, to: check}
  - {from: check, to: fine, guard: "enough"}
  - {from: check, to: step, guard: "not enough"}
  - {from: check, to: gave_up, guard: otherwise}
  - {from: fine, to: done}
  - {from: gave_up, to: done}
tools:
  bump:
    sig: "(count) -> int"
    surface: OBSERVE
    serves: [step]
    body: |
      def bump(count):
          return int(count or 0) + 1
  reached:
    sig: "(count, target) -> bool"
    surface: OBSERVE
    serves: [check]
    body: |
      def reached(count, target):
          return int(count) >= int(target)
  say_fine:
    sig: "(count) -> str"
    surface: OBSERVE
    serves: [fine]
    body: |
      def say_fine(count):
          return "fine at " + str(count)
  say_gave_up:
    sig: "(count) -> str"
    surface: OBSERVE
    serves: [gave_up]
    body: |
      def say_gave_up(count):
          return "gave up at " + str(count)
""";
    src = str(transpile_ir(ir, "loop_cap"));
    cap = [ln.strip() for ln in src.splitlines() if ln.strip().startswith("if _sigil_loop_tick(")];
    assert cap == [
        "if _sigil_loop_tick(\"check\") >= 3 { if self.enough { visit [-->][?:Fine]; } else { visit [-->][?:GaveUp]; } }"
    ], cap;
    joins = [ln.strip() for ln in src.splitlines() if "_join_arrive(\"done\"" in ln];
    assert joins and ("not (" in joins[0]), joins;
}
