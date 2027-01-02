"""Tests for the agent-framework back-ends: AG-IR -> Google ADK / OpenAI Agents SDK /
Microsoft Agent Framework (agir_lower.py and the per-target modules + runtimes).

Run:
    pip install google-adk openai-agents agent-framework pyyaml pytest
    pytest src/compiler/mechanical/targets_test.py

Every run here is offline and deterministic. Each framework's agents get a scripted
model plugged in where the real one goes — ADK's BaseLlm, the Agents SDK's own
ScriptedModel, an MAF chat client — so the framework's structured-output parsing and
tool calling are exercised for real. A test states exactly what the "model" answers
and then checks that the STRUCTURE (code) did the rest: the repair loop fired because
a code gate failed, the route was taken because a code guard held, and so on. The
behavioural tests run once per target: the same AG-IR must behave the same everywhere.
"""

from __future__ import annotations

import asyncio
import importlib.util
import json
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import agir_lower  # noqa: E402

agir_lower.load_toolib_builtins()
REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
# examples/ is shared by the compiler and the agent, at the repository root, one
# level above compiler/.
if not os.path.isdir(os.path.join(REPO, "examples")):
    REPO = os.path.dirname(REPO)
os.environ["SIGIL_TRACE"] = "0"
os.environ["SIGIL_OPENAI_TRACING"] = "0"
# Microsoft Agent Framework will not construct its OpenAI client without a key in
# the environment, even though every test here replaces the client with a scripted
# one before anything is sent. A placeholder is enough; a real key is left alone.
os.environ.setdefault("OPENAI_API_KEY", "sk-offline-not-a-key")


# ================================================================ harnesses ====
class Harness:
    """One target: how to swap a scripted model into its agents, and how to run."""
    target = ""
    module = ""

    def available(self) -> bool:
        return importlib.util.find_spec(self.module) is not None

    def script(self, mod, replies: dict) -> dict: ...

    def run(self, mod, task, params=None): ...

    def seen(self, model, i=0) -> str: ...

    def calls(self, model) -> int: ...


def _reply_text(r):
    return r if isinstance(r, str) else json.dumps(r)


def _agent_key(name: str) -> str:
    return name[len("worker_"):] if name.startswith("worker_") else name


class AdkHarness(Harness):
    target, module = "adk", "google.adk"

    def script(self, mod, replies):
        from google.adk.agents import LlmAgent
        from google.adk.models.base_llm import BaseLlm
        from google.adk.models.llm_response import LlmResponse
        from google.genai import types

        class ScriptedLlm(BaseLlm):
            model: str = "scripted"
            replies: list = []
            seen: list = []

            async def generate_content_async(self, llm_request, stream=False):
                self.seen.append(llm_request)
                if not self.replies:
                    raise AssertionError("scripted model ran out of replies")
                r = self.replies.pop(0)
                if isinstance(r, Exception):
                    raise r
                if isinstance(r, tuple):
                    part = types.Part(function_call=types.FunctionCall(name=r[1], args=r[2]))
                else:
                    part = types.Part(text=_reply_text(r))
                yield LlmResponse(content=types.Content(role="model", parts=[part]))

        models = {}
        for v in vars(mod).values():
            if isinstance(v, LlmAgent):
                k = _agent_key(v.name)
                v.model = models[k] = ScriptedLlm(replies=list(replies.get(k, [])), seen=[])
        return models

    def run(self, mod, task, params=None):
        return asyncio.run(mod.sigil_run(mod.root_agent, task, params))

    def seen(self, model, i=0):
        req = model.seen[i]
        user = "".join(p.text or "" for c in req.contents for p in (c.parts or []))
        resp = "".join(json.dumps(p.function_response.response) for c in req.contents
                       for p in (c.parts or []) if p.function_response)
        return f"{req.config.system_instruction}\n{user}\n{resp}"

    def calls(self, model):
        return len(model.seen)


class OpenAIAgentsHarness(Harness):
    target, module = "openai-agents", "agents"

    def script(self, mod, replies):
        from agents import Agent
        from agents.testing.model import ScriptedModel, assistant_message, function_call
        models = {}
        for v in list(vars(mod).values()):
            if isinstance(v, Agent):
                k = _agent_key(v.name)
                steps = []
                for i, r in enumerate(replies.get(k, [])):
                    steps.append(r if isinstance(r, Exception)
                                 else [function_call(r[1], r[2], call_id=f"c{i}")] if isinstance(r, tuple)
                                 else [assistant_message(_reply_text(r))])
                v.model = models[k] = ScriptedModel(steps)
        return models

    def run(self, mod, task, params=None):
        return asyncio.run(mod.sigil_run(task, params))

    def seen(self, model, i=0):
        c = model.calls[i]
        return f"{c.system_instructions}\n{json.dumps(c.input, default=str)}"

    def calls(self, model):
        return len(model.calls)


class MafHarness(Harness):
    target, module = "maf", "agent_framework"

    def script(self, mod, replies):
        from agent_framework import Agent, BaseChatClient, ChatResponse, Content, FunctionInvocationLayer, Message

        class ScriptedChatClient(FunctionInvocationLayer, BaseChatClient):
            def __init__(self, rs):
                super().__init__()
                self.replies, self.seen = list(rs), []

            async def _inner_get_response(self, *, messages, stream, options, **kwargs):
                self.seen.append((list(messages), dict(options or {})))
                if not self.replies:
                    raise AssertionError("scripted model ran out of replies")
                r = self.replies.pop(0)
                if isinstance(r, Exception):
                    raise r
                c = (Content.from_function_call(call_id=f"c{len(self.seen)}", name=r[1], arguments=r[2])
                     if isinstance(r, tuple) else Content.from_text(_reply_text(r)))
                return ChatResponse(messages=[Message(role="assistant", contents=[c])])

        models = {}
        for v in list(vars(mod).values()):
            if isinstance(v, Agent):
                k = _agent_key(v.name)
                v.client = models[k] = ScriptedChatClient(replies.get(k, []))
        return models

    def run(self, mod, task, params=None):
        return asyncio.run(mod.sigil_run(mod.workflow, task, params))

    def seen(self, model, i=0):
        msgs, opts = model.seen[i]
        return f"{opts.get('instructions')}\n" + "\n".join(str(m.to_dict() if hasattr(m, 'to_dict') else m) for m in msgs)

    def calls(self, model):
        return len(model.seen)


