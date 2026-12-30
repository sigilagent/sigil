"""The conformance suite on the Jac/OSP backend.

The cases, and what a case is, live with the compiler, in
compiler/src/compiler/conformance/ (loaded through src/conformance_shared.py). The
same cases run on Google ADK, the OpenAI Agents SDK and Microsoft Agent Framework in
compiler/src/compiler/mechanical/conformance_test.py, and through `sigil check`,
against the same expectations. A program
that means one thing on those and another here is a bug in one of the backends, and
this is where it shows.

Each run: lower the case with the mechanical compiler, append a driver that hands
`run()` a scripted MockLLM, execute it as its own `jac run` process in a scratch
directory, and compare what it left behind (node visits, the snapshot the last tool
wrote, files, the prompts the slots were sent).

Run with `jac test src/conformance_tests.jac`. Offline; needs the project's model
backend installed (byLLM's MockLLM lives behind it), as every other suite here does.
"""

import os;
import shutil;
import subprocess;
import tempfile;

import from .sigil_compiler { jac_module as transpile_ir }
import from .sigil_runtime { _jac_bin }
import from .conformance_shared {
    load_cases, prepare, expected, compare, verdict, write_inputs,
    jac_env, jac_collect, jac_log, JAC_DRIVER
}

# How long one `jac run` of a case may take before it counts as hung (seconds). The
# slowest case takes a few seconds; SIGIL_CONFORMANCE_TIMEOUT overrides.
glob RUN_TIMEOUT: int = int(os.environ.get("SIGIL_CONFORMANCE_TIMEOUT") or "300");


# Run every run of one case on this backend. Returns one (run id, passed, message)
# per run; the lowered module is written once and reused across the case's runs. A
# case whose runs all pass leaves nothing behind; a failed run's directory (its
# run.log, progress.jsonl, prompts) is kept, and the message names it and carries the
# log's tail, which is all CI shows. `driver` and `timeout` are for the harness's own
# tests below.
def run_case(cs: dict[str, any], driver: str = JAC_DRIVER, timeout: int = RUN_TIMEOUT) -> list[any] {
    out: list[any] = [];
    name = "conf_" + str(cs["name"]);
    # INSIDE the project, not the system temp dir: `jac run` gives a file the project's
    # provisioned dependencies only when it sits in the project tree, and byLLM's
    # MockLLM lives behind the model backend. From /tmp every run with a model slot
    # failed on a machine whose only copy of that backend is the project's (CI).
    base_dir = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "build", "conformance");
    os.makedirs(base_dir, exist_ok=True);
    home = tempfile.mkdtemp(prefix="run_", dir=base_dir);
    keep = False;
    try {
        prog = os.path.join(home, name + ".jac");
        with open(prog, "w") as f { f.write(str(transpile_ir(str(prepare(cs)), name)) + str(driver)); }
        jac_argv = [_jac_bin()];
        jac_env_base: dict[str, str] = dict(os.environ);
        for r in list(cs["runs"]) {
            cwd = os.path.join(home, str(r["id"]));
            os.makedirs(cwd, exist_ok=True);
            write_inputs(r, cwd);
            envs: dict[str, str] = dict(jac_env_base);
            envs.pop("SIGIL_HUMAN_ANSWERS", None);
            envs.update(dict(jac_env(cs, r, cwd)));
            got: any = None;
            with open(os.path.join(cwd, "run.log"), "w") as lg {
                try {
                    subprocess.run(list(jac_argv) + ["run", "--no-serve", prog], cwd=cwd, env=envs,
                                   stdin=subprocess.DEVNULL, stdout=lg, stderr=subprocess.STDOUT,
                                   timeout=timeout);
                } except subprocess.TimeoutExpired {
                    got = {"crash": "jac run did not finish in " + str(timeout) + "s (SIGIL_CONFORMANCE_TIMEOUT)"};
                }
            }
            if got is None { got = jac_collect(cs, r, cwd); }
            diffs: list[str] = list(compare(expected(cs, r), got));
            v: any = verdict(cs, "jac", diffs);
            msg = str(v[1]);
            if not v[0] {
                keep = True;
                msg = msg + "\n    kept in " + cwd + "; run.log ends:\n" + str(jac_log(cwd))[-3000:];
            }
            out.append([str(r["id"]), bool(v[0]), msg]);
        }
    } finally {
        if not keep { shutil.rmtree(home, ignore_errors=True); }
    }
    return out;
}


