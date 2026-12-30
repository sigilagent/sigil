"""Tests for the AG-IR library: sigil_ais.py (the paper's opcodes and the
canonicalization every document passes on read) and sigil_agir_yaml.py (reading
and writing a document).

Tests — the AIS vocabulary and the canonicalization every reader applies.

The contract is the paper's: the opcode decides the unit. A legacy document is
read, not rejected, and comes out as the composition it always meant; a
canonical document comes out unchanged.

Tests — reading and writing AG-IR documents.

The round-trip is the contract: whatever load_agir accepts, dump_agir must emit
in a form load_agir reads back to the same mapping. The block-scalar case is the
one worth pinning — a tool body that round-trips as an escaped one-liner is still
*correct*, but it destroys the readability of the artifact a human opens when a
compile goes wrong.
"""

from __future__ import annotations

import os
import sys
from typing import Any

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sigil_ais import (  # noqa: E402
    AIS_OPCODES,
    canonical_opcode,
    canonical_surface,
    canonicalize_ais,
    opcode_class,
    unit_of,
)
from sigil_agir_yaml import (  # noqa: E402
    dump_agir,
    load_agir,
    strict_parses,
)




def _node(ir: dict[str, Any], nid: str) -> dict[str, Any]:
    for n in ir["nodes"]:
        if str(n.get("id")) == nid:
            return n
    return {}

def _legacy() -> dict[str, Any]:
    return {
        "types": {"Mode": {"kind": "enum", "members": ["fast", "slow"]}},
        "tools": {"rd": {"sig": "(path) -> str", "surface": "SENSE", "serves": ["read"]}},
        "walker": {"name": "W", "carries": {
            "task": {"type": "str", "role": "input"},
            "text": {"type": "str", "produced_by": "read"},
            "plan": {"type": "str", "produced_by": "decide"},
            "rev": {"type": "str", "produced_by": "refine"}
        }},
        "knowledge": {"hints": {"resident_on": ["recital"], "template": "be careful"}},
        "nodes": [
            {"id": "read", "type": "SENSE", "owner": "code", "reads": ["task"], "writes": ["text"]},
            {"id": "recital", "type": "SENSE", "owner": "model", "doc": "remember"},
            {"id": "decide", "type": "ROUTE", "owner": "model", "reads": ["text"], "writes": ["plan"], "doc": "pick"},
            {"id": "author", "type": "GEN-RAW", "owner": "model", "reads": ["plan"], "writes": ["rev"],
             "autonomy": {"tools": ["rd"]}},
            {"id": "alt", "type": "GEN-ENUM", "owner": "model", "reads": ["plan"], "writes": ["rev"]},
            {"id": "refine", "type": "LOOP", "owner": "model", "reads": ["rev"], "writes": ["rev"]},
            {"id": "sub", "type": "CALL", "owner": "model", "reads": ["task"], "writes": ["rev"]},
            {"id": "done", "type": "TERMINAL", "owner": "code"}
        ],
        "edges": [
            {"from": "read", "to": "recital"}, {"from": "recital", "to": "decide"},
            {"from": "decide", "to": "author"}, {"from": "decide", "to": "alt"},
            {"from": "author", "to": "done"}, {"from": "alt", "to": "refine"},
            {"from": "refine", "to": "refine", "guard": "rev == bad"}, {"from": "refine", "to": "sub"},
            {"from": "sub", "to": "done"}
        ]
    }

def test_legacy_mnemonics_read_as_the_paper_s_opcodes() -> None:
    assert canonical_opcode("GEN-ENUM") == "SELECT"
    assert canonical_opcode("gen_fill") == "EXTRACT"
    assert canonical_opcode("GEN-EDIT") == "MUTATE"
    assert canonical_opcode("GEN-RAW") == "GENERATE"
    assert canonical_opcode("SENSE") == "OBSERVE"
    assert canonical_opcode("CODE") == "COMPUTE"
    assert canonical_opcode("ROUTE") == "BRANCH"
    assert canonical_opcode("SPAWN") == "PARALLEL"
    assert canonical_opcode("TERMINAL") == "RETURN"
    for op in AIS_OPCODES:
        assert canonical_opcode(op) == op
    assert canonical_surface("SENSE") == "OBSERVE"
    assert canonical_surface("ACT·artifact") == "ACT·artifact"

def test_the_opcode_decides_the_unit() -> None:
    for op in ["SELECT", "EXTRACT", "MUTATE", "GENERATE", "DELEGATE"]:
        assert unit_of(op) == "model"
    for op in ["COMPUTE", "OBSERVE", "ACT", "BRANCH", "LOOP", "PARALLEL", "CALL", "RETURN"]:
        assert unit_of(op) == "code"
    assert opcode_class("DELEGATE") == "delegated"
    assert opcode_class("ROUTE") == "control"
    assert unit_of("ESCALATE") == "human"
    assert opcode_class("ESCALATE") == "human"

