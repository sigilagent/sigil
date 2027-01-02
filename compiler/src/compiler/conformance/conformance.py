"""The cross-backend conformance suite: one set of AG-IR cases, every backend.

A case is a YAML file in cases/: one AG-IR, and one or more runs of it. A run says
what the task and inputs are, what each model slot answers (in call order), and what
must be true afterwards. Every backend lowers the same document, runs it with those
scripted answers, and is compared against the same expectations:

    visits     how many times each instruction executed
    snapshot   the final value of the carries named in `observe`
    files      the exact content of files the run must leave behind
    prompts    text that must appear in what a model slot was sent
    fault      the run must abort (ais-spec §10.1) instead of reaching RETURN

A run may also script a person (`human:`, for ESCALATE): the replies in order, null
for no reply. A run without it has no person to ask. Both reach every backend the
same way, as SIGIL_HUMAN_ANSWERS in the environment.

Cases are read through the expansion every backend applies (agir_expand.py), so a
`recover:` region's generated instructions can be scripted and counted like any
other: `fetch__repair` answers like a slot, `fetch__check` has a visit count.

So a case is not "the ADK lowering does X". It is "this program means X", and a
backend that disagrees is wrong, whichever one it is.

Two runners use this module, because the backends live in two worlds:
    src/compiler/mechanical/conformance_test.py   pytest: Google ADK, OpenAI Agents SDK,
                                                  Microsoft Agent Framework
    src/conformance_tests.jac                     jac test: the Jac/OSP backend

How the snapshot is taken. No backend exposes its final carries the same way, so the
suite does not ask them to. prepare() adds one instruction to the document, in front
of RETURN: a COMPUTE whose tool receives the observed carries and writes them to
snapshot.json. It is an ordinary tool call, so it also holds every backend to the
tool boundary (ais-spec §7.7): what the tool receives must serialize to the same JSON.

A backend that is known not to conform to a case is listed under the case's
`known_divergence`, with the reason. The runners then REQUIRE it to fail: when the
backend is fixed the case starts failing until the entry is removed, so the list
cannot go stale.

Standard library and PyYAML only.
"""

from __future__ import annotations

import copy
import glob
import json
import os

import yaml

import sys as _sys

_MECH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mechanical")
if _MECH not in _sys.path:
    _sys.path.insert(0, _MECH)
from agir_expand import expanded  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
CASES_DIR = os.path.join(HERE, "cases")
SNAPSHOT_NODE = "zz_snapshot"
SNAPSHOT_FILE = "snapshot.json"
MODEL_OPCODES = ("SELECT", "EXTRACT", "MUTATE", "GENERATE", "DELEGATE")
BACKENDS = ("adk", "openai-agents", "maf", "jac")


def load_cases() -> list[dict]:
    """Every case file, as {name, doc, covers, agir, observe, runs, known_divergence, path}."""
    out = []
    for path in sorted(glob.glob(os.path.join(CASES_DIR, "*.yaml"))):
        with open(path, encoding="utf-8") as f:
            c = yaml.safe_load(f)
        c["path"] = path
        c.setdefault("name", os.path.splitext(os.path.basename(path))[0])
        c.setdefault("observe", [])
        c.setdefault("known_divergence", {})
        for r in c["runs"]:
            r.setdefault("task", "go")
            r.setdefault("params", {})
            r.setdefault("files", {})
            r.setdefault("calls", [])
            r.setdefault("expect", {})
            r.setdefault("human", None)
        out.append(c)
    return out


def run_ids() -> list[tuple[str, str]]:
    return [(c["name"], r["id"]) for c in load_cases() for r in c["runs"]]


def find(case_name: str, run_id: str) -> tuple[dict, dict]:
    for c in load_cases():
        if c["name"] == case_name:
            for r in c["runs"]:
                if r["id"] == run_id:
                    return c, r
    raise KeyError(f"{case_name}/{run_id}")


def _ir(case: dict) -> dict:
    """The case's program as every backend lowers it: expanded."""
    ir = yaml.safe_load(case["agir"])
    if not isinstance(ir, dict):
        raise ValueError(f"{case['name']}: agir is not a mapping")
    return expanded(ir)


