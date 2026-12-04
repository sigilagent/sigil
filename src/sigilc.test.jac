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
    assert sorted([str(t["target"]) for t in r["targets"]]) == ["adk", "maf", "openai-agents"];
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

test "targets, version and help" {
    (rc, out, err) = _run(["targets"]);
    assert (rc == 0) and (out.split() == ["adk", "maf", "openai-agents"]);
    (rc, out, err) = _run(["version"]);
    assert (rc == 0) and out.startswith("sigilc ") and ("unknown" not in out);
    (rc, out, err) = _run([]);
    assert (rc == 0) and ("sigilc check" in out);
    (rc, out, err) = _run(["solve", "something"]);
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
        for t in ["adk", "openai-agents", "maf"] {
            (rc, out, err) = _run(["lower", good, "--target", t, "-o", tempfile.mkdtemp(prefix="sigilc_out_")]);
            assert rc == 0, out + err;
        }
    } finally {
        for (c, n, f) in saved { setattr(c, n, f); }
    }
    assert calls == [];
}
