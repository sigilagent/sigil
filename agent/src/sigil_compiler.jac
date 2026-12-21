"""The Sigil compiler, as the agent reaches it.

The compiler, `sigil` (compiler/ in the repository), is a program of its own: AG-IR
in, an agent for each target out, with no model call. The agent lowers a SKILL.md to
AG-IR; what it hands a person for a target is the compiler's output. `sigil-agent
lower` and a compile's `--target <framework>` go through here.

Which compiler, first found:
    $SIGIL_COMPILER                 a path to the binary
    the managed install             $SIGIL_COMPILER_HOME/app/sigil (default
                                    ${XDG_DATA_HOME:-~/.local/share}/sigil/app/sigil),
                                    where the compiler's installer puts it
    `sigil` on PATH                 when it answers `sigil version` as the compiler
                                    (an agent shim from before the rename does not)
    this checkout's build           ../compiler/dist/sigil/sigil, beside agent/
"""

import os;
import re;
import shutil;
import tempfile;
import subprocess;
import from .sigil_runtime { project_root }

glob FRAMEWORK_TARGETS: list[str] = ["adk", "maf", "openai-agents"];

# Other names the compiler accepts for a framework target.
glob TARGET_ALIASES: dict[str, str] = {
    "google-adk": "adk", "openai": "openai-agents", "agentkit": "openai-agents",
    "openai-agentkit": "openai-agents", "agents-sdk": "openai-agents",
    "microsoft": "maf", "agent-framework": "maf", "microsoft-agent-framework": "maf"
};

glob INSTALL_HINT: str = "curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install.sh | SIGIL_COMPILER_ONLY=1 bash";


def is_framework_target(target: str) -> bool {
    t = str(target).lower();
    return (t in FRAMEWORK_TARGETS) or (t in TARGET_ALIASES);
}


# The file that runs: `p`, or `p.exe` beside it.
def _exe(p: str) -> str {
    if not p { return ""; }
    if os.path.isfile(p + ".exe") { return p + ".exe"; }
    return p if os.path.isfile(p) else "";
}


# A `sigil` on PATH is the compiler when `sigil version` says so. Until the rename
# the agent's own shim sat there under that name, and it is refused by its header
# before it is ever run.
def answers_as_compiler(path: str) -> bool {
    try {
        with open(path, "rb") as f { head = f.read(512); }
        if b"Sigil launcher shim" in head { return False; }
        r = subprocess.run([path, "version"], capture_output=True, text=True, timeout=60);
    } except Exception { return False; }
    return (r.returncode == 0) and str(r.stdout).startswith("sigil ");
}


def managed_compiler() -> str {
    home = os.environ.get("SIGIL_COMPILER_HOME", "");
    if not home {
        data = os.environ.get("XDG_DATA_HOME", "") or os.path.join(os.path.expanduser("~"), ".local", "share");
        home = os.path.join(data, "sigil");
    }
    return _exe(os.path.join(home, "app", "sigil"));
}


# The compiler binary, or "" when there is none (see the module docstring).
def compiler_bin() -> str {
    forced = os.environ.get("SIGIL_COMPILER", "");
    if forced { return _exe(forced); }
    managed = managed_compiler();
    if managed { return managed; }
    on_path = shutil.which("sigil");
    if on_path and answers_as_compiler(str(on_path)) { return str(on_path); }
    return _exe(os.path.join(os.path.dirname(project_root()), "compiler", "dist", "sigil", "sigil"));
}


def no_compiler_message() -> str {
    return ("the Sigil compiler (`sigil`) is not installed. `sigil-agent update` installs it, "
            + "or on its own: " + INSTALL_HINT);
}


# Run the compiler: (exit status, stdout, stderr). 127 when there is no compiler.
def run_compiler(args: list[str], timeout: int = 600) -> tuple[int, str, str] {
    b = compiler_bin();
    if not b { return (127, "", no_compiler_message()); }
    try {
        r = subprocess.run([b] + [str(a) for a in args], capture_output=True, text=True, timeout=timeout);
    } except Exception as e {
        return (127, "", "could not run the Sigil compiler (" + b + "): " + str(e));
    }
    return (int(r.returncode), str(r.stdout), str(r.stderr));
}


# The compiler's version ("" when there is none): `sigil version` prints "sigil X".
def compiler_version() -> str {
    (rc, out, err) = run_compiler(["version"], 60);
    if (rc != 0) or (not out.startswith("sigil ")) { return ""; }
    return out.split()[1] if len(out.split()) > 1 else "";
}


# Lower one AG-IR file with the compiler: `sigil lower <path> --target <t>`. `out` is
# the directory (or, for jac, the .jac file) to write. `name` is passed as --name
# only when given, so with none the compiler names the program as `sigil lower`
# would (the AG-IR's own name, else the file's). Returns {ok, target, path,
# deviations, error}; `error` is the compiler's own message when it refused.
def lower_file_with_compiler(path: str, name: str, target: str, out: str) -> dict[str, any] {
    res: dict[str, any] = {"ok": False, "target": str(target), "path": "", "deviations": [], "error": ""};
    args = ["lower", str(path), "--target", str(target), "-o", out if out else os.getcwd()];
    if name { args += ["--name", str(name)]; }
    (rc, so, se) = run_compiler(args);
    for line in so.splitlines() {
        if line.startswith("lowered to ") and (": " in line) {
            head = line[len("lowered to "):];
            res["target"] = head.split(": ", 1)[0];
            res["path"] = head.split(": ", 1)[1].strip();
        } elif line.strip().startswith("(deviation) ") {
            res["deviations"].append(line.strip()[len("(deviation) "):]);
        }
    }
    res["ok"] = (rc == 0) and bool(res["path"]);
    if not res["ok"] { res["error"] = (se.strip() or so.strip() or ("exit status " + str(rc))); }
    return res;
}


# Lower one AG-IR text: written to a temporary file (named for `name`, with only the
# characters a file name may safely hold), then lower_file_with_compiler.
def lower_with_compiler(ir_text: str, name: str, target: str, out: str) -> dict[str, any] {
    tmp = tempfile.mkdtemp(prefix="sigil_agent_lower_");
    try {
        stem = re.sub(r"[^0-9A-Za-z_.-]", "_", str(name or "agent")).strip(".") or "agent";
        src = os.path.join(tmp, stem + ".agir");
        with open(src, "w", encoding="utf-8") as f { f.write(ir_text); }
        return lower_file_with_compiler(src, name, target, out);
    } finally { shutil.rmtree(tmp, ignore_errors=True); }
}