def human_env(run: dict) -> dict[str, str]:
    """The scripted person, as the environment every backend reads it from. Empty when
    the run has no person: the variable must then be absent, not empty."""
    if run.get("human") is None:
        return {}
    return {"SIGIL_HUMAN_ANSWERS": json.dumps(list(run["human"]))}


def _nodes(ir: dict) -> list[dict]:
    return [n for n in (ir.get("nodes") or []) if isinstance(n, dict) and n.get("id")]


def _ntype(n: dict) -> str:
    return str(n.get("type") or "").strip().upper()


def prepare(case: dict) -> str:
    """The case's AG-IR as text, with the snapshot instruction added before RETURN.
    The text is the document as written (unexpanded): expanding it is the backend's job."""
    ir = yaml.safe_load(case["agir"])
    observe = [str(c) for c in case.get("observe") or []]
    nodes = _nodes(ir)
    returns = [n for n in nodes if _ntype(n) == "RETURN"]
    if not observe or not returns:
        return yaml.safe_dump(ir, sort_keys=False, allow_unicode=True, width=1000)
    ret = str(returns[0]["id"])
    carries = ir.setdefault("walker", {}).setdefault("carries", {})
    carries[SNAPSHOT_NODE] = {"type": "str", "produced_by": SNAPSHOT_NODE}
    pairs = ", ".join(f'"{c}": {c}' for c in observe)
    body = (f"def {SNAPSHOT_NODE}({', '.join(observe)}):\n"
            f"    import json\n"
            f"    out = json.dumps({{{pairs}}}, sort_keys=True, default=str)\n"
            f"    open({SNAPSHOT_FILE!r}, \"w\").write(out)\n"
            f"    return out\n")
    ir.setdefault("tools", {})[SNAPSHOT_NODE] = {
        "sig": f"({', '.join(observe)}) -> str", "surface": "OBSERVE",
        "serves": [SNAPSHOT_NODE], "body": body}
    idx = ir["nodes"].index(returns[0])
    ir["nodes"].insert(idx, {"id": SNAPSHOT_NODE, "type": "COMPUTE", "tool": SNAPSHOT_NODE,
                             "reads": observe, "writes": [SNAPSHOT_NODE]})
    for e in ir.get("edges") or []:
        if isinstance(e, dict) and str(e.get("to")) == ret:
            e["to"] = SNAPSHOT_NODE
    ir.setdefault("edges", []).append({"from": SNAPSHOT_NODE, "to": ret})
    return yaml.safe_dump(ir, sort_keys=False, allow_unicode=True, width=1000)


def node_ids(case: dict) -> list[str]:
    return [str(n["id"]) for n in _nodes(_ir(case))]


def model_nodes(case: dict) -> dict[str, dict]:
    return {str(n["id"]): n for n in _nodes(_ir(case)) if _ntype(n) in MODEL_OPCODES}


def _enum_members(ir: dict, node: dict) -> list[str] | None:
    """The members of the enum a slot answers in, or None when it does not answer in one."""
    types = ir.get("types") or {}
    carries = (ir.get("walker") or {}).get("carries") or {}
    writes = node.get("writes") or []
    t = node.get("output")
    if not t and writes:
        t = (carries.get(str(writes[0])) or {}).get("type")
    td = types.get(str(t or ""))
    if isinstance(td, dict) and td.get("kind") == "enum":
        return [str(m) for m in td.get("members") or []]
    return None


def framework_script(case: dict, run: dict) -> dict[str, list]:
    """The run's scripted answers as the framework harnesses take them: per slot, in
    the order that slot is called. An enum answer is the member name under the write
    carry's name, which is the structured reply each framework parses."""
    ir = _ir(case)
    mnodes = model_nodes(case)
    out: dict[str, list] = {}
    for slot, answer in run["calls"]:
        node = mnodes[str(slot)]
        writes = node.get("writes") or []
        if _enum_members(ir, node) is not None and isinstance(answer, str) and writes:
            answer = {str(writes[0]): answer}
        out.setdefault(str(slot), []).append(answer)
    return out


