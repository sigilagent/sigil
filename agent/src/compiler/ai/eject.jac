"""AI compiler — eject: package a compiled skill as ONE runnable program.

The compiler writes the program (`sigil lower --target jac`): the lowered module,
which carries its whole runtime, plus a CLI entry shim (argv -> task, model from
env, print the report), an MCP server and a `jac run` shebang. The agent writes it
out executable and ships the skill's other files beside it:

    sigil-agent compile SKILL.md -e agent.jac
    ./agent.jac "extract the tables from report.pdf"     # SIGIL_MODEL=... to pick the model

The AG-IR stays on the graph (TaskGraph.agir) — compile-time provenance never
rides the runnable (and never enters a prompt).
"""

import os;
import shutil;
import from src.sigil_compiler { jac_program }


# The program itself is the compiler's (`sigil lower --target jac`): the agent
# hands it the AG-IR and writes what comes back, so `compile -e` and `sigil lower`
# eject the same file.
def eject_skill(ir_text: str, name: str, path: str) -> str {
    return write_program(jac_program(ir_text, name), path);
}


glob _SIDECAR_SKIP: list[str] = ["SKILL.md", "LICENSE", "LICENSE.txt", "LICENSE.md"];

def copy_skill_sidecars(skill_dir: str, out_path: str) -> list[str] {
    # Copy the skill's remaining files next to the ejected artifact.
    #
    # Bundling embodies what it can, but embodiment is best-effort: a file can
    # exceed the budget, an author can carry only part of a reference, and some
    # payloads (templates, fixtures, data) are not text to embody at all.
    # Shipping the rest beside the artifact is the ESCAPE HATCH — if the
    # compiled program still reaches for `forms.md` or `scripts/rearrange.py` at
    # run time, it finds it instead of falling back to a guess.
    #
    # Best-effort by design: failing to copy an extra must never fail a compile
    # that already produced a runnable artifact.
    copied: list[str] = [];
    if (not skill_dir) or (not os.path.isdir(skill_dir)) { return copied; }
    dest = os.path.dirname(os.path.abspath(out_path));
    if not dest { return copied; }
    try { os.makedirs(dest, exist_ok=True); } except Exception { return copied; }
    for (dpath, dirs, fnames) in os.walk(skill_dir) {
        dirs[:] = [d for d in dirs if not str(d).startswith(".")];
        rd = os.path.relpath(dpath, skill_dir);
        for f in sorted(fnames) {
            if str(f).startswith(".") { continue; }
            rel = str(f) if rd == "." else os.path.join(rd, str(f));
            if (rd == ".") and (str(f) in _SIDECAR_SKIP) { continue; }
            src = os.path.join(dpath, str(f));
            dst = os.path.join(dest, rel);
            # Never let a sidecar land ON the artifact. Guarding the SOURCE
            # only catches copying a file onto itself; the real hazard is a
            # DIFFERENT file whose destination is the ejected path — a skill
            # directory that ships its own `agent.jac` silently overwrote the
            # program that was just compiled, so the eject was the skill's
            # hand-written agent rather than sigil's output.
            if os.path.abspath(dst) == os.path.abspath(out_path) { continue; }
            if os.path.abspath(src) == os.path.abspath(out_path) { continue; }
            try {
                os.makedirs(os.path.dirname(dst), exist_ok=True);
                shutil.copy2(src, dst);
                copied.append(rel);
            } except Exception { continue; }
        }
    }
    return copied;
}

def write_program(text: str, path: str) -> str {
    d = os.path.dirname(path);
    if d { os.makedirs(d, exist_ok=True); }
    with open(path, "w") as f { f.write(text); }
    os.chmod(path, 0o755);
    return path;
}
