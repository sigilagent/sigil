"""The compiler's gates: COMPILE, G4 and G2_OVERLOAD, the checks `sigil check` runs.

    compile_gate            COMPILE: the AG-IR lowers to Jac, every tool body parses, and
                            the program passes `jac check`
    gate_type_unification   G4: each carry's declared type agrees with what produces it and
                            with what the code consuming it demands; an embodied ACT reads
                            only produced values; every node is reachable (G4_REACH)
    det_overloaded          G2_OVERLOAD: no model-owned node folds more than DET_MAX_MANDATES
                            mandates into its one slot
    autofix_carry_types     the repair G4 can make without a model: a carry whose consuming
                            tools all demand one kind of type is declared with that type
    gate_enabled            whether a gate is on: SIGIL_GATE_<ID>=0, or the ID listed in
                            SIGIL_GATES_OFF, turns it off

All of it is code that reads the AG-IR and the program lowered from it; none of it
calls a model. The Sigil agent runs these same gates when it lifts a skill, beside
the gates that judge an AG-IR against the skill it came from, which the compiler
never sees.
"""

import ast;
import os;
import re;
import shutil;
import subprocess;
import tempfile;
import textwrap;
import traceback;

obj CompileVerdict {
    has ok: bool = False,
        module_src: str = "",
        errors: str = "";
}

glob _LEGACY_GATE_IDS: dict[str, str] = {
    "G7": "G6_ENV",
    "G8": "G6_PAR",
    "G9": "G4",
    "G9_REACH": "G4_REACH",
    "G10": "G1_TRACE",
    "G11": "G2_EMBODY",
    "G12": "G2_OVERLOAD",
    "G13": "G5_BLOAT",
    "G14": "G4_INPUT",
};

def _gate_aliases(name: str) -> list[str];

def gate_enabled(name: str) -> bool;

def _jac_bin -> str;

glob DET_MAX_MANDATES: int = 6;

glob _OPCODES: list[str] = [
         "SELECT",
         "EXTRACT",
         "MUTATE",
         "GENERATE",
         "DELEGATE",
         "COMPUTE",
         "OBSERVE",
         "ACT",
         "BRANCH",
         "LOOP",
         "PARALLEL",
         "CALL",
         "RETURN",
     ],
     _MODEL_OPCODES: list[str] = ["SELECT", "EXTRACT", "MUTATE", "GENERATE", "DELEGATE"];

def _model_owned(op: any) -> bool;

def _count(v: any) -> int;

def det_overloaded(ir_text: str) -> list[str];

glob _TY_SCALARS: list[any] = ["str", "int", "float", "bool"];

def _ty_base(t: any) -> str;

def _ty_class(t: any) -> str;

def _ann_type(ann: any) -> str;

def _g9_refine_list(guard_test: any, param: str) -> str;

def _g9_guard_demands(fn: any) -> list[any];

def _g9_tool_params(td: any) -> list[any];

def _g9_tool_for(ir: any, nd: any) -> list[any];

def _g9_evidence(ir: any) -> list[any];

def _g9_is_model(nd: any) -> bool;

def gate_type_unification(ir_text: str) -> list[str];

def autofix_carry_types(ir_text: str) -> dict[str, any];

def _diagnostic(out: str, budget: int = 2400) -> str;

def compile_gate(ir_text: str, name: str, check: bool = True) -> CompileVerdict;
