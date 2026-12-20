"""The compile oracle on one AG-IR text, with no model call and no product around it.

    agir_name      the name an AG-IR files under: its frontmatter `name`, slugged
    gate_report    COMPILE + G4 + G2_OVERLOAD: the `gate` verb's checks
    structure      names that point at nothing (an edge to a node that is not there, a
                   read or write of a carry nobody declared, a guard over one), and
                   guards outside the portable grammar
    check_report   structure, then gate_report, then each target (Jac and the agent
                   frameworks) lowers the text and the program it emits parses

Everything in the agent that judges an AG-IR calls gate_report here: `sigil-agent gate`,
the Studio editor and the chat's AG-IR tools (through src/sigil_builder.jac). One
function, so none of them can disagree about what passes. The compiler
(compiler/ at the repository root) runs the same three checks in `sigil check`.

COMPILE lowers the text to Jac and type-checks the result with `jac check`. Where
that command comes from is src/compiler/mechanical/jacbin.jac. If it cannot run,
`typecheck=False`
still lowers the text and still runs G4 and G2_OVERLOAD, and the report says the
type-check did not run.
"""

import re;
import from ..sigil_agir_yaml { load_agir }
import from .mechanical.jacbin { jac_command }
import from .mechanical.targets { transpile_to, target_names, is_framework_target }
import from .mechanical.agir_expand { expanded as agir_expanded, problems as agir_expand_problems }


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
# `sigil-agent gate` all judge an AG-IR the same way.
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


# Every target an AG-IR lowers to: Sigil's own Jac/OSP back-end, then the agent
# frameworks. "jac" is not in mechanical/targets.jac because it is not a Python
# package on someone else's framework; it is compiler.jac's output, the module the
# gate type-checks, with a CLI entry added.
def all_targets() -> list[str] {
    return sorted(["jac"] + target_names());
}


def is_target(target: str) -> bool {
    return (str(target).lower() == "jac") or is_framework_target(str(target));
}


# AG-IR text -> one runnable Jac program (`./<name>.jac "<task>"`). The same two
# calls `sigil lower --target jac` and `sigil-agent compile -e` make.
def lower_jac(ir_src: str, name: str) -> str {
    import from .mechanical.compiler { transpile_ir }
    import from .ai.eject { eject_program }
    return str(eject_program(str(transpile_ir(ir_src, name)), name));
}


glob GUARD_SENTINELS: list[str] = ["", "otherwise", "default", "else", "always", "true", "false", "_"];


def _as_list(x: any) -> list[any] {
    if x is None { return []; }
    return list(x) if isinstance(x, (list, tuple)) else [x];
}


glob GUARD_PATH_RE: str = r"[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*";
glob GUARD_VALUE_RE: str = r"(?:-?\d+(?:\.\d+)?|'[^']*'|\"[^\"]*\"|[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)";


# The portable guard grammar (ais-spec §5.3): a carry, a negated carry, a carry
# compared with one value, or a carry's membership in a set. Returns the carry the
# guard tests ("" when the text is not in the grammar).
#
# This is deliberately narrower than Python. The agent-framework backends evaluate a
# guard as an expression and would accept more, but the Jac backend translates it, and
# what it cannot translate it does not reject: `a > 0 and b` loses the `and b`,
# `len(x) > 3` and `0 == n` become an unconditional branch. A guard outside the
# grammar therefore means different things on different backends, so it is not
# checked for names, it is refused.
def guard_subject(guard: str) -> str {
    g = guard.strip();
    m: any = re.match(r"^(?:not\s+)?(" + GUARD_PATH_RE + r")$", g);
    if m { return str(m.group(1)); }
    m = re.match(r"^(" + GUARD_PATH_RE + r")\s*(?:==|!=|<=|>=|<|>)\s*" + GUARD_VALUE_RE + r"$", g);
    if m { return str(m.group(1)); }
    m = re.match(r"^(" + GUARD_PATH_RE + r")\s+in\s+\{\s*" + GUARD_VALUE_RE + r"(?:\s*,\s*" + GUARD_VALUE_RE + r")*\s*\}$", g);
    if m { return str(m.group(1)); }
    return "";
}


