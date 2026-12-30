impl version -> str {
    try {
        return str(tomllib.loads(JAC_TOML)["project"]["version"]);
    } except Exception {
        return "unknown";
    }
}

impl _read(path: str) -> str {
    data = b"";
    with open(path, "rb") as f {
        data = f.read();
    }
    try {
        return data.decode("utf-8");
    } except UnicodeDecodeError as e {
        raise UnicodeDecodeError(
            "utf-8", data, e.start, e.end, path + " is not UTF-8 text"
        );
    }
}

impl _default_name(path: str, text: str) -> str {
    n = agir_name(text);
    return n if n != "untitled_agent" else os.path.splitext(os.path.basename(path))[0];
}

impl _parse(args: list[str], bare: list[str], takes: list[str]) -> tuple[list[str], dict[str, list[str]]] {
    pos: list[str] = [];
    opts: dict[str, list[str]] = {};
    i = 0;
    while i < len(args) {
        a = str(args[i]);
        if a.startswith("-") and (a != "-") {
            if a in bare {
                opts.setdefault(a, []).append("1");
            } elif a not in takes {
                raise ValueError("unknown option " + a);
            } elif i + 1 < len(args) {
                opts.setdefault(a, []).append(str(args[i + 1]));
                i += 1;
            } else {
                raise ValueError(a + " needs a value");
            }
        } else {
            pos.append(a);
        }
        i += 1;
    }
    return (pos, opts);
}

impl _opt(opts: dict[str, list[str]], names: list[str]) -> str {
    for n in names {
        if n in opts {
            return str(opts[n][-1]);
        }
    }
    return "";
}

impl cmd_check(args: list[str]) -> int {
    (pos, opts) = _parse(args, ["--json", "--gate", "--no-typecheck", "--require-typecheck"], ["--target", "--name"]);
    if len(pos) != 1 {
        print(
            "usage: sigil check <file.agir> [--target <t>]... [--name <name>] [--json] [--require-typecheck]\n"
                + "       sigil check <file.agir> --gate [--no-typecheck | --require-typecheck] [--name <name>] [--json]",
            file=sys.stderr,
        );
        return 2;
    }
    text = _read(pos[0]);
    name = _opt(opts, ["--name"]) or _default_name(pos[0], text);
    if "--gate" in opts {
        if opts.get("--target") {
            print("sigil: --gate checks the gate alone and lowers to no target", file=sys.stderr);
            return 2;
        }
        if ("--no-typecheck" in opts) and ("--require-typecheck" in opts) {
            print("sigil: --no-typecheck and --require-typecheck contradict each other", file=sys.stderr);
            return 2;
        }
        v = gate_verdict(text, name, jac_available() and ("--no-typecheck" not in opts));
        if v["ok"] and (not v["typechecked"]) and ("--require-typecheck" in opts) {
            v["ok"] = False;
            v["report"] = str(v["report"])
                + "\ntype-check: FAILED  (--require-typecheck: no jac to check with; set SIGIL_JAC or put jac on PATH)";
        }
        if "--json" in opts {
            print(json.dumps(v, indent=2));
        } else {
            print(v["report"]);
        }
        return 0 if v["ok"] else 1;
    }
    if "--no-typecheck" in opts {
        print("sigil: --no-typecheck goes with --gate", file=sys.stderr);
        return 2;
    }
    targets = [t.lower() for t in list(opts.get("--target") or [])];
    for t in targets {
        if not is_target(t) {
            print(
                "sigil: unknown target '" + t + "' (one of " + ", ".join(all_targets()) + ")",
                file=sys.stderr,
            );
            return 2;
        }
    }
    r = check_report(text, name, targets, jac_available());
    if r["ok"] and (not r["typechecked"]) and ("--require-typecheck" in opts) {
        r["ok"] = False;
        r["report"] = str(r["report"])
            + "\ntype-check: FAILED  (--require-typecheck: no jac to check with; set SIGIL_JAC or put jac on PATH)";
    }
    if "--json" in opts {
        print(
            json.dumps(
                {
                    "ok": r["ok"],
                    "name": name,
                    "typechecked": r["typechecked"],
                    "report": r["report"],
                    "structure": r["structure"],
                    "targets": r["targets"],
                },
                indent=2,
            ),
        );
    } else {
        print(r["report"]);
    }
    return 0 if r["ok"] else 1;
}

