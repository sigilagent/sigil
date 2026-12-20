# Tests for sigilc, the lean compiler (`jac test src/sigilc.test.jac`).
# Offline. The gate and the lowerings are the real ones; the last test proves the
# whole surface runs without a single model call.

import io;
import os;
import json;
import tempfile;
import contextlib;
import from src.compiler.check { check_report, gate_report }

glob LEAN_GOOD: str = '''---
name: greet_user
description: Greet a user by name.
---
agir_version: 0.1
types: {}
walker:
  name: GreetUserAgent
  carries:
    task:     { type: str, role: input, doc: "the task, with the person's name" }
    name:     { type: str, produced_by: read_name, doc: "the person's name" }
    greeting: { type: str, produced_by: write_greeting, doc: "a one-sentence greeting" }
nodes:
  - id: read_name
    type: EXTRACT
    output: str
    reads: [task]
    writes: [name]
    doc: "Read the name from the task."
  - id: write_greeting
    type: GENERATE
    output: str
    reads: [name]
    writes: [greeting]
    doc: "Write a one-sentence greeting that includes the name."
  - id: finish
    type: RETURN
    reads: [greeting]
    doc: "Return the greeting."
edges:
  - { from: read_name, to: write_greeting }
  - { from: write_greeting, to: finish }
''';

def _write(text: str, name: str = "greet.agir") -> str {
    d = tempfile.mkdtemp(prefix="sigilc_test_");
    p = os.path.join(d, name);
    with open(p, "w") as f { f.write(text); }
    return p;
}

# Run sigilc's main() on an argv; returns (exit status, stdout, stderr).
def _run(argv: list[str]) -> tuple[int, str, str] {
    out = io.StringIO();
    err = io.StringIO();
    with contextlib.redirect_stdout(out) {
        with contextlib.redirect_stderr(err) {
            rc = main(argv);
        }
    }
    return (rc, out.getvalue(), err.getvalue());
}

test "check passes a sound AG-IR on every target" {
    r = check_report(LEAN_GOOD);
    assert r["ok"], r["report"];
    assert r["report"].startswith("gate: ok");
    assert sorted([str(t["target"]) for t in r["targets"]]) == ["adk", "jac", "maf", "openai-agents"];
    for t in r["targets"] { assert t["ok"], str(t); }
}

test "check stops at the gate when the AG-IR is broken" {
    bad = check_report(LEAN_GOOD.replace("to: finish", "to: nowhere"));
    assert not bad["ok"];
    assert "FAILED" in bad["report"];
    assert bad["targets"] == [];
}

test "check without a type-check still gates, and says so" {
    r = gate_report(LEAN_GOOD, "greet_user", False);
    assert r["ok"], r["report"];
    assert "not type-checked" in r["report"];
    assert not gate_report(LEAN_GOOD.replace("to: finish", "to: nowhere"), "greet_user", False)["ok"];
}

test "the check verb: exit 0 ok, 1 failed, 2 bad command line" {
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
    (rc, out, err) = _run(["check"]);
    assert rc == 2;
}

test "check --json is one JSON document on stdout" {
    (rc, out, err) = _run(["check", _write(LEAN_GOOD), "--target", "maf", "--json"]);
    assert rc == 0, out + err;
    d = json.loads(out);
    assert d["ok"] and (d["name"] == "greet_user");
    assert [t["target"] for t in d["targets"]] == ["maf"];
}

test "the lower verb writes a package whose agent.py parses" {
    good = _write(LEAN_GOOD);
    for t in ["adk", "openai-agents", "maf"] {
        out_dir = tempfile.mkdtemp(prefix="sigilc_out_");
        (rc, out, err) = _run(["lower", good, "--target", t, "-o", out_dir]);
        assert rc == 0, out + err;
        agent = os.path.join(out_dir, "greet_user", "agent.py");
        assert os.path.isfile(agent), out;
        with open(agent) as f { compile(f.read(), agent, "exec"); }
        assert os.path.isfile(os.path.join(out_dir, "greet_user", "__init__.py"));
    }
    (rc, out, err) = _run(["lower", good]);
    assert rc == 2;
    (rc, out, err) = _run(["lower", good, "--target", "langgraph"]);
    assert rc == 2;
}

