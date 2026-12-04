"""The compile oracle on one AG-IR text, with no model call and no product around it.

    agir_name      the name an AG-IR files under: its frontmatter `name`, slugged
    gate_report    COMPILE + G4 + G2_OVERLOAD: the `gate` verb's checks
    check_report   gate_report, then each agent-framework target lowers the text and
                   the program it emits parses

Everything that judges an AG-IR calls gate_report here: `sigil gate`, the Studio
editor and the chat's AG-IR tools (through src/sigil_builder.jac), and `sigilc
check` (src/sigilc.jac). One function, so none of them can disagree about what
passes.

COMPILE lowers the text to Jac and type-checks the result with `jac check`. Where
that command comes from is src/compiler/mechanical/jacbin.jac: an installed jac, or
the jac runtime the lean binary is built on. If neither can run, `typecheck=False`
still lowers the text and still runs G4 and G2_OVERLOAD, and the report says the
type-check did not run.
"""

import re;
import from .mechanical.jacbin { jac_command }
import from .mechanical.targets { transpile_to, target_names, is_framework_target }


# The name sigil files an AG-IR under: its frontmatter `name`, slugged.
def agir_name(agir: str) -> str {
    for line in str(agir).splitlines() {
        s = line.strip();
        if s.startswith("name:") {
            raw = s.split(":", 1)[1].strip().strip("\"").strip("'");
            return re.sub(r"[^a-z0-9_]+", "_", raw.lower()).strip("_") or "untitled_agent";
        }
    }
    return "untitled_agent";
}


# True when COMPILE can type-check here: an installed jac, or the runtime this
# process itself runs on (src/compiler/mechanical/jacbin.jac).
def jac_available() -> bool {
    return bool(jac_command()[0]);
}


# The compile oracle on one text: {ok, report}. The `gate` verb prints this
# report, so the editor, the chat's tools and an authoring agent running
# `sigil gate` all judge an AG-IR the same way.
def gate_report(ir_src: str, name: str = "", typecheck: bool = True) -> dict[str, any] {
    import from .ai.gates { compile_gate, gate_type_unification, det_overloaded }
    import from .ai.author_direct { _views_from_ir }
    gname = name or agir_name(ir_src);
    try {
        gv = compile_gate(ir_src, gname, typecheck);
    } except Exception as e {
        return {"ok": False, "report": "gate: FAILED\n" + str(e)[:2000]};
    }
    if not gv.ok {
        return {"ok": False, "report": "gate: FAILED\n" + str(gv.errors)};
    }
    g9 = gate_type_unification(ir_src);
    if g9 {
        return {"ok": False, "report": "gate: FAILED  (COMPILE ok, G4 found " + str(len(g9)) + " issue(s))\n"
                                       + "\n".join(["  - " + str(i) for i in g9])};
    }
    (wf, vb) = _views_from_ir(ir_src);
    det = det_overloaded(wf);
    if det {
        return {"ok": False, "report": "gate: FAILED  (G2_OVERLOAD: mega-slot lumping, " + str(len(det)) + " node(s))\n"
                                       + "\n".join(["  - " + str(d) for d in det])};
    }
    note = "" if typecheck else ", not type-checked: no jac to check with";
    return {"ok": True, "report": "gate: ok  (" + str(len(gv.module_src.splitlines())) + " lines lowered" + note + ")"};
}


# gate_report, then the framework targets. `targets` names the ones to try; empty
# means all of them. A target passes when it lowers the text and the Python it
# emits parses. Returns {ok, report, typechecked, targets: [{target, ok, deviations,
# error}]}; the report is the gate's line followed by one line per target.
def check_report(ir_src: str, name: str = "", targets: list[str] = [], typecheck: bool = True) -> dict[str, any] {
    gname = name or agir_name(ir_src);
    g = gate_report(ir_src, gname, typecheck);
    out: dict[str, any] = {"ok": bool(g["ok"]), "report": str(g["report"]), "typechecked": typecheck, "targets": []};
    if not g["ok"] { return out; }
    lines: list[str] = [str(g["report"])];
    rows: list[dict[str, any]] = [];
    for t in (list(targets) if targets else target_names()) {
        row: dict[str, any] = {"target": str(t), "ok": False, "deviations": [], "error": ""};
        if not is_framework_target(str(t)) {
            row["error"] = "unknown target (one of " + ", ".join(target_names()) + ")";
        } else {
            try {
                r = transpile_to(str(t), ir_src, gname);
                compile(str(r["source"]), str(r["root"]) + "/agent.py", "exec");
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
            for d in row["deviations"] { lines.append("  (deviation) " + str(d)); }
        } else {
            lines.append("target " + str(row["target"]) + ": FAILED  " + str(row["error"]));
            out["ok"] = False;
        }
    }
    out["targets"] = rows;
    out["report"] = "\n".join(lines);
    return out;
}