impl cmd_lower(args: list[str]) -> int {
    (pos, opts) = _parse(args, ["--module"], ["--target", "-o", "--out", "--name"]);
    target = _opt(opts, ["--target"]).lower();
    if (len(pos) != 1) or (not target) {
        print(
            "usage: sigil lower <file.agir> --target "
                + "|".join(all_targets())
                + " [-o <dir>] [--name <name>] [--module]",
            file=sys.stderr,
        );
        return 2;
    }
    module = "--module" in opts;
    if module and (target != "jac") {
        print("sigil: --module is for --target jac only", file=sys.stderr);
        return 2;
    }
    if not is_target(target) {
        print(
            "sigil: unknown target '" + target + "' (one of " + ", ".join(all_targets()) + ")",
            file=sys.stderr,
        );
        return 2;
    }
    text = _read(pos[0]);
    name = _opt(opts, ["--name"]) or _default_name(pos[0], text);
    out_dir = os.path.abspath(_opt(opts, ["-o", "--out"]) or os.getcwd());
    try {
        if target == "jac" {
            jac_dest = out_dir
                if out_dir.endswith(".jac")
                else os.path.join(out_dir, name.replace("-", "_") + ".jac");
            jac_path = write_program(
                jac_module(text, name) if module else lower_jac(text, name), jac_dest
            );
            print("lowered to jac: " + str(jac_path));
            return 0;
        }
        r = eject_to(target, text, name, out_dir);
    } except Exception as e {
        import traceback;
        where = "";
        tb = traceback.extract_tb(e.__traceback__);
        if tb {
            last = tb[-1];
            where = "  [at " + os.path.basename(str(last.filename)) + ":" + str(last.lineno) + " in " + str(last.name) + "]";
        }
        print(
            "sigil: could not lower " + pos[0] + ": " + type(e).__name__ + ": " + str(e) + where,
            file=sys.stderr,
        );
        print("  run `sigil check " + pos[0] + "` for what is wrong with it", file=sys.stderr);
        return 1;
    }
    print("lowered to " + str(r["target"]) + ": " + str(r["path"]));
    for d in list(r["deviations"] or []) {
        print("  (deviation) " + str(d));
    }
    return 0;
}

impl skill_text -> str {
    return SKILL_MD;
}

impl cmd_skill(args: list[str]) -> int {
    (pos, opts) = _parse(args, [], ["-o", "--out"]);
    if pos {
        print("usage: sigil skill [-o <file>]", file=sys.stderr);
        return 2;
    }
    out = _opt(opts, ["-o", "--out"]);
    if not out {
        sys.stdout.write(skill_text());
        return 0;
    }
    out = os.path.abspath(out);
    d = os.path.dirname(out);
    if d {
        os.makedirs(d, exist_ok=True);
    }
    with open(out, "w", encoding="utf-8") as f {
        f.write(skill_text());
    }
    print("wrote " + out);
    return 0;
}

impl agent_hint(verb: str) -> str {
    if verb not in AGENT_VERBS {
        return "";
    }
    url = "https://github.com/sigilagent/sigil/releases/latest/download/";
    install = (
        "$env:SIGIL_AGENT = '1'; irm " + url + "install.ps1 | iex"
            if sys.platform == "win32"
            else "curl -fsSL " + url + "install.sh | bash -s -- --agent"
    );
    lines = [
        "sigil: `" + verb + "` is a Sigil agent command, and this is the compiler.",
        "  The agent's command is `sigil-agent`: run `sigil-agent " + verb + "`.",
    ];
    if verb == "gate" {
        lines.append("  To check an AG-IR with the compiler alone: sigil check <file.agir>");
    }
    lines.append("  No sigil-agent yet? Install the agent:");
    lines.append("    " + install);
    return "\n".join(lines);
}

impl main(argv: list[str]) -> int {
    verb = str(argv[0]) if argv else "help";
    rest = list(argv[1:]);
    try {
        if verb == "check" {
            return cmd_check(rest);
        }
        if verb == "lower" {
            return cmd_lower(rest);
        }
        if verb == "targets" {
            for t in all_targets() {
                print(t);
            }
            return 0;
        }
        if verb == "skill" {
            return cmd_skill(rest);
        }
        if verb in ["version", "--version", "-V"] {
            print("sigil " + version());
            return 0;
        }
        if verb in ["help", "--help", "-h"] {
            print(USAGE);
            return 0;
        }
    } except FileNotFoundError as e {
        print("sigil: no such file: " + str(e.filename), file=sys.stderr);
        return 2;
    } except OSError as e {
        print("sigil: " + str(e.filename) + ": " + str(e.strerror), file=sys.stderr);
        return 2;
    } except UnicodeDecodeError as e {
        print(
            "sigil: " + str(e.reason) + " (byte " + hex(e.object[e.start]) + " at offset " + str(e.start) + ")",
            file=sys.stderr,
        );
        return 1;
    } except ValueError as e {
        print("sigil: " + str(e), file=sys.stderr);
        return 2;
    }
    hint = agent_hint(verb);
    if hint {
        print(hint, file=sys.stderr);
        return 2;
    }
    print("sigil: unknown command '" + verb + "'\n", file=sys.stderr);
    print(USAGE, file=sys.stderr);
    return 2;
}