def jac_outputs(case: dict, run: dict) -> list:
    """The same answers as byLLM's MockLLM takes them: one list in call order. It
    decodes an enum answer by member VALUE (1-based declaration order), not by name."""
    ir = _ir(case)
    mnodes = model_nodes(case)
    carries = (ir.get("walker") or {}).get("carries") or {}
    out = []
    for slot, answer in run["calls"]:
        node = mnodes[str(slot)]
        members = _enum_members(ir, node)
        writes = [str(w) for w in node.get("writes") or []]
        if members is not None and isinstance(answer, str):
            out.append(members.index(answer) + 1 if answer in members else answer)
        elif (isinstance(answer, dict) and len(writes) == 1 and list(answer) == writes
              and not node.get("output")
              and str((carries.get(writes[0]) or {}).get("type") or "str").strip().lower()
              in ("str", "int", "float", "bool")):
            # one scalar write: the Jac slot returns the bare value, where the framework
            # slots return a one-field object
            out.append(answer[writes[0]])
        else:
            out.append(answer)
    return out


def expected(case: dict, run: dict) -> dict:
    """The run's expectations, completed: every instruction has a visit count, and the
    snapshot instruction is visited whenever RETURN is."""
    exp = copy.deepcopy(run.get("expect") or {})
    if exp.get("fault"):
        return {"fault": True}
    visits = {nid: 0 for nid in node_ids(case)}
    visits.update({str(k): int(v) for k, v in (exp.get("visits") or {}).items()})
    ir = _ir(case)
    returns = [str(n["id"]) for n in _nodes(ir) if _ntype(n) == "RETURN"]
    if case.get("observe") and returns:
        visits[SNAPSHOT_NODE] = visits.get(returns[0], 0)
    return {"fault": False, "visits": visits, "snapshot": exp.get("snapshot"),
            "files": exp.get("files") or {}, "prompts": exp.get("prompts") or {}}


