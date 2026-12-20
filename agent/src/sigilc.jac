"""sigilc — the lean Sigil compiler: check an AG-IR, lower it to an agent framework.

    sigilc check <file.agir> [--target <t>]... [--name <name>] [--json]
    sigilc lower <file.agir> --target adk|openai-agents|maf|jac [-o <dir>] [--name <name>]
    sigilc targets
    sigilc skill [-o <file>]
    sigilc version

This is the mechanical half of Sigil on its own. It reads an AG-IR that already
exists (hand-written, or written by the coding agent you already use), runs the
same gate `sigil gate` runs, and lowers the text to a Google ADK, OpenAI Agents SDK
or Microsoft Agent Framework program, or to a Jac program (Sigil's own back-end). It makes no model call, opens no network
connection, starts no server and keeps no state: every command reads the file it
is given and writes only where `-o` points.

The full CLI (src/main.jac) has the same two verbs as `gate` and `lower`; both call
the functions this file calls (src/compiler/check.jac, src/compiler/mechanical/
targets.jac). What this entry point leaves out is everything else main.jac imports:
the agent, the graph, the lift, the chat, the Observatory.

Exit status: 0 ok, 1 the AG-IR failed a check, 2 the command line was wrong.
"""

import os;
import sys;
import json;
import from src.compiler.check { check_report, agir_name, jac_available, all_targets, is_target, lower_jac }
import from src.compiler.mechanical.targets { eject_to }
import from src.compiler.ai.eject { write_program }

glob USAGE: str = "\n".join([
    "sigilc - check an AG-IR and lower it to an agent framework (no model call)",
    "",
    "  sigilc check <file.agir> [--target <t>]... [--name <name>] [--json]",
    "      check names (edges, carries, guards), run the gate (COMPILE, G4,",
    "      G2_OVERLOAD), then lower to each target and parse what it emits.",
    "      No --target checks every target.",
    "  sigilc lower <file.agir> --target <t> [-o <dir>] [--name <name>]",
    "      write <dir>/<name>/agent.py for a framework target, or <dir>/<name>.jac",
    "      for --target jac (default dir: the current one)",
    "  sigilc targets",
    "      list the targets",
    "  sigilc skill [-o <file>]",
    "      print the skill file that teaches a coding agent to write an AG-IR and use",
    "      this compiler; -o writes it to a file instead",
    "  sigilc version",
    "",
    "exit status: 0 ok, 1 the AG-IR failed a check, 2 bad command line"
]);


# The version this build carries: [project] version of the jac.toml beside src/.
# A checkout has the repo's; the binary has the one tools/build-lean.sh generated
# from it, sealed in next to the code.
def version() -> str {
    here = os.path.dirname(os.path.abspath(__file__));
    try {
        import tomllib;
        with open(os.path.join(os.path.dirname(here), "jac.toml"), "rb") as f {
            return str(tomllib.load(f)["project"]["version"]);
        }
    } except Exception {
        return "unknown";
    }
}


def _read(path: str) -> str {
    with open(path, encoding="utf-8") as f { return f.read(); }
}


def _default_name(path: str, text: str) -> str {
    n = agir_name(text);
    return n if n != "untitled_agent" else os.path.splitext(os.path.basename(path))[0];
}


# argv after the verb -> (positional args, {flag: [values]}). Flags in `multi` may
# repeat; flags in `bare` take no value.
def _parse(args: list[str], bare: list[str]) -> tuple[list[str], dict[str, list[str]]] {
    pos: list[str] = [];
    opts: dict[str, list[str]] = {};
    i = 0;
    while i < len(args) {
        a = str(args[i]);
        if a.startswith("-") and (a != "-") {
            if a in bare { opts.setdefault(a, []).append("1"); }
            elif i + 1 < len(args) { opts.setdefault(a, []).append(str(args[i + 1])); i += 1; }
            else { raise ValueError(a + " needs a value"); }
        } else {
            pos.append(a);
        }
        i += 1;
    }
    return (pos, opts);
}


def _opt(opts: dict[str, list[str]], names: list[str]) -> str {
    for n in names {
        if n in opts { return str(opts[n][-1]); }
    }
    return "";
}


