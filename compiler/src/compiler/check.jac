"""The compile oracle on one AG-IR text, with no model call and no product around it.

    agir_name      the name an AG-IR files under: its frontmatter `name`, slugged
    gate_verdict   COMPILE, G4 and G2_OVERLOAD, each run and reported on its own, with the
                   lowered module and the carry-type repair G4 proposes
    gate_report    gate_verdict as one verdict and one report: the `gate` verb's checks
    structure      names that point at nothing (an edge to a node that is not there, a
                   read or write of a carry nobody declared, a guard over one), and
                   guards outside the portable grammar
    check_report   structure, then gate_report, then each target (Jac and the agent
                   frameworks) lowers the text and the program it emits parses

`sigil check` (src/sigil.jac) reports check_report; the gates are in
src/compiler/gate/gates.jac.

COMPILE lowers the text to Jac and type-checks the result with `jac check`. Where
that command comes from is src/compiler/mechanical/jacbin.jac: SIGIL_JAC, or a jac
on PATH. If none can run, `typecheck=False` still lowers the text and still runs
G4 and G2_OVERLOAD, and the report says the type-check did not run.
"""

import builtins;
import re;

def agir_name(agir: str) -> str;

def jac_available -> bool;

def gate_verdict(ir_src: str, name: str = "", typecheck: bool = True) -> dict[str, any];

def gate_report(ir_src: str, name: str = "", typecheck: bool = True) -> dict[str, any];

def all_targets -> list[str];

def is_target(target: str) -> bool;

def lower_jac(ir_src: str, name: str) -> str;

def jac_module(ir_src: str, name: str) -> str;

glob GUARD_SENTINELS: list[str] = [
    "",
    "otherwise",
    "default",
    "else",
    "always",
    "true",
    "false",
    "_",
];

def _as_list(x: any) -> list[any];

glob GUARD_PATH_RE: str = r"[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*",
     GUARD_VALUE_RE: str = r"(?:-?\d+(?:\.\d+)?|'[^']*'|\"[^\"]*\"|[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)";

def guard_subject(guard: str) -> str;

def structure(ir_src: str) -> list[str];

def check_report(
    ir_src: str, name: str = "", targets: list[str] = [], typecheck: bool = True
) -> dict[str, any];
