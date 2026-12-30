impl jac_available -> bool {
    return bool(jac_command()[0]);
}

impl gate_verdict(ir_src: str, name: str = "", typecheck: bool = True) -> dict[str, any] {
    import from .gate.gates { compile_gate, gate_type_unification, det_overloaded, autofix_carry_types }
    gname = name or agir_name(ir_src);
    comp: dict[str, any] = {"ok": False, "errors": ""};
    module = "";
    try {
        gv = compile_gate(ir_src, gname, typecheck);
        comp = {"ok": bool(gv.ok), "errors": str(gv.errors or "")};
        module = str(gv.module_src or "");
    } except Exception as e {
        comp = {"ok": False, "errors": str(e)[:2000]};
    }
    g4: list[str] = [];
    try {
        g4 = [str(i) for i in gate_type_unification(ir_src)];
    } except Exception as e {
        g4 = ["G4: could not run: " + type(e).__name__ + ": " + str(e)[:400]];
    }
    det: list[str] = [];
    try {
        det = [str(d) for d in det_overloaded(ir_src)];
    } except Exception as e {
        det = ["G2_OVERLOAD: could not run: " + type(e).__name__ + ": " + str(e)[:400]];
    }
    fx: dict[str, any] = {"ir_text": ir_src, "fixes": []};
    try {
        fx = dict(autofix_carry_types(ir_src));
    } except Exception {
        fx = {"ir_text": ir_src, "fixes": []};
    }
    if not comp["ok"] {
        summary = "gate: FAILED\n" + str(comp["errors"]);
    } elif g4 {
        summary = "gate: FAILED  (COMPILE ok, G4 found " + str(len(g4)) + " issue(s))\n"
            + "\n".join(["  - " + i for i in g4]);
    } elif det {
        summary = "gate: FAILED  (G2_OVERLOAD: mega-slot lumping, " + str(len(det)) + " node(s))\n"
            + "\n".join(["  - " + d for d in det]);
    } else {
        note = "" if typecheck else ", not type-checked: no jac to check with";
        summary = "gate: ok  (" + str(len(module.splitlines())) + " lines lowered" + note + ")";
    }
    return {
        "ok": bool(comp["ok"]) and (not g4) and (not det),
        "name": gname,
        "typechecked": bool(typecheck),
        "report": summary,
        "compile": comp,
        "module": module,
        "type_unification": g4,
        "overloaded": det,
        "carry_types": {"fixes": [str(f) for f in list(fx.get("fixes") or [])], "agir": str(fx.get("ir_text") or ir_src)},
    };
}

impl gate_report(ir_src: str, name: str = "", typecheck: bool = True) -> dict[str, any] {
    v = gate_verdict(ir_src, name, typecheck);
    return {"ok": v["ok"], "report": v["report"]};
}

impl all_targets -> list[str] {
    return sorted(["jac"] + target_names());
}

impl is_target(target: str) -> bool {
    return (str(target).lower() == "jac") or is_framework_target(str(target));
}

impl lower_jac(ir_src: str, name: str) -> str {
    import from .mechanical.compiler { transpile_ir }
    import from .mechanical.eject { eject_program }
    return str(eject_program(str(transpile_ir(ir_src, name)), name));
}

impl jac_parse_error(src: str, name: str) -> str {
    (jac_argv, jac_env) = jac_command();
    if not jac_argv {
        return "";
    }
    tmp = tempfile.mkdtemp(prefix="sigil_parse_");
    path = os.path.join(tmp, (re.sub(r"[^0-9a-zA-Z_]", "_", str(name)) or "agent") + ".jac");
    try {
        with open(path, "w", encoding="utf-8") as f {
            f.write(str(src));
        }
        r = subprocess.run(
            list(jac_argv) + ["check", "--parse_only", path],
            capture_output=True,
            text=True,
            timeout=180,
            env=jac_env,
        );
        if r.returncode == 0 {
            return "";
        }
        out = str(r.stdout) + "\n" + str(r.stderr);
        errs: list[str] = [str(ln).strip() for ln in out.splitlines() if "error[E" in ln];
        return "jac does not parse the program: " + ("; ".join(errs[:3]) or out.strip()[-400:]);
    } except Exception as e {
        return "jac could not run to parse the program: " + str(e)[:300];
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
    }
}

impl jac_module(ir_src: str, name: str) -> str {
    import from .mechanical.compiler { transpile_ir }
    return str(transpile_ir(ir_src, name));
}

impl _as_list(x: any) -> list[any] {
    if x is None {
        return [];
    }
    return list(x) if isinstance(x, (list, tuple)) else [x];
}

impl guard_subject(guard: str) -> str {
    g = guard.strip();
    m: any = re.match(r"^(?:not\s+)?(" + GUARD_PATH_RE + r")$", g);
    if m {
        return str(m.group(1));
    }
    m = re.match(r"^(" + GUARD_PATH_RE + r")\s*(?:==|!=|<=|>=|<|>)\s*" + GUARD_VALUE_RE + r"$", g);
    if m {
        return str(m.group(1));
    }
    m = re.match(
        r"^("
            + GUARD_PATH_RE
            + r")\s+in\s+\{\s*"
            + GUARD_VALUE_RE
            + r"(?:\s*,\s*"
            + GUARD_VALUE_RE
            + r")*\s*\}$",
        g,
    );
    if m {
        return str(m.group(1));
    }
    return "";
}