HARNESSES = [AdkHarness(), OpenAIAgentsHarness(), MafHarness()]


@pytest.fixture(params=HARNESSES, ids=lambda h: h.target)
def h(request):
    if not request.param.available():
        pytest.skip(f"{request.param.module} is not installed")
    return request.param


def lower(h, ir_or_text, tmp_path, name="t"):
    ir = agir_lower.parse_agir_file(ir_or_text) if isinstance(ir_or_text, str) else ir_or_text
    res = agir_lower.lower_to(h.target, ir, name)
    path = agir_lower.write_package(res["source"], str(tmp_path), res["root"], res["exports"])
    spec = importlib.util.spec_from_file_location(f"gen_{h.target.replace('-', '_')}_{res['root']}_{id(tmp_path)}", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod, res


def visits(state, nid):
    return state.get("sigil__visits__" + nid, 0)


CSV_AGIR = os.path.join(REPO, "examples", "csv-clean", "csv-clean.agir")
WP_AGIR = os.path.join(REPO, "examples", "writing-plans", "writing-plans.agir")
TRIAGE_AGIR = os.path.join(REPO, "examples", "ticket-triage", "ticket-triage.agir")


# =========================================================== lowering shape ====
def test_adk_lowering_shape(tmp_path):
    h = AdkHarness()
    if not h.available():
        pytest.skip("google-adk is not installed")
    mod, res = lower(h, open(CSV_AGIR).read(), tmp_path, "csv-clean")
    src = res["source"]
    # one fan-in JoinNode, exactly at the six-check join; the loop target is NOT a join
    assert src.count("JoinNode(name=") == 1
    assert "JoinNode(name='join__verification_gate')" in src
    assert "join__apply_header_rename" not in src
    assert "route='verification_gate->done'" in src and "route='verification_gate->fix_output'" in src
    assert "agent_decide_column_meanings = LlmAgent(" in src
    assert "output_schema=Slot_decide_column_meanings" in src
    assert "agent_read_input_csv" not in src
    assert any("MUTATE 'fix_output'" in d for d in res["deviations"])
    assert any("carry no LOOP cap" in d for d in res["deviations"])
    assert isinstance(mod.root_agent, mod.Workflow)


def test_openai_agents_lowering_shape(tmp_path):
    h = OpenAIAgentsHarness()
    if not h.available():
        pytest.skip("openai-agents is not installed")
    mod, res = lower(h, open(CSV_AGIR).read(), tmp_path, "csv-clean")
    src = res["source"]
    assert "agent_decide_column_meanings = Agent(" in src
    assert "output_type=Slot_decide_column_meanings" in src
    assert "handoffs" not in src                     # control is code, never an LLM handoff
    assert mod.JOIN_OF == {"spawn_verifications": "verification_gate"}
    assert set(mod.STEPS) == set(mod.SIGIL_NODE_IDS)


def test_maf_lowering_shape(tmp_path):
    h = MafHarness()
    if not h.available():
        pytest.skip("agent-framework is not installed")
    mod, res = lower(h, open(CSV_AGIR).read(), tmp_path, "csv-clean")
    src = res["source"]
    assert src.count("add_fan_in_edges(") == 1
    assert "n_verify_headers_match_proposed_order], n_verification_gate)" in src
    assert "condition=sigil_when('verification_gate->fix_output')" in src
    assert "agent_decide_column_meanings = sigil_agent(" in src
    assert "response_format=Slot_decide_column_meanings" in src
    assert mod.workflow.name == "clean_csv"


def test_same_deviations_on_every_target(tmp_path):
    ir = agir_lower.parse_agir_file(open(CSV_AGIR).read())
    devs = {t: agir_lower.lower_to(t, dict(ir), "csv-clean")["deviations"] for t in agir_lower.TARGETS}
    assert devs["adk"] == devs["openai-agents"] == devs["maf"]


# ================================================================ csv-clean ====
def test_csv_clean_repair_loop_is_driven_by_code_gates(h, tmp_path, monkeypatch):
    work = tmp_path / "work"
    work.mkdir()
    (work / "messy.csv").write_text(open(os.path.join(REPO, "examples", "csv-clean", "messy.csv")).read())
    monkeypatch.chdir(work)
    mod, _ = lower(h, open(CSV_AGIR).read(), tmp_path, "csv-clean")
    bad = ["first__name", "last_name", "customer_email", "signup_date", "total_spend_"]
    good = ["first_name", "last_name", "customer_email", "signup_date", "total_spend"]
    models = h.script(mod, {"decide_column_meanings": [{"proposed_headers": bad}],
                            "fix_output": [{"proposed_headers": good}]})
    report, st = h.run(mod, "clean messy.csv")
    assert report is not None, "never reached RETURN"
    # the model's first answer violated the rules; the CODE regex gate caught it,
    # the BRANCH routed to the repair slot, and the loop re-ran the pipeline
    assert visits(st, "fix_output") == 1
    assert visits(st, "apply_header_rename") == 2
    assert visits(st, "verification_gate") == 2        # the join fired once per pass
    assert visits(st, "done") == 1
    assert st["all_checks_passed"] is True
    assert (work / "cleaned.csv").read_text().splitlines()[0] == ",".join(good)
    assert report["clean_row_count"] == 9
    # the slot saw ONLY its declared operand, plus its resident knowledge
    seen = h.seen(models["decide_column_meanings"])
    assert 'name=\\"input_headers\\"' in seen or 'name="input_headers"' in seen
    assert "input_rows" not in seen.split("Operands for this step")[-1]
    assert "snake_case" in seen


def test_csv_clean_runaway_loop_faults_on_budget(h, tmp_path, monkeypatch):
    work = tmp_path / "work"
    work.mkdir()
    (work / "messy.csv").write_text("A B,C\n1,2\n")
    monkeypatch.chdir(work)
    monkeypatch.setenv("SIGIL_STEP_BUDGET", "40")
    mod, _ = lower(h, open(CSV_AGIR).read(), tmp_path, "csv-clean")
    h.script(mod, {"decide_column_meanings": [{"proposed_headers": ["Bad Name", "c"]}],
                   "fix_output": [{"proposed_headers": ["Bad Name", "c"]}] * 20})
    with pytest.raises(Exception, match="budget exhausted"):
        h.run(mod, "clean messy.csv")


# ============================================================ writing-plans ====
def test_writing_plans_generate_then_act(h, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    mod, res = lower(h, open(WP_AGIR).read(), tmp_path / "pkg", "writing-plans")
    assert "Slot_draft_header" not in res["source"]   # single-str GENERATE is plain text
    tasks = "### Task 1: add toggle\n\n```python\ndef toggle(): ...\n```"
    h.script(mod, {"draft_header": ["# Dark Mode Implementation Plan\n\n**Goal:** add a toggle."],
                   "write_tasks": ["```markdown\n" + tasks + "\n```"]})
    report, st = h.run(mod, "Write an implementation plan for dark mode. Save it as plan.md")
    assert report is not None
    assert report["tasks_md"] == tasks       # GENERATE strips the outer fence, keeps inner code
    assert report["plan_ok"] is True
    assert os.path.basename(report["plan_file"]) == "plan.md"   # ACT path from the task (§7.3)
    text = open(report["plan_file"]).read()
    assert text.startswith("# Dark Mode Implementation Plan") and "### Task 1" in text
    assert res["deviations"] == []


# ============================================================ synthetic IRs ====
SELECT_IR = """
---
name: route_op
description: pick an op and branch on it
---
types:
  Op: {kind: enum, members: [merge, split]}
walker:
  name: RouteOp
  carries:
    task: {type: str, role: input}
    op: {type: Op, produced_by: classify}
    result: {type: str, produced_by: do_merge}
nodes:
  - {id: classify, type: SELECT, reads: [task], writes: [op], doc: "Which operation does the task ask for?"}
  - {id: route, type: BRANCH, reads: [op]}
  - {id: do_merge, type: COMPUTE, writes: [result], body: "result = 'merged'"}
  - {id: do_split, type: COMPUTE, writes: [result], body: "result = 'split'"}
  - {id: done, type: RETURN, reads: [result]}
edges:
  - {from: classify, to: route}
  - {from: route, to: do_merge, guard: "op == Op.merge"}
  - {from: route, to: do_split, guard: "op == split"}
  - {from: do_merge, to: done}
  - {from: do_split, to: done}
"""


def test_select_is_an_enum_and_the_branch_is_code(h, tmp_path):
    mod, res = lower(h, SELECT_IR, tmp_path)
    assert "T_Op = Literal['merge', 'split']" in res["source"] and "op: T_Op" in res["source"]
    # an OR-merge after a guarded BRANCH is NOT a join (only one arm ever arrives)
    assert "JoinNode(name=" not in res["source"] and "add_fan_in_edges(" not in res["source"]
    h.script(mod, {"classify": [{"op": "split"}]})
    report, st = h.run(mod, "split the pdf")
    assert report["result"] == "split" and visits(st, "do_merge") == 0
    mod2, _ = lower(h, SELECT_IR, tmp_path / "b")
    h.script(mod2, {"classify": [{"op": "merge"}]})
    report2, _ = h.run(mod2, "merge them")
    assert report2["result"] == "merged"           # `Op.merge` resolves to the member


def test_slot_retries_past_an_invalid_answer(h, tmp_path):
    mod, _ = lower(h, SELECT_IR, tmp_path)
    models = h.script(mod, {"classify": [{"op": "rotate"}, {"op": "split"}]})
    report, _ = h.run(mod, "split it")
    assert report["result"] == "split"
    assert h.calls(models["classify"]) == 2


def test_select_rejects_a_value_outside_the_enum(h, tmp_path):
    mod, _ = lower(h, SELECT_IR, tmp_path)
    h.script(mod, {"classify": [{"op": "rotate"}] * 3})
    with pytest.raises(Exception, match="no schema-valid result"):
        h.run(mod, "rotate it")


DEAD_END_IR = """
walker:
  carries:
    task: {type: str, role: input}
    n: {type: int, produced_by: count}
nodes:
  - {id: count, type: COMPUTE, writes: [n], body: "n = 5"}
  - {id: pick, type: BRANCH, reads: [n]}
  - {id: a, type: COMPUTE, body: "n = 1", writes: [n]}
  - {id: b, type: COMPUTE, body: "n = 2", writes: [n]}
  - {id: done, type: RETURN}
edges:
  - {from: count, to: pick}
  - {from: pick, to: a, guard: "n < 1"}
  - {from: pick, to: b, guard: "n == 2"}
  - {from: a, to: done}
  - {from: b, to: done}
"""


def test_route_dead_end_is_a_fault_not_a_silent_success(h, tmp_path):
    mod, _ = lower(h, DEAD_END_IR, tmp_path)
    with pytest.raises(Exception, match="route dead-end at 'pick'"):
        h.run(mod, "go")


LOOP_CAP_IR = """
walker:
  carries:
    task: {type: str, role: input}
    draft: {type: str, produced_by: write}
    ok: {type: bool, produced_by: check}
nodes:
  - {id: write, type: GENERATE, reads: [task], writes: [draft], doc: "Write a haiku."}
  - {id: check, type: LOOP, reads: [draft], writes: [ok], tool: has_three_lines, cap: 2}
  - {id: done, type: RETURN, reads: [draft]}
edges:
  - {from: write, to: check}
  - {from: check, to: done, guard: "ok"}
  - {from: check, to: write, guard: "not ok"}
tools:
  has_three_lines:
    sig: "(draft) -> bool"
    surface: OBSERVE
    body: |
      def has_three_lines(draft):
          return len([l for l in draft.splitlines() if l.strip()]) == 3
"""


def test_loop_cap_advances_instead_of_spinning(h, tmp_path):
    mod, res = lower(h, LOOP_CAP_IR, tmp_path)
    assert not any("LOOP cap" in d for d in res["deviations"])
    h.script(mod, {"write": ["one line"] * 5})
    report, st = h.run(mod, "haiku")
    assert visits(st, "write") == 2 and visits(st, "check") == 2
    assert st["ok"] is False and report is not None   # capped, advanced, reported


PARALLEL_IR = """
walker:
  carries:
    task: {type: str, role: input}
    topics: {type: "list[str]", produced_by: plan}
    notes: {type: "list[str]", produced_by: fan}
nodes:
  - {id: plan, type: COMPUTE, writes: [topics], body: "topics = ['a', 'b', 'c']"}
  - {id: fan, type: PARALLEL, reads: [topics], writes: [notes], doc: "Write one note on the topic.",
     concurrency: {isolation: shared_read}}
  - {id: done, type: RETURN}
edges:
  - {from: plan, to: fan}
  - {from: fan, to: done}
"""


def test_data_parallel_runs_one_worker_per_element(h, tmp_path):
    mod, _ = lower(h, PARALLEL_IR, tmp_path)
    models = h.script(mod, {"fan": [{"result": "n1"}, {"result": "n2"}, {"result": "n3"}]})
    report, st = h.run(mod, "notes")
    assert sorted(report["notes"]) == ["n1", "n2", "n3"]
    assert h.calls(models["fan"]) == 3


DELEGATE_IR = """
walker:
  carries:
    task: {type: str, role: input}
    answer: {type: str, produced_by: investigate}
nodes:
  - {id: investigate, type: DELEGATE, reads: [task], writes: [answer],
     doc: "Find out how many lines notes.txt has.", autonomy: {tools: [count_lines]}}
  - {id: done, type: RETURN}
edges:
  - {from: investigate, to: done}
tools:
  count_lines:
    sig: "(file_name: str) -> int"
    surface: OBSERVE
    doc: "Count the lines of a file."
    body: |
      def count_lines(file_name):
          return len(open(file_name).read().splitlines())
"""


def test_delegate_gets_its_tools_and_a_typed_result(h, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "notes.txt").write_text("a\nb\nc\n")
    mod, res = lower(h, DELEGATE_IR, tmp_path / "pkg")
    assert "tool__count_lines" in res["source"]
    models = h.script(mod, {"investigate": [("call", "count_lines", {"file_name": "notes.txt"}),
                                            {"answer": "3 lines"}]})
    report, st = h.run(mod, "how long is notes.txt")
    assert report["answer"] == "3 lines"
    # the second model turn saw the tool's REAL result (3), computed by the tool code
    assert h.calls(models["investigate"]) == 2
    assert "3" in h.seen(models["investigate"], 1).split("count_lines")[-1]


def test_forbidden_edges_are_absent(h, tmp_path):
    ir = agir_lower.parse_agir_file(DEAD_END_IR)
    ir["edges"].append({"from": "count", "to": "done", "modality": "forbidden"})
    res = agir_lower.lower_to(h.target, ir, "t")
    src = res["source"]
    assert "(n_count, n_done)" not in src                   # adk
    assert "add_edge(n_count, n_done" not in src            # maf
    if h.target == "openai-agents":                         # count's only successor is pick
        assert "    return ['pick']" in src.split("async def n_count(st):")[1].split("async def")[0]


# =========================================== hand-authored: ticket-triage ====
TICKET = "From: Priya <priya@northwind.io>\nSubject: charged twice\n\nWe were charged twice today."
GOOD = {"customer_email": "priya@northwind.io", "product": "Team", "severity": 4, "summary": "double charge"}


def _triage(h, tmp_path, monkeypatch, extract, fix):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "ticket.txt").write_text(TICKET)
    mod, res = lower(h, open(TRIAGE_AGIR).read(), tmp_path / "pkg", "ticket-triage")
    models = h.script(mod, {"classify": [{"category": "billing"}], "extract_fields": [extract],
                            "fix_fields": fix, "draft_page": ["SEV4 page"], "draft_reply": ["reply"]})
    report, st = h.run(mod, "triage ticket.txt")
    return report, st, models, json.loads((tmp_path / "triage.json").read_text())


def test_triage_code_gate_repairs_a_hallucinated_email(h, tmp_path, monkeypatch):
    bad = dict(GOOD, customer_email="priya@northwind.com")       # not in the ticket
    report, st, models, rec = _triage(h, tmp_path, monkeypatch, bad, [GOOD])
    assert visits(st, "fix_fields") == 1 and visits(st, "validate_fields") == 2
    # the repair slot was told exactly what the code gate found
    assert "customer_email does not appear in the ticket" in h.seen(models["fix_fields"])
    assert rec["fields"]["customer_email"] == "priya@northwind.io"
    assert rec["action"] == "page" and visits(st, "draft_reply") == 0


def test_triage_loop_cap_advances_with_the_problem_on_record(h, tmp_path, monkeypatch):
    bad = dict(GOOD, customer_email="nobody", severity=2)
    report, st, models, rec = _triage(h, tmp_path, monkeypatch, bad, [bad, bad, bad])
    assert visits(st, "validate_fields") == 2 and visits(st, "fix_fields") == 1   # cap: 2
    assert st["fields_ok"] is False and "not a valid address" in st["field_problems"]
    assert rec["action"] == "reply"                     # severity 2 -> the default edge
    assert report is not None


# =================================================== the tool boundary (§7.7) ====
# What a tool body receives is specified, so one tool body runs on every backend: a
# declared object is a mapping, a declared enum is its member's name. The Jac
# backend's half of this is src/lowering_fix_tests.jac.
ABI_IR = """
types:
  Kind: {kind: enum, members: [alpha, beta]}
  Rec:
    kind: object
    fields:
      label: {type: str, doc: "a label"}
      count: {type: int, doc: "a count"}
walker:
  carries:
    task: {type: str, role: input}
    kind: {type: Kind, produced_by: pick}
    rec: {type: Rec, produced_by: pull}
    seen: {type: str, produced_by: probe}
nodes:
  - {id: pick, type: SELECT, reads: [task], writes: [kind], doc: "Pick the kind."}
  - {id: pull, type: EXTRACT, output: Rec, reads: [task], writes: [rec], doc: "Pull the record."}
  - {id: probe, type: COMPUTE, tool: probe, reads: [kind, rec], writes: [seen]}
  - {id: done, type: RETURN, reads: [seen]}
edges:
  - {from: pick, to: pull}
  - {from: pull, to: probe}
  - {from: probe, to: done}
tools:
  probe:
    sig: "(kind, rec) -> str"
    surface: OBSERVE
    serves: [probe]
    body: |
      def probe(kind, rec):
          import json
          return json.dumps({
              "rec_is_mapping": isinstance(rec, dict),
              "kind_is_str": isinstance(kind, str),
              "kind": kind,
              "kind_equals_name": kind == "alpha",
              "label": rec["label"],
              "count": rec.get("count"),
              "keys": sorted(rec),
              "json": json.loads(json.dumps({"rec": rec, "kind": kind})),
          })
"""


def test_a_tool_receives_an_object_as_a_mapping_and_an_enum_as_its_name(h, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    mod, res = lower(h, ABI_IR, tmp_path / "pkg", "abi")
    h.script(mod, {"pick": [{"kind": "alpha"}], "pull": [{"label": "x", "count": 2}]})
    report, st = h.run(mod, "probe the boundary")
    seen = json.loads(st["seen"])
    assert seen == {
        "rec_is_mapping": True, "kind_is_str": True, "kind": "alpha", "kind_equals_name": True,
        "label": "x", "count": 2, "keys": ["count", "label"],
        "json": {"rec": {"label": "x", "count": 2}, "kind": "alpha"},
    }


# No model in this one: a code tool RETURNS an enum (as its name) and an object (as a
# mapping), a code guard routes on the enum, and a second tool receives both. What it
# writes must be these exact bytes on every backend; src/lowering_fix_tests.jac runs
# the same document on the Jac backend against the same string.
ABI_ROUND_TRIP_IR = """
types:
  Kind: {kind: enum, members: [alpha, beta]}
  Rec:
    kind: object
    fields:
      label: {type: str, doc: "a label"}
      count: {type: int, doc: "a count"}
walker:
  name: AbiRoundTrip
  carries:
    task: {type: str, role: input}
    kind: {type: Kind, produced_by: make}
    rec: {type: Rec, produced_by: make}
    seen: {type: str, produced_by: probe}
nodes:
  - {id: make, type: COMPUTE, tool: make, reads: [task], writes: [kind, rec]}
  - {id: route, type: BRANCH, reads: [kind]}
  - {id: probe, type: COMPUTE, tool: probe, reads: [kind, rec], writes: [seen]}
  - {id: done, type: RETURN, reads: [seen]}
edges:
  - {from: make, to: route}
  - {from: route, to: probe, guard: "kind == 'beta'"}
  - {from: route, to: done, guard: otherwise}
  - {from: probe, to: done}
tools:
  make:
    sig: "(task) -> (kind, rec)"
    surface: OBSERVE
    serves: [make]
    body: |
      def make(task):
          return "beta", {"label": "x", "count": 2}
  probe:
    sig: "(kind, rec) -> str"
    surface: OBSERVE
    serves: [probe]
    body: |
      def probe(kind, rec):
          import json
          out = json.dumps({"kind": kind, "rec": rec, "is": [isinstance(kind, str), isinstance(rec, dict)]}, sort_keys=True)
          open("seen.json", "w").write(out)
          return out
"""
ABI_ROUND_TRIP_SEEN = '{"is": [true, true], "kind": "beta", "rec": {"count": 2, "label": "x"}}'


def test_an_object_and_an_enum_round_trip_through_code_tools(h, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    mod, res = lower(h, ABI_ROUND_TRIP_IR, tmp_path / "pkg", "abi-round-trip")
    report, st = h.run(mod, "go")
    assert visits(st, "probe") == 1                      # the guard saw the returned member
    assert st["seen"] == ABI_ROUND_TRIP_SEEN
    assert (tmp_path / "seen.json").read_text() == ABI_ROUND_TRIP_SEEN


# The edges of the same rule (§5.1 initial values, §7.7 returns), again with no model.
# The tool returns a name that is not a member and a mapping with a field missing and a
# field too many; `spare` is never written. So: the enum keeps its initial value (the
# first member), the missing field takes its default, the extra field is dropped, and
# the unwritten object arrives with every field at its default.
ABI_MISFIT_IR = """
types:
  Kind: {kind: enum, members: [alpha, beta]}
  Rec:
    kind: object
    fields:
      label: {type: str, doc: "a label"}
      count: {type: int, doc: "a count"}
walker:
  name: AbiMisfit
  carries:
    task: {type: str, role: input}
    kind: {type: Kind, produced_by: make}
    rec: {type: Rec, produced_by: make}
    spare: {type: Rec, produced_by: never}
    seen: {type: str, produced_by: probe}
nodes:
  - {id: make, type: COMPUTE, tool: make, reads: [task], writes: [kind, rec]}
  - {id: probe, type: COMPUTE, tool: probe, reads: [kind, rec, spare], writes: [seen]}
  - {id: done, type: RETURN, reads: [seen]}
edges:
  - {from: make, to: probe}
  - {from: probe, to: done}
tools:
  make:
    sig: "(task) -> (kind, rec)"
    surface: OBSERVE
    serves: [make]
    body: |
      def make(task):
          return "gamma", {"label": "x", "extra": 1}
  probe:
    sig: "(kind, rec, spare) -> str"
    surface: OBSERVE
    serves: [probe]
    body: |
      def probe(kind, rec, spare):
          import json
          out = json.dumps({"kind": kind, "rec": rec, "spare": spare}, sort_keys=True)
          open("seen.json", "w").write(out)
          return out
"""
ABI_MISFIT_SEEN = '{"kind": "alpha", "rec": {"count": 0, "label": "x"}, "spare": {"count": 0, "label": ""}}'


def test_a_misfitting_return_and_an_unwritten_carry_are_the_same_everywhere(h, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    mod, res = lower(h, ABI_MISFIT_IR, tmp_path / "pkg", "abi-misfit")
    report, st = h.run(mod, "go")
    assert st["seen"] == ABI_MISFIT_SEEN
    assert st["kind"] == "alpha" and st["rec"] == {"label": "x", "count": 0}


# ================================================= faults are never silent ====
HOLLOW_IR = """
walker:
  carries:
    task: {type: str, role: input}
    data: {type: str, produced_by: fetch}
nodes:
  - {id: fetch, type: OBSERVE, tool: mystery_tool, writes: [data]}
  - {id: done, type: RETURN}
edges:
  - {from: fetch, to: done}
tools:
  mystery_tool: {surface: OBSERVE}
"""


def test_hollow_tool_is_a_fault_not_a_wrong_answer(h, tmp_path):
    mod, res = lower(h, HOLLOW_IR, tmp_path)
    assert any("hollow" in d for d in res["deviations"])
    with pytest.raises(Exception, match="hollow tool: mystery_tool"):
        h.run(mod, "go")


def test_standalone_cli_embeds_builtin_tools(tmp_path):
    # run as a script, agir_lower is `__main__` AND `agir_lower`: the builtin table
    # must reach the copy the target module uses (read_file lowered hollow once)
    import subprocess
    for t in agir_lower.TARGETS:
        out = subprocess.run([sys.executable, "-I", os.path.join(os.path.dirname(__file__), "agir_lower.py"),
                              TRIAGE_AGIR, str(tmp_path / t), "--target", t],
                             capture_output=True, text=True, check=True).stdout
        assert "hollow" not in out, out
        src = open(os.path.join(tmp_path, t, "ticket_triage", "agent.py")).read()
        assert "def read_file(path):" in src


def test_rate_limit_backs_off_without_spending_attempts(h, tmp_path, monkeypatch):
    monkeypatch.setenv("SIGIL_SLOT_RETRIES", "0")       # one validation attempt only
    monkeypatch.setenv("SIGIL_RATE_LIMIT_WAIT", "5")
    mod, _ = lower(h, SELECT_IR, tmp_path)
    limited = RuntimeError("429 RESOURCE_EXHAUSTED: quota exceeded per minute. Please retry in 0s.")
    models = h.script(mod, {"classify": [limited, {"op": "split"}]})
    report, _ = h.run(mod, "split it")
    assert report["result"] == "split"


# ---------------------------------------------------------- ESCALATE / recover ----
RECOVER_IR = """
walker:
  carries:
    task: {type: str, role: input}
    path: {type: str, role: input}
    text: {type: str, produced_by: rd}
nodes:
  - id: rd
    type: OBSERVE
    tool: rt
    reads: [path]
    writes: [text]
    recover: {attempts: 1, repair: {doc: "fix the path"}, escalate: {doc: "reading failed"}}
  - {id: done, type: RETURN, reads: [text]}
edges:
  - {from: rd, to: done}
tools:
  rt: {sig: "(path) -> str", surface: OBSERVE, serves: [rd], body: "def rt(path):\\n    return open(path).read()\\n"}
"""


def test_recover_expansion_leaves_the_document_alone_and_is_idempotent():
    import copy
    import agir_expand
    ir = agir_lower.parse_agir_file(RECOVER_IR)
    before = copy.deepcopy(ir)
    for t in agir_lower.TARGETS:
        agir_lower.lower_to(t, ir, "rec")
    assert ir == before, "lowering changed the caller's document"
    once = agir_expand.expanded(ir)
    twice = agir_expand.expanded(once)
    assert once == twice
    ids = [n["id"] for n in once["nodes"]]
    assert ids[:5] == ["rd", "rd__check", "rd__repair", "rd__count", "rd__escalate"], ids
    assert "recover" not in once["nodes"][0]
    assert agir_expand.problems(ir) == []


def test_recover_cycles_are_not_reported_as_uncapped(h, tmp_path):
    _mod, res = lower(h, RECOVER_IR, tmp_path)
    assert not [d for d in res["deviations"] if "carry no LOOP cap" in d], res["deviations"]


# ============================================== names and typed values ====
ALIAS_IR = """
types:
  Row:
    kind: object
    fields:
      class: {type: str, doc: "the class"}
      due-date: {type: str, doc: "when"}
      match: {type: str, doc: "the rule"}
      case: {type: int, doc: "the case"}
walker:
  carries:
    task: {type: str, role: input}
    row: {type: Row, produced_by: fill}
    class: {type: str, produced_by: fill2}
    seen: {type: str, produced_by: look}
nodes:
  - {id: fill, type: EXTRACT, output: Row, reads: [task], writes: [row], doc: "Fill the row."}
  - {id: fill2, type: EXTRACT, reads: [task], writes: [class], doc: "Name the class."}
  - {id: look, type: COMPUTE, tool: look, reads: [row], writes: [seen]}
  - {id: done, type: RETURN, reads: [seen]}
edges:
  - {from: fill, to: fill2}
  - {from: fill2, to: look}
  - {from: look, to: done}
tools:
  look:
    sig: "(row) -> str"
    surface: OBSERVE
    body: |
      def look(row):
          return row["class"] + "/" + row["due-date"] + "/" + row["match"] + "/" + str(row["case"])
"""


def test_names_that_are_not_identifiers_keep_their_name_in_schemas_and_values(h, tmp_path):
    # a field or carry renamed for Python (`class_`, `due_date`, and the soft keywords
    # `match_`, `case_`) was what the model was asked to fill, and the result was then
    # looked up under the original name
    mod, res = lower(h, ALIAS_IR, tmp_path)
    assert not [d for d in res["deviations"] if "not a Python identifier" in d]
    h.script(mod, {"fill": [{"class": "B", "due-date": "May", "match": "m", "case": 4}], "fill2": [{"class": "A"}]})
    report, st = h.run(mod, "go")
    assert st["row"] == {"class": "B", "due-date": "May", "match": "m", "case": 4} and st["class"] == "A"
    assert st["seen"] == "B/May/m/4"


def test_lowering_helpers_handle_quotes_brackets_and_colliding_ids():
    assert agir_lower._pystr("a\nb'") == repr("a\nb'")
    for s in ("a\nb'", "a\nb", "x\r\ny", "q'''\nz"):
        assert eval(agir_lower._pystr(s)) == s
    assert agir_lower._parse_sig("(a: dict[str, int], b) -> str")[:2] == (["a", "b"], ["dict[str, int]", ""])
    assert agir_lower._ident("type") == "type" and agir_lower._ident("class") == "class_"
    ir = agir_lower.parse_agir_file("""
nodes:
  - {id: a-b, type: COMPUTE, writes: [x], body: "x = 1"}
  - {id: a_b, type: COMPUTE, writes: [y], body: "y = 2"}
  - {id: done, type: RETURN}
edges:
  - {from: a-b, to: a_b}
  - {from: a_b, to: done}
""")
    for t in agir_lower.TARGETS:
        src = agir_lower.lower_to(t, ir, "ids")["source"]
        assert src.count("def n_a_b(") == 1 and src.count("def n_a_b_2(") == 1, t


def test_knowledge_ending_in_a_quote_lowers(h, tmp_path):
    ir = """
knowledge:
  note: {body: "line one\\nit's 'quoted'", resident_on: [w]}
walker:
  carries:
    task: {type: str, role: input}
    out: {type: str, produced_by: w}
nodes:
  - {id: w, type: COMPUTE, reads: [note], writes: [out], body: "out = note"}
  - {id: done, type: RETURN, reads: [out]}
edges:
  - {from: w, to: done}
"""
    mod, _ = lower(h, ir, tmp_path)
    assert mod.SIGIL_KNOWLEDGE["note"] == "line one\nit's 'quoted'"


LIST_FIELDS_IR = """
types:
  Rec:
    kind: object
    fields:
      - {count: {type: int}}
      - {name: label, type: str}
walker:
  carries:
    task: {type: str, role: input}
    rec: {type: Rec, produced_by: make}
    seen: {type: str, produced_by: look}
nodes:
  - {id: look, type: COMPUTE, tool: look, reads: [rec], writes: [seen]}
  - {id: make, type: COMPUTE, tool: make, reads: [task], writes: [rec]}
  - {id: done, type: RETURN, reads: [rec]}
edges:
  - {from: look, to: make}
  - {from: make, to: done}
tools:
  look:
    sig: "(rec) -> str"
    surface: OBSERVE
    body: |
      def look(rec):
          import json
          return json.dumps(rec, sort_keys=True)
  make:
    sig: "(task) -> Rec"
    surface: OBSERVE
    body: |
      def make(task):
          return {"count": "4", "label": 7, "extra": 1}
"""


def test_object_fields_given_as_a_list(h, tmp_path):
    # the list form of `fields` gave an unwritten carry the default {} and typed every
    # `{name: {type: ..}}` field as `any`
    mod, _ = lower(h, LIST_FIELDS_IR, tmp_path)
    report, st = h.run(mod, "go")
    assert st["seen"] == '{"count": 0, "label": ""}'
    assert st["rec"] == {"count": 4, "label": "7"}


# ============================================ guards, loops and joins ====
GUARD_BUILTIN_IR = """
walker:
  carries:
    task: {type: str, role: input}
    items: {type: "list[str]", produced_by: split}
    n: {type: int, produced_by: count}
    note: {type: str, produced_by: [many, few]}
nodes:
  - {id: split, type: COMPUTE, reads: [task], writes: [items], body: "items = task.split()"}
  - {id: count, type: COMPUTE, reads: [items], writes: [n], body: "n = len(items)"}
  - {id: pick, type: BRANCH, reads: [items]}
  - {id: many, type: COMPUTE, reads: [n], writes: [note], body: "note = 'many ' + str(n)"}
  - {id: few, type: COMPUTE, reads: [n], writes: [note], body: "note = 'few ' + str(n)"}
  - {id: done, type: RETURN, reads: [note]}
edges:
  - {from: split, to: count}
  - {from: count, to: pick}
  - {from: pick, to: many, guard: "len(items) > 2"}
  - {from: pick, to: few, guard: otherwise}
  - {from: many, to: done}
  - {from: few, to: done}
"""


def test_builtins_resolve_in_guards_and_compute_bodies(h, tmp_path):
    # the guard and body namespaces answered every unknown name with its own spelling,
    # so `len` was the string 'len': the guard was silently false and `n` stayed 0
    mod, _ = lower(h, GUARD_BUILTIN_IR, tmp_path)
    report, st = h.run(mod, "a b c")
    assert st["n"] == 3 and st["note"] == "many 3", st
    assert "_errors" not in report, report
    report, st = h.run(mod, "a b")
    assert st["note"] == "few 2"


def test_a_guard_that_cannot_be_evaluated_is_recorded(h, tmp_path):
    ir = GUARD_BUILTIN_IR.replace('"len(items) > 2"', '"items.nope > 2"')
    mod, _ = lower(h, ir, tmp_path)
    report, st = h.run(mod, "a b c")
    assert st["note"] == "few 3"          # it does not hold: the default is taken ...
    assert "items.nope" in report["_errors"]["pick"], report   # ... and it is not silent


UNGUARDED_LOOP_IR = """
walker:
  carries:
    task: {type: str, role: input}
    count: {type: int, produced_by: body}
    seen: {type: int, produced_by: chk}
nodes:
  - {id: body, type: COMPUTE, reads: [count], writes: [count], body: "count = count + 1"}
  - {id: chk, type: LOOP, cap: 3, reads: [count], writes: [seen], body: "seen = count"}
  - {id: done, type: RETURN, reads: [count]}
edges:
  - {from: body, to: chk}
  - {from: chk, to: body}
  - {from: chk, to: done}
"""


def test_a_capped_loop_without_guards_repeats_until_its_cap(h, tmp_path):
    # both unguarded edges used to fire on every pass: body and done ran together and
    # RETURN ran three times
    mod, res = lower(h, UNGUARDED_LOOP_IR, tmp_path)
    assert any("LOOP 'chk' has no guarded edge" in d for d in res["deviations"]), res["deviations"]
    report, st = h.run(mod, "go")
    assert (visits(st, "body"), visits(st, "chk"), visits(st, "done")) == (3, 3, 1)
    assert st["count"] == 3 and report["count"] == 3


ROUTED_FANOUT_IR = """
walker:
  carries:
    task: {type: str, role: input}
    skip: {type: bool, produced_by: start}
    x: {type: int, produced_by: d1}
    y: {type: int, produced_by: d2}
    total: {type: int, produced_by: merge}
nodes:
  - {id: start, type: BRANCH, reads: [task], writes: [skip], body: "skip = task == 'skip'"}
  - {id: d1, type: COMPUTE, reads: [task], writes: [x], body: "x = 1"}
  - {id: d2, type: COMPUTE, reads: [task], writes: [y], body: "y = 2"}
  - {id: merge, type: COMPUTE, reads: [x, y], writes: [total], body: "total = x + y"}
  - {id: done, type: RETURN, reads: [total]}
edges:
  - {from: start, to: merge, guard: "skip"}
  - {from: start, to: d1}
  - {from: start, to: d2}
  - {from: d1, to: merge}
  - {from: d2, to: merge}
  - {from: merge, to: done}
"""


def test_a_routing_fanout_joins_its_defaults_and_its_guarded_route_bypasses(h, tmp_path):
    # no guard holding, both default routes run: their merge is an AND-join (it ran
    # once per branch); the guarded route reaches the same instruction around the join
    mod, _ = lower(h, ROUTED_FANOUT_IR, tmp_path / "go")
    report, st = h.run(mod, "go")
    assert (visits(st, "d1"), visits(st, "d2"), visits(st, "merge"), visits(st, "done")) == (1, 1, 1, 1)
    assert st["total"] == 3
    mod, _ = lower(h, ROUTED_FANOUT_IR, tmp_path / "skip")
    report, st = h.run(mod, "skip")
    assert (visits(st, "d1"), visits(st, "merge"), visits(st, "done")) == (0, 1, 1)
ASK_IR = """
walker:
  carries:
    task: {type: str, role: input}
    ok: {type: bool, produced_by: ask}
nodes:
  - {id: ask, type: ESCALATE, doc: "Proceed?", writes: [ok], timeout: 0.3}
  - {id: yes, type: RETURN}
  - {id: no, type: RETURN}
edges:
  - {from: ask, to: yes, guard: "ask__status == answered"}
  - {from: ask, to: no, guard: "ask__status != answered"}
"""


def test_scripted_replies_start_over_with_every_run(h, tmp_path, monkeypatch):
    # §4.6: the scripted channel is the replies of ONE run. The queue was read once
    # per module, so a second run in the process found it drained (timeout) and a
    # changed SIGIL_HUMAN_ANSWERS was never read again.
    mod, _ = lower(h, ASK_IR, tmp_path)
    monkeypatch.setenv("SIGIL_HUMAN_ANSWERS", '["yes"]')
    for _ in range(2):
        _, st = h.run(mod, "go")
        assert (st["ask__status"], st["ok"]) == ("answered", True)
    monkeypatch.setenv("SIGIL_HUMAN_ANSWERS", '["no"]')
    _, st = h.run(mod, "go")
    assert (st["ask__status"], st["ok"]) == ("answered", False)


def test_terminal_question_honours_its_timeout(h, tmp_path, monkeypatch):
    # §4.6: a wait in-process MUST honour `timeout`. The terminal channel blocked on
    # input() for as long as nobody typed.
    import threading
    import time
    mod, _ = lower(h, ASK_IR, tmp_path)
    monkeypatch.delenv("SIGIL_HUMAN_ANSWERS", raising=False)
    monkeypatch.setenv("SIGIL_HUMAN", "stdin")
    master, slave = os.openpty()
    tty = os.fdopen(slave, "r")
    monkeypatch.setattr(sys, "stdin", tty)
    box = {}

    def go():
        try:
            box["st"] = h.run(mod, "go")[1]
        except BaseException as e:      # noqa: BLE001 - reported below
            box["err"] = e
    t0 = time.time()
    th = threading.Thread(target=go, daemon=True)
    th.start()
    th.join(10)
    try:
        assert not th.is_alive(), "the question waited past its 0.3 s timeout"
        assert "err" not in box, box.get("err")
        assert box["st"]["ask__status"] == "timeout" and time.time() - t0 < 10
    finally:
        os.close(master)
        tty.close()
