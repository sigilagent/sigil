"""The compile oracle on one AG-IR text, with no model call and no product around it.

    agir_name      the name an AG-IR files under: its frontmatter `name`, slugged
    gate_report    COMPILE + G4 + G2_OVERLOAD: the `gate` verb's checks

Everything in the agent that judges an AG-IR calls gate_report here: `sigil-agent gate`,
the Studio editor and the chat's AG-IR tools (through src/sigil_builder.jac). One
function, so none of them can disagree about what passes. The checks are the
compiler's (compiler/ at the repository root): gate_report asks it for its gate's
verdict (`sigil check --gate`, through src/sigil_compiler.jac), so `sigil check`
cannot disagree either.

COMPILE lowers the text to Jac and type-checks the result with `jac check`, run on
the jac this agent runs on. When no jac can run, or `typecheck=False`, the
compiler still lowers the text and still runs G4 and G2_OVERLOAD, and the report
says the type-check did not run.
"""

import re;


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


# The compile oracle on one text: {ok, report}. The `gate` verb prints this
# report, so the editor, the chat's tools and an authoring agent running
# `sigil-agent gate` all judge an AG-IR the same way. The verdict and its report
# are the compiler's (`sigil check --gate`): this is the report `sigil check`
# prints for its gate, word for word.
def gate_report(ir_src: str, name: str = "", typecheck: bool = True) -> dict[str, any] {
    import from src.sigil_compiler { gate_verdict, LowerError }
    try {
        v = gate_verdict(ir_src, name or agir_name(ir_src), typecheck);
    } except LowerError as e {
        return {"ok": False, "report": "gate: FAILED\n" + str(e)[:2000]};
    }
    return {"ok": bool(v.get("ok")), "report": str(v.get("report") or "")};
}
