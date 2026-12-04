"""Where `jac check` comes from: the command COMPILE type-checks a lowered module with.

The full CLI runs under a jac the launcher has already pinned, so it uses that one:
$SIGIL_JAC, then the `jac` on PATH. The lean compiler (src/sigilc.jac) ships as one
self-contained binary and runs on machines with no jac at all. That binary is the
jac runtime with the app sealed onto it, so the checker is already inside it: the
runtime's own Python can run `-m jaclang check`. Using it also means the lean
compiler always checks with the jac it was built and tested on, whatever else is on
PATH.
"""

import os;
import sys;
import shutil;


# True inside a `jac build --as binary` artifact (the launcher exports where the
# sealed app image sits in the executable).
def sealed() -> bool {
    return bool(os.environ.get("JAC_APP_OVERLAY_OFF"));
}


# The runtime's own interpreter + jaclang, as (argv prefix, PYTHONPATH), or ([], "")
# when this process is not running on a bundled jac runtime.
def _embedded() -> tuple[list[str], str] {
    try {
        import jaclang;
        site = os.path.dirname(os.path.dirname(os.path.abspath(str(jaclang.__file__))));
    } except Exception {
        return ([], "");
    }
    base = str(getattr(sys, "base_prefix", "") or "");
    ver = "python" + str(sys.version_info[0]) + "." + str(sys.version_info[1]);
    for cand in [os.path.join(base, "bin", ver), os.path.join(base, "bin", "python3"),
                 os.path.join(base, "python.exe"), os.path.join(base, "bin", "python.exe")] {
        if base and os.path.isfile(cand) { return ([cand, "-m", "jaclang"], site); }
    }
    return ([], "");
}


def _installed() -> list[str] {
    env = os.environ.get("SIGIL_JAC", "");
    if env and os.path.isfile(env) { return [env]; }
    w = shutil.which("jac");
    if w { return [str(w)]; }
    home = os.path.expanduser("~/.local/bin/jac");
    return [home] if os.path.isfile(home) else [];
}


# The command that runs jac, as (argv prefix, environment for the child). Append
# the verb and its arguments: `argv + ["check", path]`. ([], {}) means no jac can
# be run from here. $SIGIL_JAC always wins. A sealed binary then prefers its own
# runtime; everything else prefers the installed jac and falls back to the runtime.
def jac_command() -> tuple[list[str], dict[str, str]] {
    env: dict[str, str] = dict(os.environ);
    forced = os.environ.get("SIGIL_JAC", "");
    if forced and os.path.isfile(forced) { return ([forced], env); }
    (emb, site) = _embedded();
    inst = _installed();
    if inst and not (sealed() and emb) { return (inst, env); }
    if emb {
        # The child is plain jac, not this app: without these it would try to run
        # the sealed image out of the interpreter's own file.
        for k in ["JAC_APP_OVERLAY_OFF", "JAC_APP_OVERLAY_LEN"] { env.pop(k, None); }
        env["PYTHONPATH"] = site;
        return (emb, env);
    }
    return ([], {});
}