test "lower --target jac writes one runnable Jac program" {
    out_dir = tempfile.mkdtemp(prefix="sigilc_out_");
    (rc, out, err) = _run(["lower", _write(LEAN_GOOD), "--target", "jac", "-o", out_dir]);
    assert rc == 0, out + err;
    prog = os.path.join(out_dir, "greet_user.jac");
    assert os.path.isfile(prog), out;
    assert os.access(prog, os.X_OK);
    with open(prog) as f { src = f.read(); }
    assert src.startswith("#!/usr/bin/env -S jac run");
    assert ("def run(" in src) and ("with entry:__main__" in src);
    # the same program the full CLI's `lower --target jac` writes
    import from src.compiler.mechanical.compiler { transpile_ir }
    import from src.compiler.ai.eject { eject_program }
    assert src == eject_program(transpile_ir(LEAN_GOOD, "greet_user"), "greet_user");
    (rc, out, err) = _run(["check", _write(LEAN_GOOD), "--target", "jac"]);
    assert (rc == 0) and ("target jac: ok" in out), out + err;
    # -o may also name the file, as it does for `sigil lower --target jac`
    named = os.path.join(tempfile.mkdtemp(prefix="sigilc_out_"), "agent.jac");
    (rc, out, err) = _run(["lower", _write(LEAN_GOOD), "--target", "jac", "-o", named]);
    assert (rc == 0) and os.path.isfile(named), out + err;
}

test "targets, version and help" {
    (rc, out, err) = _run(["targets"]);
    assert (rc == 0) and (out.split() == ["adk", "jac", "maf", "openai-agents"]);
    (rc, out, err) = _run(["version"]);
    assert (rc == 0) and out.startswith("sigilc ") and ("unknown" not in out);
    (rc, out, err) = _run([]);
    assert (rc == 0) and ("sigilc check" in out);
    (rc, out, err) = _run(["solve", "something"]);
    assert rc == 2;
}

test "structure names what points at nothing, before the gate" {
    import from src.compiler.check { structure }
    assert structure(LEAN_GOOD) == [];
    # each of these lowers without complaint and then does the wrong thing
    r = structure(LEAN_GOOD.replace("reads: [name]", "reads: [name, mystery]"));
    assert (len(r) == 1) and ("reads 'mystery'" in r[0]);
    r = structure(LEAN_GOOD.replace("writes: [greeting]", "writes: [greting]"));
    assert (len(r) == 1) and ("writes 'greting'" in r[0]);
    r = structure(LEAN_GOOD + "  - { from: read_name, to: escalate }\n");
    assert (len(r) == 1) and ("'escalate' (to) is not a node id" in r[0]);
    r = structure(LEAN_GOOD.replace("{ from: write_greeting, to: finish }", "{ from: write_greeting, to: finish, guard: \"greting != ''\" }"));
    assert (len(r) == 1) and ("reads 'greting'" in r[0]);
    r = structure(LEAN_GOOD.replace("produced_by: read_name", "produced_by: read_nam"));
    assert (len(r) == 1) and ("produced_by 'read_nam'" in r[0]);
    r = structure(LEAN_GOOD.replace("type: RETURN", "type: GENERATE"));
    assert "no RETURN node" in " ".join(r);
    # every form in the portable guard grammar (ais-spec §5.3) passes
    for g in ["otherwise", "greeting", "not greeting", "greeting == true", "greeting != ''", "name == 'x'",
              "name == x", "greeting in {a, b}", "name != greeting", "task != ''"] {
        ok = structure(LEAN_GOOD.replace("{ from: write_greeting, to: finish }", "{ from: write_greeting, to: finish, guard: \"" + g + "\" }"));
        assert ok == [], g + ": " + str(ok);
    }
    # and a guard outside it is refused, not passed on: the Jac backend would lower
    # these to something else without saying so (drop the `and`, or branch always)
    for g in ["name != 'x' and greeting", "greeting or name", "len(greeting) > 0", "0 == name", "name == 'a' == greeting", "name + 'x' == greeting"] {
        bad = structure(LEAN_GOOD.replace("{ from: write_greeting, to: finish }", "{ from: write_greeting, to: finish, guard: \"" + g + "\" }"));
        assert (len(bad) == 1) and ("is not a portable guard" in bad[0]), g + ": " + str(bad);
    }
    # an unparseable document is COMPILE's to report, not this pass's
    assert structure("nodes: [") == [];
}