# Names in an AG-IR that point at nothing. Every one of these LOWERS: an edge to a
# missing node is dropped, an undeclared carry is created empty, a guard over an
# undeclared name tests a value nothing ever sets. The program runs and does the
# wrong thing, which is why an author (a person, or a coding agent with no lift
# behind it) needs them named before the gate. Returns one message per problem.
def structure(ir_src: str) -> list[str] {
    written = load_agir(ir_src);
    # ESCALATE and `recover:` are written briefly and mean a small graph (ais-spec §4.6,
    # §10.6): their own rules are checked on the document as written, and every name
    # below against the program the backends lower, where `approve__status` and
    # `fetch__ok` are declared carries a guard may read.
    out: list[str] = [str(m) for m in agir_expand_problems(written)];
    if out { return out; }
    ir = agir_expanded(written);
    nodes: list[any] = [n for n in _as_list(ir.get("nodes")) if isinstance(n, dict) and n.get("id")];
    if not nodes { return out; }       # empty or unparseable: COMPILE says so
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
                out.append("node '" + nid + "' reads '" + str(r) + "', which is not a declared carry or a knowledge key");
            }
        }
        for w in _as_list(n.get("writes")) {
            if str(w) not in carries {
                out.append("node '" + nid + "' writes '" + str(w) + "', which walker.carries does not declare");
            }
        }
    }
    if isinstance(carries_raw, dict) {
        for (cname, cdef) in carries_raw.items() {
            pb = str(cdef.get("produced_by") or "") if isinstance(cdef, dict) else "";
            if pb and (pb not in ids) {
                out.append("carry '" + str(cname) + "' is produced_by '" + pb + "', which is not a node");
            }
        }
    }
    for e in _as_list(ir.get("edges")) {
        if not isinstance(e, dict) { continue; }
        f = str(e.get("from") or "");
        t = str(e.get("to") or "");
        for (role, end) in [("from", f), ("to", t)] {
            if end not in ids {
                out.append("edge " + f + " -> " + t + ": '" + end + "' (" + role + ") is not a node id");
            }
        }
        g = e.get("guard");
        if (g is None) or isinstance(g, bool) or (str(g).strip().lower() in GUARD_SENTINELS) { continue; }
        subject = guard_subject(str(g));
        if not subject {
            out.append("edge " + f + " -> " + t + ": guard \"" + str(g) + "\" is not a portable guard. Write `carry`, `not carry`, "
                       + "`carry <op> value` or `carry in {a, b}`, with the carry on the left and no `and`, `or` or function call; "
                       + "compute anything else into a bool carry in a tool and test that");
        } elif subject.split(".")[0] not in (carries + ["task"]) {
            out.append("edge " + f + " -> " + t + ": guard \"" + str(g) + "\" reads '" + subject.split(".")[0] + "', which is not a declared carry");
        }
    }
    if not [n for n in nodes if str(n.get("type") or "").strip().upper() == "RETURN"] {
        out.append("no RETURN node: the run has no exit and reports nothing");
    }
    return list(dict.fromkeys(out));
}


# structure, then gate_report, then the targets. `targets` names the ones to try;
# empty means all of them (all_targets()). A target passes when it lowers the text and the
# Python it emits parses. Returns {ok, report, typechecked, structure: [message],
# targets: [{target, ok, deviations, error}]}. The report is what failed first:
# the structure problems, or the gate's verdict followed by one line per target.
def check_report(ir_src: str, name: str = "", targets: list[str] = [], typecheck: bool = True) -> dict[str, any] {
    gname = name or agir_name(ir_src);
    st = structure(ir_src);
    if st {
        return {"ok": False, "typechecked": typecheck, "structure": st, "targets": [],
                "report": "structure: FAILED  (" + str(len(st)) + " problem(s))\n" + "\n".join(["  - " + m for m in st])};
    }
    g = gate_report(ir_src, gname, typecheck);
    out: dict[str, any] = {"ok": bool(g["ok"]), "report": str(g["report"]), "typechecked": typecheck,
                           "structure": [], "targets": []};
    if not g["ok"] { return out; }
    lines: list[str] = [str(g["report"])];
    rows: list[dict[str, any]] = [];
    for t in (list(targets) if targets else all_targets()) {
        row: dict[str, any] = {"target": str(t), "ok": False, "deviations": [], "error": ""};
        if not is_target(str(t)) {
            row["error"] = "unknown target (one of " + ", ".join(all_targets()) + ")";
        } elif str(t).lower() == "jac" {
            # the gate above already type-checked this lowering; what is left to
            # prove is that the runnable program can be assembled from it
            try {
                lower_jac(ir_src, gname);
                row["ok"] = True;
                row["target"] = "jac";
            } except Exception as e {
                row["error"] = (type(e).__name__ + ": " + str(e))[:600];
            }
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