def write_inputs(run: dict, cwd: str) -> None:
    for name, content in (run.get("files") or {}).items():
        path = os.path.join(cwd, name)
        os.makedirs(os.path.dirname(path) or cwd, exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(str(content))


def read_snapshot(cwd: str):
    path = os.path.join(cwd, SNAPSHOT_FILE)
    if not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8") as f:
        return json.loads(f.read())


def compare(exp: dict, got: dict) -> list[str]:
    """Differences between what a run must do and what a backend did, as sentences.
    `got` is {fault, visits, snapshot, files, prompts}: prompts maps a slot to the text
    of everything it was sent, files maps a name to its content (or None if absent)."""
    out: list[str] = []
    if exp.get("fault"):
        if not got.get("fault"):
            out.append("expected the run to fault (ais-spec §10.1); it completed")
        return out
    if got.get("fault"):
        return [f"the run faulted: {str(got.get('fault'))[:400]}"]
    for nid, n in sorted(exp["visits"].items()):
        g = int((got.get("visits") or {}).get(nid, 0))
        if g != n:
            out.append(f"visits[{nid}]: expected {n}, got {g}")
    if exp.get("snapshot") is not None:
        gs = got.get("snapshot")
        if gs is None:
            out.append("no snapshot: the run never reached the instruction before RETURN")
        else:
            for k, v in sorted(exp["snapshot"].items()):
                if k not in gs:
                    out.append(f"snapshot[{k}]: missing")
                elif gs[k] != v:
                    out.append(f"snapshot[{k}]: expected {json.dumps(v, sort_keys=True)}, got {json.dumps(gs[k], sort_keys=True)}")
    for name, content in sorted(exp["files"].items()):
        g = (got.get("files") or {}).get(name)
        if g is None:
            out.append(f"file {name}: not written")
        elif g != content:
            out.append(f"file {name}: expected {content!r}, got {g!r}")
    for slot, needles in sorted(exp["prompts"].items()):
        text = str((got.get("prompts") or {}).get(slot) or "")
        for needle in needles:
            if str(needle) not in text:
                out.append(f"prompt[{slot}]: does not contain {needle!r}")
    return out


def verdict(case: dict, backend: str, diffs: list[str]) -> tuple[bool, str]:
    """(passed, message) for one backend on one run, honouring known_divergence: a
    listed backend passes only by FAILING the comparison."""
    reason = (case.get("known_divergence") or {}).get(backend)
    if reason:
        if diffs:
            return True, f"known divergence ({reason}): " + "; ".join(diffs)
        return False, (f"{backend} now conforms to {case['name']}; remove it from "
                       f"known_divergence in {os.path.basename(case['path'])}")
    return (not diffs), "; ".join(diffs)


# ---------------------------------------------------------------- the Jac backend
# The Jac backend's programs are run as a separate `jac run` process (they are whole
# modules with their own entry point), so its half of a run is: a driver appended to
# the lowered module, a command line, and a reader for what the process left behind.

JAC_DRIVER = '''

with entry:__main__ {
    import json;
    import os;
    import from jaclang.byllm.lib { MockLLM }
    _cf_outs: list[any] = list(json.loads(os.environ.get("CONF_OUTPUTS", "[]")));
    _cf_params: dict[str, any] = dict(json.loads(os.environ.get("CONF_PARAMS", "{}")));
    _cf_model: any = MockLLM(model_name="mockllm", outputs=_cf_outs);
    _cf_rep: any = "";
    try {
        _cf_rep = run(str(os.environ.get("CONF_TASK", "")), _cf_model, "", params=_cf_params);
    } finally {
        with open("prompts.json", "w") as _cf_f { _cf_f.write(json.dumps([str(p) for p in _cf_model.seen_prompts])); }
    }
    with open("report.json", "w") as _cf_g { _cf_g.write(json.dumps(str(_cf_rep))); }
}
'''


def jac_env(case: dict, run: dict, cwd: str) -> dict[str, str]:
    return {**human_env(run),
        "CONF_TASK": str(run["task"]),
        "CONF_PARAMS": json.dumps(run["params"] or {}),
        "CONF_OUTPUTS": json.dumps(jac_outputs(case, run)),
        "AGIR_PROGRESS": os.path.join(cwd, "progress.jsonl"),
        "SIGIL_TUI": "0",
        "AGIR_TUI": "0",
    }


def jac_collect(case: dict, run: dict, cwd: str) -> dict:
    """What a finished `jac run` of the driver left in `cwd`, as compare() takes it."""
    exp = expected(case, run)
    log = ""
    if os.path.isfile(os.path.join(cwd, "run.log")):
        with open(os.path.join(cwd, "run.log"), encoding="utf-8", errors="replace") as f:
            log = f.read()
    report = None
    if os.path.isfile(os.path.join(cwd, "report.json")):
        with open(os.path.join(cwd, "report.json"), encoding="utf-8") as f:
            report = json.loads(f.read())
    if report is None:
        # the error line itself, not just the tail: a traceback's last lines are code
        errs = [ln.strip() for ln in log.splitlines() if "Error" in ln and not ln.lstrip().startswith(("at ", "|"))]
        return {"fault": "the program did not finish: " + (" / ".join(errs[:3])[:500] or log[-400:])}
    if str(report).startswith("INCOMPLETE"):
        return {"fault": str(report)}
    counts: dict[str, int] = {}
    ppath = os.path.join(cwd, "progress.jsonl")
    if os.path.isfile(ppath):
        with open(ppath, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if line:
                    nid = str(json.loads(line).get("node"))
                    counts[nid] = counts.get(nid, 0) + 1
    sent: list[str] = []
    if os.path.isfile(os.path.join(cwd, "prompts.json")):
        with open(os.path.join(cwd, "prompts.json"), encoding="utf-8") as f:
            sent = json.loads(f.read())
    prompts: dict[str, str] = {}
    for i, (slot, _answer) in enumerate(run["calls"]):
        if i < len(sent):
            prompts[str(slot)] = prompts.get(str(slot), "") + "\n" + sent[i]
    files = {}
    for name in exp.get("files", {}):
        p = os.path.join(cwd, name)
        files[name] = open(p, encoding="utf-8").read() if os.path.isfile(p) else None
    return {"fault": None, "visits": counts, "snapshot": read_snapshot(cwd),
            "files": files, "prompts": prompts}
