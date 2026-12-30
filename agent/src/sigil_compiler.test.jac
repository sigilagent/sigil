# Tests for sigil_compiler — annex of sigil_compiler.jac (`jac test src/sigil_compiler.jac`).
# The resolution and the parsing run against small fake compilers. The last test
# runs the real one when there is one (CI builds it and sets SIGIL_COMPILER): the
# agent ejects the module the compiler lowers to (eject.jac), and what it ejects must
# be the program `sigil lower --target jac` writes, byte for byte.

import os;
import glob as globmod;
import stat;
import tempfile;

glob _ENV_KEYS: list[str] = ["SIGIL_COMPILER", "SIGIL_COMPILER_HOME", "XDG_DATA_HOME", "PATH", "SIGIL_SLOT_BUDGET"];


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


test "the agent's eject of the compiler's module is the compiler's program, byte for byte" {
    import from .compiler.ai.eject { eject_program }
    import from .conformance_shared { load_cases }
    b = compiler_bin();
    if not b {
        assert not os.environ.get("CI"), "CI must build the compiler and set SIGIL_COMPILER";
        print("no compiler here: the byte-for-byte check did not run");
        return;
    }
    repo = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))));
    texts: list[tuple[str, str]] = [];
    for p in sorted(globmod.glob(os.path.join(repo, "examples", "*", "*.agir"))) {
        with open(p) as f { texts.append((os.path.splitext(os.path.basename(p))[0].replace("-", "_"), f.read())); }
    }
    for cs in load_cases() { texts.append(("conf_" + str(cs["name"]), str(cs["agir"]))); }
    assert len(texts) > 3, texts;
    out = tempfile.mkdtemp(prefix="sigil_cc_eq_");
    differ: list[str] = [];
    for (name, text) in texts {
        r = lower_with_compiler(text, name, "jac", os.path.join(out, name + ".jac"));
        assert r["ok"], name + ": " + str(r["error"]);
        with open(str(r["path"])) as f { theirs = f.read(); }
        if theirs != str(eject_program(str(jac_module(text, name)), name)) { differ.append(name); }
    }
    assert not differ, "the agent and the compiler eject these differently: " + ", ".join(differ);
}
