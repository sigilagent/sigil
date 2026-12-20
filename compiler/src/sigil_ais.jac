"""The Agent Instruction Set vocabulary, and the canonicalization every AG-IR passes.

The AIS is defined by the SIGIL paper (arXiv 2607.27309, §2.2 and §3.1, Table 1):
thirteen opcodes in five classes, where the OPCODE determines execution semantics,
and a sixth class the specification adds (ais-spec §4.6): a step a person executes.

    Semantic      SELECT  EXTRACT  MUTATE  GENERATE       the model produces the result
    Delegated     DELEGATE                                a bounded subtask, orchestration left open
    Executable    COMPUTE  OBSERVE  ACT                   a supplied implementation runs
    Control       BRANCH  LOOP  PARALLEL  CALL            explicit control flow
    Human         ESCALATE                                a person answers; the outcome is a value
    Termination   RETURN

Sigil's earlier encoding spelled these differently (GEN-ENUM, SENSE, ROUTE, …) and
let an instruction's execution unit vary independently of its opcode through an
`owner` field — a model-owned ROUTE, a model-owned SENSE. Documents in that form
are still on disk and in persisted skills, so the reader canonicalizes them rather
than rejecting them: names map one-to-one, and the legacy model-owned executable
and control forms are rewritten into the paper's compositions (a model-chosen
branch becomes a SELECT over the successors feeding a BRANCH). After this pass,
`owner` is DERIVED from the opcode and every consumer — the lowering, the gates,
the faithfulness audit, the Observatory — sees one vocabulary.

A leaf module: `re` only, so the reader can import it without a cycle.
"""

import re;

glob AIS_SEMANTIC: list[str] = ["SELECT", "EXTRACT", "MUTATE", "GENERATE"],
     AIS_DELEGATED: list[str] = ["DELEGATE"],
     AIS_EXECUTABLE: list[str] = ["COMPUTE", "OBSERVE", "ACT"],
     AIS_CONTROL: list[str] = ["BRANCH", "LOOP", "PARALLEL", "CALL"],
     AIS_TERMINATION: list[str] = ["RETURN"],
     AIS_HUMAN: list[str] = ["ESCALATE"],
     AIS_OPCODES: list[str] = [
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
         "ESCALATE",
         "RETURN",
     ],
     AIS_MODEL_OPS: list[str] = ["SELECT", "EXTRACT", "MUTATE", "GENERATE", "DELEGATE"];

glob LEGACY_OPCODES: dict[str, str] = {
    "GEN-ENUM": "SELECT",
    "GEN-FILL": "EXTRACT",
    "GEN-EDIT": "MUTATE",
    "GEN-RAW": "GENERATE",
    "SENSE": "OBSERVE",
    "CODE": "COMPUTE",
    "ROUTE": "BRANCH",
    "SPAWN": "PARALLEL",
    "TERMINAL": "RETURN",
};

glob PSEUDO_TOOLS: list[str] = ["SENSE", "OBSERVE"];

def canonical_opcode(raw: any) -> str;

def opcode_class(op: any) -> str;

def unit_of(op: any) -> str;

def canonical_surface(surface: any) -> str;

def real_tools(au: any) -> list[str];

def _section_items(d: any) -> list[any];

def _section_names(d: any) -> list[str];

def _section_get(d: any, name: str) -> any;

def _section_put(owner: dict[str, any], key: str, name: str, spec: dict[str, any]);

def _camel(s: any) -> str;

def _ident(s: any) -> str;

def _fresh(base: str, taken: list[str]) -> str;

def _tool_bound(ir: dict[str, any], n: dict[str, any]) -> bool;

def _carries(ir: dict[str, any]) -> any;

def _semantic_for_result(ir: dict[str, any], n: dict[str, any]) -> str;

def _edges(ir: dict[str, any]) -> list[any];

def _split_choice(
    ir: dict[str, any], n: dict[str, any], writes_first: bool, notes: list[str]
) -> list[dict[str, any]];

def _splice_out(ir: dict[str, any], n: dict[str, any], notes: list[str]) -> bool;

def canonicalize_ais(ir: any) -> list[str];
