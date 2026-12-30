# Tests for sigil_compiler — annex of sigil_compiler.jac (`jac test src/sigil_compiler.jac`).
# The resolution and the parsing run against small fake compilers. The last test
# runs the real one when there is one (CI builds it and sets SIGIL_COMPILER): the
# agent ejects the module the compiler lowers to (eject.jac), and what it ejects must
# be the program `sigil lower --target jac` writes, byte for byte.

import os;
import glob as globmod;
import stat;
import tempfile;

glob _ENV_KEYS: list[str] = ["SIGIL_COMPILER", "SIGIL_COMPILER_HOME", "XDG_DATA_HOME", "PATH", "SIGIL_SLOT_BUDGET", "SIGIL_JAC"];


def _script(path: str, body: str) -> str {
    os.makedirs(os.path.dirname(path), exist_ok=True);
    with open(path, "w") as f { f.write("#!/bin/sh\n" + body + "\n"); }
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH);
    return path;
}


def _saved() -> dict[str, any] {
    return {k: os.environ.get(k) for k in _ENV_KEYS};
}


def _restore(saved: dict[str, any]) -> None {
    for k in _ENV_KEYS {
        if saved[k] is None { os.environ.pop(k, None); } else { os.environ[k] = str(saved[k]); }
    }
}


test "SIGIL_COMPILER names the compiler, and its version is read from it" {
    saved = _saved();
    d = tempfile.mkdtemp(prefix="sigil_cc_");
    try {
        b = _script(os.path.join(d, "sigil"), 'echo "sigil 9.8.7"');
        os.environ["SIGIL_COMPILER"] = b;
        assert compiler_bin() == b;
        assert compiler_version() == "9.8.7";
        os.environ["SIGIL_COMPILER"] = os.path.join(d, "missing");
        assert compiler_bin() == "";
    } finally { _restore(saved); }
}


test "the managed install comes before a sigil on PATH" {
    saved = _saved();
    d = tempfile.mkdtemp(prefix="sigil_cc_");
    try {
        os.environ.pop("SIGIL_COMPILER", None);
        os.environ["SIGIL_COMPILER_HOME"] = os.path.join(d, "home");
        managed = _script(os.path.join(d, "home", "app", "sigil"), 'echo "sigil 1.0.0"');
        _script(os.path.join(d, "path", "sigil"), 'echo "sigil 2.0.0"');
        os.environ["PATH"] = os.path.join(d, "path") + os.pathsep + str(saved["PATH"] or "");
        assert compiler_bin() == managed;
        os.remove(managed);
        assert compiler_bin() == os.path.join(d, "path", "sigil");
    } finally { _restore(saved); }
}


test "the agent's own shim from before the rename is never taken for the compiler" {
    saved = _saved();
    d = tempfile.mkdtemp(prefix="sigil_cc_");
    try {
        os.environ.pop("SIGIL_COMPILER", None);
        os.environ["SIGIL_COMPILER_HOME"] = os.path.join(d, "none");
        shim = _script(os.path.join(d, "path", "sigil"),
                       "# Sigil launcher shim — installed by install.sh\necho \"sigil 0.7.0\"");
        os.environ["PATH"] = os.path.join(d, "path") + os.pathsep + str(saved["PATH"] or "");
        assert not answers_as_compiler(shim);
        assert compiler_bin() != shim;
        other = _script(os.path.join(d, "x", "sigil"), 'echo "Sigil — the skill compiler."');
        assert not answers_as_compiler(other);      # answers, but not as the compiler
    } finally { _restore(saved); }
}


test "lower_with_compiler reads the compiler's report, and passes its refusal on" {
    saved = _saved();
    d = tempfile.mkdtemp(prefix="sigil_cc_");
    try {
        args_log = os.path.join(d, "args");
        os.environ["SIGIL_COMPILER"] = _script(os.path.join(d, "sigil"),
            'echo "$@" > "' + args_log + '"\n'
            + 'echo "lowered to openai-agents: /out/triage/agent.py"\n'
            + 'echo "  (deviation) MUTATE lowers as a whole-value revision"');
        r = lower_with_compiler("name: triage\n", "triage", "openai", "/out");
        assert r["ok"], r;
        assert (r["target"] == "openai-agents") and (r["path"] == "/out/triage/agent.py");
        assert r["deviations"] == ["MUTATE lowers as a whole-value revision"];
        with open(args_log) as f { argv = f.read().split(); }
        assert (argv[0] == "lower") and argv[1].endswith("triage.agir");
        assert argv[2:] == ["--target", "openai", "-o", "/out", "--name", "triage"];
        os.environ["SIGIL_COMPILER"] = _script(os.path.join(d, "bad"),
            'echo "sigil: could not lower x: KeyError: nodes" >&2\nexit 1');
        r = lower_with_compiler("name: x\n", "x", "adk", "/out");
        assert (not r["ok"]) and ("KeyError: nodes" in r["error"]), r;
        os.environ["SIGIL_COMPILER"] = os.path.join(d, "missing");
        r = lower_with_compiler("name: x\n", "x", "adk", "/out");
        assert (not r["ok"]) and ("not installed" in r["error"]) and ("install.sh" in r["error"]), r;
    } finally { _restore(saved); }
}