test "check reports structure problems and exits 1" {
    (rc, out, err) = _run(["check", _write(LEAN_GOOD.replace("reads: [name]", "reads: [name, mystery]"))]);
    assert rc == 1;
    assert out.startswith("structure: FAILED");
    assert "reads 'mystery'" in out;
}

test "the skill file ships, and its example passes its own compiler" {
    text = skill_text();
    assert text.startswith("---\nname: sigilc\n");
    for verb in ["sigilc check", "sigilc lower", "sigilc targets"] { assert verb in text, verb; }
    for t in ["`adk`", "`openai-agents`", "`maf`"] { assert t in text, t; }
    # the complete example is the fenced block that carries the frontmatter
    start = text.index("```yaml\n---\nname: ticket_triage");
    body = text[start + len("```yaml\n"):];
    example = body[:body.index("\n```")] + "\n";
    r = check_report(example);
    assert r["ok"], r["report"];
    assert len(r["targets"]) == 4;
    # and it is the example the repo ships, minus that file's leading comment
    with open(os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
                           "examples", "ticket-triage", "ticket-triage.agir")) as f {
        shipped = "\n".join([ln for ln in f.read().split("\n") if not ln.startswith("# ")]).rstrip() + "\n";
    }
    assert example == shipped;
}

test "the skill verb prints the file or writes it" {
    (rc, out, err) = _run(["skill"]);
    assert (rc == 0) and (out == skill_text());
    dest = os.path.join(tempfile.mkdtemp(prefix="sigilc_skill_"), "nested", "SKILL.md");
    (rc, out, err) = _run(["skill", "-o", dest]);
    assert rc == 0, out + err;
    with open(dest) as f { assert f.read() == skill_text(); }
    (rc, out, err) = _run(["skill", "extra"]);
    assert rc == 2;
}

test "no command makes a model call" {
    import from jaclang.byllm.llm { BaseLLM, Model }
    calls: list[str] = [];
    def _refuse(*args: any, **kwargs: any) -> any {
        calls.append("call");
        raise RuntimeError("sigilc made a model call");
    }
    saved = [(c, n, getattr(c, n)) for c in [BaseLLM, Model] for n in ["invoke", "__call__"]];
    for (c, n, f) in saved { setattr(c, n, _refuse); }
    try {
        good = _write(LEAN_GOOD);
        (rc, out, err) = _run(["check", good]);
        assert rc == 0, out + err;
        (rc, out, err) = _run(["check", _write(LEAN_GOOD.replace("to: finish", "to: nowhere"))]);
        assert rc == 1;
        for t in ["adk", "openai-agents", "maf", "jac"] {
            (rc, out, err) = _run(["lower", good, "--target", t, "-o", tempfile.mkdtemp(prefix="sigilc_out_")]);
            assert rc == 0, out + err;
        }
    } finally {
        for (c, n, f) in saved { setattr(c, n, f); }
    }
    assert calls == [];
}

# A tool body is parsed and type-checked, never run. This one would leave a file behind
# if sigilc imported it (the top-level line), evaluated its `def` (the default
# argument) or called it.
glob HOSTILE_TOOLS: str = '''tools:
  boom:
    sig: "(name) -> str"
    surface: OBSERVE
    body: |
      open("MARKER.top", "w").write("x")
      def boom(name, _d=open("MARKER.default", "w")):
          open("MARKER.call", "w").write("x")
          return name
''';

test "checking and lowering never execute the AG-IR" {
    marker = os.path.join(tempfile.mkdtemp(prefix="sigilc_hostile_"), "ran");
    path = _write(LEAN_GOOD + HOSTILE_TOOLS.replace("MARKER", marker), "hostile.agir");
    (rc, out, err) = _run(["check", path]);
    assert "boom" not in err, err;
    for t in ["adk", "openai-agents", "maf", "jac"] {
        (rc2, out2, err2) = _run(["lower", path, "--target", t, "-o", tempfile.mkdtemp(prefix="sigilc_out_")]);
        assert rc2 == 0, out2 + err2;
    }
    for suffix in [".top", ".default", ".call"] {
        assert not os.path.exists(marker + suffix), "sigilc executed a tool body (" + suffix + ")";
    }
}