def test_a_model_chosen_route_becomes_a_select_over_its_successors_feeding_a_branch() -> None:
    ir = _legacy()
    canonicalize_ais(ir)
    assert _node(ir, "decide")["type"] == "GENERATE"  # it also wrote `plan`
    sel = _node(ir, "decide_choose")
    br = _node(ir, "decide_branch")
    assert sel["type"] == "SELECT" and sel["owner"] == "model"
    assert br["type"] == "BRANCH" and br["owner"] == "code"
    assert ir["types"]["DecideRoute"]["members"] == ["to_author", "to_alt"]
    guards = [str(e.get("guard")) for e in ir["edges"] if str(e.get("from")) == "decide_branch"]
    assert guards == ["decide_route == to_author", "decide_route == to_alt"]
    assert ir["walker"]["carries"]["decide_route"]["produced_by"] == "decide_choose"

def test_semantic_steps_with_tools_and_legacy_calls_become_delegate_loop_work_splits_from_control() -> None:
    ir = _legacy()
    canonicalize_ais(ir)
    assert _node(ir, "author")["type"] == "DELEGATE"
    assert _node(ir, "alt")["type"] == "SELECT"
    assert _node(ir, "sub")["type"] == "DELEGATE"
    assert _node(ir, "sub")["from_legacy"] == "CALL"
    assert _node(ir, "refine")["type"] == "GENERATE"
    assert _node(ir, "refine_loop")["type"] == "LOOP"
    back = [e for e in ir["edges"] if (str(e.get("from")) == "refine_loop") and (str(e.get("to")) == "refine")]
    assert back and (str(back[0].get("guard")) == "rev == bad")
    assert ir["tools"]["rd"]["surface"] == "OBSERVE"
    assert _node(ir, "read")["owner"] == "code"

def test_a_no_op_model_observe_is_spliced_out_and_its_knowledge_moves_on() -> None:
    ir = _legacy()
    canonicalize_ais(ir)
    assert _node(ir, "recital") == {}
    assert [e for e in ir["edges"] if (str(e.get("from")) == "read") and (str(e.get("to")) == "decide")]
    assert ir["knowledge"]["hints"]["resident_on"] == ["decide"]

def test_canonicalization_is_idempotent_and_leaves_a_paper_form_document_alone() -> None:
    ir = _legacy()
    canonicalize_ais(ir)
    snap = str(ir)
    assert canonicalize_ais(ir) == []
    assert str(ir) == snap

def test_the_paper_s_call_keeps_its_procedure_and_runs_as_code() -> None:
    ir = {"nodes": [{"id": "c", "type": "CALL", "procedure": "count_words", "owner": "model"}]}
    canonicalize_ais(ir)
    assert ir["nodes"][0]["type"] == "CALL"
    assert ir["nodes"][0]["owner"] == "code"




MALFORMED_IR: str = """---
name: pdf
description: Extract text from a PDF.
---
agir_version: 0.1
shape: pipeline
tools:
  build_command:
    sig: "(task) -> str"
    body: |
      def build_command(task: str) -> str:
          return "pdftotext " + (task or "")
walker:
  name: PdfAgent
  carries:
    task:             { type: str,  role: input }
    pdftotext_command:{ type: str,  produced_by: build_command }
nodes:
  - id: build_command
    type: CODE
    owner: code
edges:
  - {from: build_command, to: done, modality: mandatory}
"""

def test_the_column_aligned_flow_map_that_loses_its_space_is_not_strict_yaml() -> None:
    # `pdftotext_command:{ ... }` — a real defect from a shipped raise2 IR.
    assert not strict_parses(MALFORMED_IR)

def test_the_relaxer_still_reads_it_so_nothing_downstream_ever_noticed() -> None:
    ir = load_agir(MALFORMED_IR)
    assert ir.get("shape") == "pipeline"
    carries = dict(dict(ir.get("walker")).get("carries"))
    assert "pdftotext_command" in carries
    assert carries["pdftotext_command"]["produced_by"] == "build_command"

def test_dump_agir_canonicalizes_it_the_round_trip_output_is_strict_yaml() -> None:
    out = dump_agir(load_agir(MALFORMED_IR))
    assert strict_parses(out)
    # and it still reads back to the same mapping
    again = load_agir(out)
    assert dict(again.get("walker")).get("carries")["pdftotext_command"]["produced_by"] == "build_command"

def test_the_frontmatter_survives_the_round_trip_as_a_prelude() -> None:
    out = dump_agir(load_agir(MALFORMED_IR))
    assert out.startswith("---\n")
    assert "name: pdf" in out
    assert dict(load_agir(out).get("_frontmatter")).get("name") == "pdf"

def test_a_multi_line_tool_body_is_emitted_as_a_block_not_an_escaped_one_liner() -> None:
    out = dump_agir(load_agir(MALFORMED_IR))
    assert "body: |" in out
    assert "\\n" not in out.split("body:")[1].split("walker:")[0]
    body = str(dict(dict(load_agir(out).get("tools")).get("build_command")).get("body"))
    assert "def build_command" in body
    assert "\n" in body

def test_block_scalars_false_reproduces_the_old_escaped_form() -> None:
    out = dump_agir(load_agir(MALFORMED_IR), False)
    assert "body: |" not in out
    assert strict_parses(out)

def test_a_non_mapping_is_an_empty_document_never_a_crash() -> None:
    assert dump_agir("not an ir") == ""
    assert dump_agir(None) == ""