def cmd_check(args: list[str]) -> int {
    (pos, opts) = _parse(args, ["--json"]);
    if len(pos) != 1 {
        print("usage: sigilc check <file.agir> [--target <t>]... [--name <name>] [--json]", file=sys.stderr);
        return 2;
    }
    text = _read(pos[0]);
    name = _opt(opts, ["--name"]) or _default_name(pos[0], text);
    targets = [t.lower() for t in list(opts.get("--target") or [])];
    for t in targets {
        if not is_target(t) {
            print("sigilc: unknown target '" + t + "' (one of " + ", ".join(all_targets()) + ")", file=sys.stderr);
            return 2;
        }
    }
    r = check_report(text, name, targets, jac_available());
    if "--json" in opts {
        print(json.dumps({"ok": r["ok"], "name": name, "typechecked": r["typechecked"],
                          "report": r["report"], "structure": r["structure"], "targets": r["targets"]}, indent=2));
    } else {
        print(r["report"]);
    }
    return 0 if r["ok"] else 1;
}


def cmd_lower(args: list[str]) -> int {
    (pos, opts) = _parse(args, []);
    target = _opt(opts, ["--target"]).lower();
    if (len(pos) != 1) or (not target) {
        print("usage: sigilc lower <file.agir> --target " + "|".join(all_targets()) + " [-o <dir>] [--name <name>]", file=sys.stderr);
        return 2;
    }
    if not is_target(target) {
        print("sigilc: unknown target '" + target + "' (one of " + ", ".join(all_targets()) + ")", file=sys.stderr);
        return 2;
    }
    text = _read(pos[0]);
    name = _opt(opts, ["--name"]) or _default_name(pos[0], text);
    out_dir = os.path.abspath(_opt(opts, ["-o", "--out"]) or os.getcwd());
    try {
        if target == "jac" {
            # one runnable file, not a package: <dir>/<name>.jac, executable. An -o
            # that already names a .jac file is that file, as in `sigil lower`.
            jac_dest = out_dir if out_dir.endswith(".jac") else os.path.join(out_dir, name.replace("-", "_") + ".jac");
            jac_path = write_program(lower_jac(text, name), jac_dest);
            print("lowered to jac: " + str(jac_path));
            return 0;
        }
        r = eject_to(target, text, name, out_dir);
    } except Exception as e {
        print("sigilc: could not lower " + pos[0] + ": " + type(e).__name__ + ": " + str(e), file=sys.stderr);
        print("  run `sigilc check " + pos[0] + "` for what is wrong with it", file=sys.stderr);
        return 1;
    }
    print("lowered to " + str(r["target"]) + ": " + str(r["path"]));
    for d in list(r["deviations"] or []) { print("  (deviation) " + str(d)); }
    return 0;
}


# The skill file for this build (src/compiler/skill/SKILL.md): what a coding agent
# reads to write an AG-IR and drive this compiler. It ships inside the compiler so
# the instructions always describe the version that is installed.
def skill_text() -> str {
    here = os.path.dirname(os.path.abspath(__file__));
    return _read(os.path.join(here, "compiler", "skill", "SKILL.md"));
}


def cmd_skill(args: list[str]) -> int {
    (pos, opts) = _parse(args, []);
    if pos {
        print("usage: sigilc skill [-o <file>]", file=sys.stderr);
        return 2;
    }
    out = _opt(opts, ["-o", "--out"]);
    if not out {
        sys.stdout.write(skill_text());
        return 0;
    }
    out = os.path.abspath(out);
    d = os.path.dirname(out);
    if d { os.makedirs(d, exist_ok=True); }
    with open(out, "w", encoding="utf-8") as f { f.write(skill_text()); }
    print("wrote " + out);
    return 0;
}


def main(argv: list[str]) -> int {
    verb = str(argv[0]) if argv else "help";
    rest = list(argv[1:]);
    try {
        if verb == "check" { return cmd_check(rest); }
        if verb == "lower" { return cmd_lower(rest); }
        if verb == "targets" {
            for t in all_targets() { print(t); }
            return 0;
        }
        if verb == "skill" { return cmd_skill(rest); }
        if verb in ["version", "--version", "-V"] { print("sigilc " + version()); return 0; }
        if verb in ["help", "--help", "-h"] { print(USAGE); return 0; }
    } except FileNotFoundError as e {
        print("sigilc: no such file: " + str(e.filename), file=sys.stderr);
        return 2;
    } except ValueError as e {
        print("sigilc: " + str(e), file=sys.stderr);
        return 2;
    }
    print("sigilc: unknown command '" + verb + "'\n", file=sys.stderr);
    print(USAGE, file=sys.stderr);
    return 2;
}


with entry:__main__ {
    # `jac run src/sigilc.jac -- <args>` and the built binary both hand the
    # command line over as sys.argv[1:], behind a `--` under `jac run`.
    av = list(sys.argv[1:]);
    if av and (av[0] == "--") { av = av[1:]; }
    sys.exit(main(av));
}