# The conformance programs are what the suite says every backend must run the same.
# The checker has to accept them: a program it refuses is either not portable (fix the
# case) or the checker is wrong (fix the checker).
test "every conformance program passes sigilc check" {
    import from src.compiler.conformance.conformance { load_cases }
    cases: list[any] = list(load_cases());
    assert len(cases) >= 10;
    for cs in cases {
        r = check_report(str(cs["agir"]), "conf_" + str(cs["name"]));
        assert r["ok"], str(cs["name"]) + ": " + str(r["report"])[:600];
    }
}

# ESCALATE and `recover:` (ais-spec §4.6, §10.6) each have rules the lowering cannot
# enforce by itself: a program that breaks one lowers and runs, and does the wrong
# thing. The checker names each one before the gate.
glob RECOVER_BASE: str = '''walker:
  carries:
    task: {type: str, role: input}
    path: {type: str, role: input}
    text: {type: str, produced_by: rd}
nodes:
  - {id: rd, type: OBSERVE, tool: rt, reads: [path], writes: [text], RECOVER}
  - {id: done, type: RETURN, reads: [text]}
edges:
  - {from: rd, to: done}
tools:
  rt: {sig: "(path) -> str", surface: OBSERVE, serves: [rd], body: "def rt(path):\\n    return open(path).read()\\n"}
''';

def _structure_of(text: str) -> str {
    r = check_report(text, "rec", [], False);
    return "\n".join([str(m) for m in list(r["structure"])]);
}

test "check names what is wrong with a recover block" {
    good = RECOVER_BASE.replace("RECOVER", "recover: {attempts: 2, repair: {doc: \"correct the path\"}}");
    assert _structure_of(good) == "", _structure_of(good);
    nodoc = RECOVER_BASE.replace("RECOVER", "recover: {attempts: 2}");
    assert "recover.repair.doc is required" in _structure_of(nodoc);
    writes_own = RECOVER_BASE.replace("RECOVER", "recover: {repair: {doc: \"x\", writes: [text]}}");
    assert "may not write text" in _structure_of(writes_own);
    idle = RECOVER_BASE.replace("RECOVER", "recover: {attempts: 0}");
    assert "does nothing" in _structure_of(idle);
    onret = RECOVER_BASE.replace("RECOVER", "recover: {attempts: 1, repair: {doc: \"x\"}}").replace(
        "- {id: done, type: RETURN, reads: [text]}", "- {id: done, type: RETURN, reads: [text], recover: {attempts: 1}}");
    assert "applies to an executable instruction" in _structure_of(onret);
    act = RECOVER_BASE.replace("type: OBSERVE, tool: rt", "type: ACT, tool: rt").replace(
        "RECOVER", "recover: {attempts: 2, repair: {doc: \"x\"}}");
    assert "not declared idempotent" in _structure_of(act);
    act_ok = act.replace("recover: {attempts: 2,", "idempotent: true, recover: {attempts: 2,");
    assert _structure_of(act_ok) == "", _structure_of(act_ok);
    act_ask = RECOVER_BASE.replace("type: OBSERVE, tool: rt", "type: ACT, tool: rt").replace(
        "RECOVER", "recover: {attempts: 0, escalate: {doc: \"it failed\"}}");
    assert _structure_of(act_ask) == "", _structure_of(act_ask);
}

test "check requires an ESCALATE's outcome to be routed" {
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
    routed = esc.replace("  - EDGES", "  - {from: ask, to: done, guard: \"ask__status == answered\"}\n  - {from: ask, to: done, guard: \"ask__status in {timeout, unavailable, invalid}\"}");
    assert _structure_of(routed) == "", _structure_of(routed);
    nodoc = routed.replace(", doc: \"Proceed?\"", "");
    assert "has no doc" in _structure_of(nodoc);
    num = routed.replace("go: {type: bool", "go: {type: int");
    assert "an answer is a str, a bool or an enum" in _structure_of(num);
}