impl structure(ir_src: str) -> list[str] {
    written = load_agir(ir_src);
    out: list[str] = [str(m) for m in agir_expand_problems(written)];
    if out {
        return out;
    }
    ir = agir_expanded(written);
    nodes: list[any] = [
        n
        for n in _as_list(ir.get("nodes"))
        if isinstance(n, dict) and n.get("id")
    ];
    if not nodes {
        return out;
    }
    ids: list[str] = [str(n["id"]) for n in nodes];
    wk: any = ir.get("walker");
    carries_raw: any = wk.get("carries") if isinstance(wk, dict) else None;
    carries: list[str] = [str(k) for k in (carries_raw if isinstance(carries_raw, dict) else {})];
    know_raw: any = ir.get("knowledge");
    knowledge: list[str] = [str(k) for k in (know_raw if isinstance(know_raw, dict) else {})];
    types_raw: any = ir.get("types");
    types: list[str] = [str(k) for k in (types_raw if isinstance(types_raw, dict) else {})];
    readable = set(carries + knowledge + ["task"]);
    for n in nodes {
        nid = str(n["id"]);
        for r in _as_list(n.get("reads")) {
            if str(r) not in readable {
                out.append(
                    "node '"
                        + nid
                        + "' reads '"
                        + str(r)
                        + "', which is not a declared carry or a knowledge key",
                );
            }
        }
        for w in _as_list(n.get("writes")) {
            if str(w) not in carries {
                out.append(
                    "node '"
                        + nid
                        + "' writes '"
                        + str(w)
                        + "', which walker.carries does not declare",
                );
            }
        }
    }
    if isinstance(carries_raw, dict) {
        for (cname, cdef) in carries_raw.items() {
            pb = str(cdef.get("produced_by") or "") if isinstance(cdef, dict) else "";
            if pb and (pb not in ids) {
                out.append(
                    "carry '" + str(cname) + "' is produced_by '" + pb + "', which is not a node"
                );
            }
        }
    }
    for e in _as_list(ir.get("edges")) {
        if not isinstance(e, dict) {
            continue;
        }
        f = str(e.get("from") or "");
        t = str(e.get("to") or "");
        for (role, end) in [("from", f), ("to", t)] {
            if end not in ids {
                out.append(
                    "edge " + f + " -> " + t + ": '" + end + "' (" + role + ") is not a node id"
                );
            }
        }
        g = e.get("guard");
        if (g is None) or isinstance(g, bool) or (str(g).strip().lower() in GUARD_SENTINELS) {
            continue;
        }
        subject = guard_subject(str(g));
        if not subject {
            out.append(
                "edge "
                    + f
                    + " -> "
                    + t
                    + ": guard \""
                    + str(g)
                    + "\" is not a portable guard. Write `carry`, `not carry`, "
                    + "`carry <op> value` or `carry in {a, b}`, with the carry on the left and no "
                        "`and`, `or` or function call; "
                    + "compute anything else into a bool carry in a tool and test that",
            );
        } elif subject.split(".")[0] not in (carries + ["task"]) {
            out.append(
                "edge "
                    + f
                    + " -> "
                    + t
                    + ": guard \""
                    + str(g)
                    + "\" reads '"
                    + subject.split(".")[0]
                    + "', which is not a declared carry",
            );
        }
    }
    if not [n for n in nodes if str(n.get("type") or "").strip().upper() == "RETURN"] {
        out.append("no RETURN node: the run has no exit and reports nothing");
    }
    return list(dict.fromkeys(out));
}

impl check_report(
    ir_src: str, name: str = "", targets: list[str] = [], typecheck: bool = True
) -> dict[str, any] {
    gname = name or agir_name(ir_src);
    st = structure(ir_src);
    if st {
        return {
            "ok": False,
            "typechecked": typecheck,
            "structure": st,
            "targets": [],
            "report": "structure: FAILED  ("
                + str(len(st))
                + " problem(s))\n"
                + "\n".join(["  - " + m for m in st]),
        };
    }
    g = gate_report(ir_src, gname, typecheck);
    out: dict[str, any] = {
        "ok": bool(g["ok"]),
        "report": str(g["report"]),
        "typechecked": typecheck,
        "structure": [],
        "targets": [],
    };
    if not g["ok"] {
        return out;
    }
    lines: list[str] = [str(g["report"])];
    rows: list[dict[str, any]] = [];
    for t in (list(targets) if targets else all_targets()) {
        row: dict[str, any] = {"target": str(t), "ok": False, "deviations": [], "error": ""};
        if not is_target(str(t)) {
            row["error"] = "unknown target (one of " + ", ".join(all_targets()) + ")";
        } elif str(t).lower() == "jac" {
            try {
                prog = lower_jac(ir_src, gname);
                perr = jac_parse_error(prog, gname) if typecheck else "";
                if perr {
                    row["error"] = perr[:600];
                } else {
                    row["ok"] = True;
                }
                row["target"] = "jac";
            } except Exception as e {
                row["error"] = (type(e).__name__ + ": " + str(e))[:600];
            }
        } else {
            try {
                r = transpile_to(str(t), ir_src, gname);
                builtins.compile(str(r["source"]), str(r["root"]) + "/agent.py", "exec");
                row["ok"] = True;
                row["target"] = str(r["target"]);
                row["deviations"] = [str(d) for d in list(r["deviations"] or [])];
            } except Exception as e {
                row["error"] = (type(e).__name__ + ": " + str(e))[:600];
            }
        }
        rows.append(row);
        if row["ok"] {
            lines.append("target " + str(row["target"]) + ": ok");
            for d in row["deviations"] {
                lines.append("  (deviation) " + str(d));
            }
        } else {
            lines.append("target " + str(row["target"]) + ": FAILED  " + str(row["error"]));
            out["ok"] = False;
        }
    }
    out["targets"] = rows;
    out["report"] = "\n".join(lines);
    return out;
}