test "a file is lowered where it is, and named by the compiler unless a name is given" {
    saved = _saved();
    d = tempfile.mkdtemp(prefix="sigil_cc_");
    try {
        args_log = os.path.join(d, "args");
        os.environ["SIGIL_COMPILER"] = _script(os.path.join(d, "sigil"),
            'echo "$@" > "' + args_log + '"\n'
            + 'echo "lowered to adk: /out/greet_user/agent.py"');
        ir = os.path.join(d, "draft.agir");
        with open(ir, "w") as f { f.write("name: greet_user\n"); }
        r = lower_file_with_compiler(ir, "", "adk", "/out");
        assert r["ok"] and (r["path"] == "/out/greet_user/agent.py"), r;
        with open(args_log) as f { argv = f.read().split(); }
        assert argv == ["lower", ir, "--target", "adk", "-o", "/out"], argv;
        # a name that is a path stays inside the temporary directory
        r = lower_with_compiler("name: x\n", "../../escaped/x", "adk", "/out");
        assert r["ok"], r;
        with open(args_log) as f { argv = f.read().split(); }
        assert os.path.basename(argv[1]) == "_.._escaped_x.agir", argv;
        assert argv[-2:] == ["--name", "../../escaped/x"], argv;
        assert not os.path.exists(os.path.join(os.path.dirname(os.path.dirname(argv[1])), "escaped"));
    } finally { _restore(saved); }
}


test "jac_module asks the compiler for the module, and keeps the answer" {
    saved = _saved();
    d = tempfile.mkdtemp(prefix="sigil_cc_");
    try {
        calls = os.path.join(d, "calls");
        # a fake compiler: writes a module naming its --name to the -o path, logs argv
        b = _script(os.path.join(d, "sigil"),
            'echo "$@" >> "' + calls + '"\n'
            + 'out=""; nm=""; while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift;; --name) nm="$2"; shift;; esac; shift; done\n'
            + 'printf "def run() for %s\\n" "$nm" > "$out"');
        os.environ["SIGIL_COMPILER"] = b;
        _MODULE_CACHE.clear();
        assert jac_module("name: a\n", "alpha") == "def run() for alpha\n";
        with open(calls) as f { argv = f.read().split(); }
        assert argv[0] == "lower" and argv[2:5] == ["--target", "jac", "--module"], argv;
        assert argv[-2:] == ["--name", "alpha"], argv;
        # the same document and name again: answered from the cache, no second run
        assert jac_module("name: a\n", "alpha") == "def run() for alpha\n";
        with open(calls) as f { assert len(f.read().splitlines()) == 1; }
        # another name is another module
        assert jac_module("name: a\n", "beta") == "def run() for beta\n";
        # so is another setting the compiler reads: it inherits the environment
        os.environ["SIGIL_SLOT_BUDGET"] = "0";
        jac_module("name: a\n", "alpha");
        with open(calls) as f { assert len(f.read().splitlines()) == 3; }
    } finally { _restore(saved); _MODULE_CACHE.clear(); }
}


def _clear_gate_caches() -> None {
    _GATE_CACHE.clear();
    _G4_CACHE.clear();
    _MODULE_CACHE.clear();
}