test "every conformance case behaves on Jac as it must on every backend" {
    failures: list[str] = [];
    total = 0;
    for cs in load_cases() {
        for res in run_case(cs) {
            total += 1;
            label = str(cs["name"]) + "/" + str(res[0]);
            if res[1] {
                print("  ok    " + label + (("   [" + str(res[2])[:140] + "]") if res[2] else ""));
            } else {
                print("  FAIL  " + label + "   " + str(res[2]));
                failures.append(label + ": " + str(res[2]));
            }
        }
    }
    assert total > 0, "no conformance cases were found";
    assert not failures, str(len(failures)) + " of " + str(total) + " run(s) do not conform:\n" + "\n".join(failures);
}


# The harness itself. faults/route_dead_end expects the dead-end fault; each driver
# below breaks the run in a way that also ends without a report (run() raises a
# TypeError, the module does not compile, the process hangs), and the run must FAIL:
# a crash is never the fault a case expects. Its kept directory is then removed.
test "a crash of the Jac backend or its driver never passes as the expected fault" {
    import from .conformance_shared { find, CRASHED }
    (cs, r) = find("faults", "route_dead_end");
    one: dict[str, any] = dict(cs);
    one["runs"] = [r];
    sabotaged: list[tuple[str, str, int, str]] = [
        ("run() raises TypeError",
         str(JAC_DRIVER).replace("_cf_rep = run(", "len(json.loads(\"5\"));\n        _cf_rep = run("),
         120, "run() raised TypeError"),
        ("the module does not compile", str(JAC_DRIVER) + "\nthis is not jac;\n", 120,
         "the program did not finish"),
        ("the run hangs",
         str(JAC_DRIVER).replace("_cf_rep = run(", "time.sleep(120);\n        _cf_rep = run(").replace(
             "import json;", "import json;\n    import time;"),
         15, "did not finish in 15s")
    ];
    for (what, driver, limit, says) in sabotaged {
        res = run_case(one, driver, limit)[0];
        msg = str(res[2]);
        assert " kept in " in msg, what + ": the failed run's directory was not kept: " + msg;
        kept = msg.split(" kept in ")[1].split(";")[0];
        has_log = os.path.isfile(os.path.join(kept, "run.log"));
        shutil.rmtree(os.path.dirname(kept), ignore_errors=True);
        assert has_log, what + ": the failed run's run.log is gone";
        assert not res[1], what + ": passed as the expected fault: " + msg;
        assert msg.startswith(str(CRASHED)) and (says in msg), what + ": " + msg;
    }
}


# A case that cannot even be lowered raises out of run_case, and leaves no run_*
# directory behind.
test "a case that does not lower leaves nothing in build/conformance" {
    import from .conformance_shared { find }
    (cs, _r) = find("faults", "route_dead_end");
    bad: dict[str, any] = dict(cs);
    bad["agir"] = "walker: [not, a, program";
    base = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "build", "conformance");
    os.makedirs(base, exist_ok=True);
    before = set(os.listdir(base));
    raised = False;
    try { run_case(bad); } except Exception { raised = True; }
    assert raised, "a case with no program lowered";
    left = sorted(set(os.listdir(base)) - before);
    for d in left { shutil.rmtree(os.path.join(base, d), ignore_errors=True); }
    assert not left, "left behind: " + str(left);
}
