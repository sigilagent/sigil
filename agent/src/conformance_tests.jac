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
import shlex;
import shutil;
import tempfile;

import from .compiler.mechanical.compiler { transpile_ir }
import from .compiler.mechanical.jacbin { jac_command }
import from .conformance_shared {
    load_cases, prepare, expected, compare, verdict, write_inputs,
    jac_env, jac_collect, JAC_DRIVER
}


# Run every run of one case on this backend. Returns one (run id, passed, message)
# per run; the lowered module is written once and reused across the case's runs.
def run_case(cs: dict[str, any]) -> list[any] {
    out: list[any] = [];
    name = "conf_" + str(cs["name"]);
    # INSIDE the project, not the system temp dir: `jac run` gives a file the project's
    # provisioned dependencies only when it sits in the project tree, and byLLM's
    # MockLLM lives behind the model backend. From /tmp every run with a model slot
    # failed on a machine whose only copy of that backend is the project's (CI).
    base_dir = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "build", "conformance");
    os.makedirs(base_dir, exist_ok=True);
    home = tempfile.mkdtemp(prefix="run_", dir=base_dir);
    prog = os.path.join(home, name + ".jac");
    with open(prog, "w") as f { f.write(str(transpile_ir(str(prepare(cs)), name)) + str(JAC_DRIVER)); }
    (jac_argv, jac_env_base) = jac_command();
    assert jac_argv, "no jac to run the lowered program with";
    for r in list(cs["runs"]) {
        cwd = os.path.join(home, str(r["id"]));
        os.makedirs(cwd, exist_ok=True);
        write_inputs(r, cwd);
        envs: dict[str, str] = dict(jac_env(cs, r, cwd));
        # os.system, not subprocess: other suites in the same `jac test` process leave
        # the runtime's Popen patch installed (see src/lowering_fix_tests.jac).
        cmd = ("cd " + shlex.quote(cwd) + " && env "
               + " ".join([shlex.quote(str(k) + "=" + str(v)) for (k, v) in envs.items()]) + " "
               + " ".join([shlex.quote(str(a)) for a in list(jac_argv) + ["run", "--no-serve", prog]])
               + " > run.log 2>&1");
        os.system(cmd);
        diffs: list[str] = list(compare(expected(cs, r), jac_collect(cs, r, cwd)));
        v: any = verdict(cs, "jac", diffs);
        out.append([str(r["id"]), bool(v[0]), str(v[1])]);
    }
    shutil.rmtree(home, ignore_errors=True);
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