test "gate_verdict asks the compiler's gate once per text, and G4 reads that verdict" {
    saved = _saved();
    d = tempfile.mkdtemp(prefix="sigil_cc_gate_");
    try {
        calls = os.path.join(d, "calls");
        b = _script(os.path.join(d, "sigil"),
            'echo "$@ jac=$SIGIL_JAC" >> "' + calls + '"\n'
            + 'case "$*" in *nogate*) echo "sigil: bad" >&2; exit 2;; esac\n'
            + 'echo \'{"ok": false, "report": "gate: FAILED  (COMPILE ok, G4 found 1 issue(s))", '
            + '"compile": {"ok": true, "errors": ""}, "module": "def run() gated", '
            + '"type_unification": ["G4: x"], "overloaded": [], '
            + '"carry_types": {"fixes": ["carry x"], "agir": "fixed"}}\'\n'
            + 'exit 1');
        os.environ["SIGIL_COMPILER"] = b;
        os.environ.pop("SIGIL_JAC", None);
        _clear_gate_caches();
        v = gate_verdict("name: a\n", "alpha");
        assert (not v["ok"]) and v["compile"]["ok"] and (v["type_unification"] == ["G4: x"]), v;
        with open(calls) as f { lines = f.read().splitlines(); }
        argv = lines[0].split();
        assert argv[0] == "check" and argv[2:4] == ["--gate", "--json"], argv;
        assert ("--name" in argv) and ("alpha" in argv) and ("--no-typecheck" not in argv), argv;
        j = _jac_bin();
        if os.path.isfile(j) { assert lines[0].endswith(" jac=" + j), lines[0]; }
        # the same text and name again, G4 on it, and its module: one run between them
        gate_verdict("name: a\n", "alpha");
        assert g4_verdict("name: a\n")["carry_types"]["fixes"] == ["carry x"];
        assert jac_module("name: a\n", "alpha") == "def run() gated";
        with open(calls) as f { assert len(f.read().splitlines()) == 1; }
        # G4 on a text no verdict has seen: one run, without jac check
        g4_verdict("name: b\n");
        with open(calls) as f { lines = f.read().splitlines(); }
        assert (len(lines) == 2) and ("--no-typecheck" in lines[1].split()), lines;
        # a SIGIL_JAC already set is the one the compiler checks with
        os.environ["SIGIL_JAC"] = "/nowhere/jac";
        gate_verdict("name: c\n", "gamma");
        with open(calls) as f { assert f.read().splitlines()[-1].endswith(" jac=/nowhere/jac"); }
        # anything but a verdict is a refusal, with the compiler's sentence
        msg = "";
        try { gate_verdict("name: nogate\n", "nogate"); } except LowerError as e { msg = str(e); }
        assert msg == "sigil: bad", msg;
    } finally { _restore(saved); _clear_gate_caches(); }
}

test "a refusal raises LowerError with the compiler's own sentence" {
    saved = _saved();
    d = tempfile.mkdtemp(prefix="sigil_cc_");
    try {
        b = _script(os.path.join(d, "sigil"),
            'echo "sigil: could not lower $2: ValueError: entry #1 has no name  [at compiler.impl.jac:107 in _items]" >&2\n'
            + 'echo "  run \\`sigil check $2\\` for what is wrong with it" >&2\nexit 1');
        os.environ["SIGIL_COMPILER"] = b;
        _MODULE_CACHE.clear();
        msg = "";
        try { jac_module("tools: [x]\n", "bad"); }
        except LowerError as e { msg = str(e); }
        assert msg == "ValueError: entry #1 has no name  [at compiler.impl.jac:107 in _items]", repr(msg);
        # a refusal is not cached: the next attempt asks again
        assert not _MODULE_CACHE;
        os.environ["SIGIL_COMPILER"] = os.path.join(d, "missing");
        msg = "";
        try { jac_module("name: a\n", "a"); }
        except LowerError as e { msg = str(e); }
        assert "not installed" in msg, msg;
    } finally { _restore(saved); _MODULE_CACHE.clear(); }
}


test "compile --target takes jac and the framework targets, and names an unknown one" {
    for t in ["", "jac", "adk", "maf", "openai-agents", "google-adk", "ADK"] {
        assert compile_target_error(t) == "", t;
    }
    err = compile_target_error("langgraph");
    assert ("unknown --target 'langgraph'" in err) and ("openai-agents" in err), err;
}


test "compile refuses an unknown --target before the lift, and exits 2" {
    # Before the lift: SIGIL_REQUIRE_CONNECTION=0 lets the command past the
    # connection check, so a target checked only after the lift would reach the model
    # here (and fail some other way, or hang until the timeout).
    import subprocess;
    import from .sigil_runtime { _jac_bin }
    d = tempfile.mkdtemp(prefix="sigil_cc_target_");
    skill = os.path.join(d, "SKILL.md");
    with open(skill, "w") as f { f.write("---\nname: hello\ndescription: Say hello.\n---\n# Hello\n\nSay hello.\n"); }
    env = dict(os.environ);
    env.update({"SIGIL_HOME": os.path.join(d, "home"), "SIGIL_NO_DAEMON": "1", "SIGIL_NO_SERVE": "1",
                "SIGIL_REQUIRE_CONNECTION": "0"});
    main = os.path.join(os.path.dirname(os.path.abspath(__file__)), "main.jac");
    r = subprocess.run([_jac_bin(), "run", "--no-serve", main, "--", "compile", skill, "--target", "langgraph"],
                       capture_output=True, text=True, timeout=600, env=env, stdin=subprocess.DEVNULL);
    assert r.returncode == 2, str(r.returncode) + "\n" + r.stdout[-1500:] + r.stderr[-1500:];
    assert "unknown --target 'langgraph'" in r.stderr, r.stderr[-1500:];
}
