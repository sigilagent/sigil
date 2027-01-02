"""The conformance suite on the agent-framework backends (Google ADK, the OpenAI Agents
SDK, Microsoft Agent Framework).

The cases, and what a case is, live in src/compiler/conformance/. This file only runs
them: lower the case for one target, plug a scripted model into its agents, run it in
a scratch directory, and hand what happened to conformance.compare(). The Jac backend
runs the same cases against the same expectations in the Sigil agent's
agent/src/conformance_tests.jac; `sigil check` passing every case is in
src/sigil_suite.jac.

    pip install google-adk openai-agents agent-framework pyyaml pytest
    cd compiler && pytest src/compiler/mechanical/conformance_test.py

Offline and deterministic. A backend listed under a case's known_divergence shows as
xfail with the reason; if it starts conforming, the case fails until the entry goes.
"""

from __future__ import annotations

import os
import sys
import traceback

import pytest

_HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, _HERE)
sys.path.insert(0, os.path.join(_HERE, "..", "conformance"))

import conformance  # noqa: E402
from targets_test import HARNESSES, lower, visits  # noqa: E402


def is_fault(e: BaseException) -> bool:
    """Whether what the run raised is the program's fault (ais-spec §10.1): the
    runtime's SigilFault, the one exception every framework lowering aborts a run
    with. Anything else (a TypeError in the runtime, the scripted model running out
    of replies) is the backend or this harness breaking. Matched by name: each
    lowered package carries its own copy of the class. ADK and Agent Framework
    report any error that stopped the run as a SigilFault, so a run that expects a
    fault also names it, and compare() checks the message."""
    return any(k.__name__ == "SigilFault" for k in type(e).__mro__)


@pytest.fixture(params=HARNESSES, ids=lambda h: h.target)
def h(request):
    if not request.param.available():
        pytest.skip(f"{request.param.module} is not installed")
    return request.param


def judge(h, case, run, tmp_path, monkeypatch, sabotage=None) -> tuple[bool, str]:
    """(passed, message) for one run of a case on one framework. `sabotage(mod)`, for
    the harness's own tests, breaks the lowered module before it runs."""
    exp = conformance.expected(case, run)
    work = tmp_path / "work"
    work.mkdir()
    monkeypatch.chdir(work)
    conformance.write_inputs(run, str(work))
    monkeypatch.delenv("SIGIL_HUMAN_ANSWERS", raising=False)
    for k, v in conformance.human_env(run).items():
        monkeypatch.setenv(k, v)
    mod, _res = lower(h, conformance.prepare(case), tmp_path / "pkg", case["name"])
    models = h.script(mod, conformance.framework_script(case, run))
    if sabotage:
        sabotage(mod)
    got: dict = {}
    try:
        _report, st = h.run(mod, run["task"], dict(run["params"]) or None)
    except KeyboardInterrupt:
        raise
    except BaseException as e:  # SystemExit included: a run must not exit the process
        if is_fault(e):
            got = {"fault": f"{type(e).__name__}: {e}"}
        else:
            got = {"crash": f"{type(e).__name__}: {e}\n"
                            + "".join(traceback.format_exception(e))[-1500:]}
    else:
        got = {
            "fault": None,
            "visits": {nid: visits(st, nid) for nid in exp.get("visits", {})},
            "snapshot": conformance.read_snapshot(str(work)),
            "files": {name: ((work / name).read_text() if (work / name).is_file() else None)
                      for name in exp.get("files", {})},
            "prompts": {slot: "\n".join(h.seen(m, i) for i in range(h.calls(m)))
                        for slot, m in models.items()},
        }
    return conformance.verdict(case, h.target, conformance.compare(exp, got))


@pytest.mark.parametrize("case_name,run_id", conformance.run_ids(),
                         ids=[f"{c}/{r}" for c, r in conformance.run_ids()])
def test_conformance(h, case_name, run_id, tmp_path, monkeypatch):
    case, run = conformance.find(case_name, run_id)
    passed, msg = judge(h, case, run, tmp_path, monkeypatch)
    if passed and msg:
        pytest.xfail(msg)
    assert passed, msg


# ------------------------------------------------------------ the harness itself
# A run that expects a fault must not pass on any failure at all, and a known
# divergence must not pass on a crash. Each test below breaks something a case
# relies on and requires the harness to fail the run.

def _boom(*_a, **_k):
    raise TypeError("sabotaged: the route decision crashed")


def test_harness_a_backend_crash_is_not_the_expected_fault(h, tmp_path, monkeypatch):
    """faults/route_dead_end expects the dead-end fault. With the backend's route
    decision made to crash, the run still ends in an exception, and must fail."""
    case, run = conformance.find("faults", "route_dead_end")
    passed, msg = judge(h, case, run, tmp_path, monkeypatch,
                        sabotage=lambda mod: monkeypatch.setattr(mod, "sigil_decide", _boom))
    assert not passed, msg
    assert "sabotaged" in msg, msg


def test_harness_a_known_divergence_does_not_cover_a_crash(h, tmp_path, monkeypatch):
    """The same crash, on a run whose case lists this backend as known to diverge:
    a divergence is a different result, never a crash."""
    case, run = conformance.find("faults", "a_guard_holds")
    case = {**case, "known_divergence": {h.target: "harness test"}}
    passed, msg = judge(h, case, run, tmp_path, monkeypatch,
                        sabotage=lambda mod: monkeypatch.setattr(mod, "sigil_decide", _boom))
    assert not passed, msg


def test_harness_a_case_must_name_its_fault():
    with pytest.raises(ValueError, match="names the fault"):
        conformance.read_case({"agir": "", "runs": [{"id": "r", "expect": {"fault": True}}]},
                              "harness_case.yaml")


def test_harness_judges_faults_and_divergences():
    exp = {"fault": "route dead-end"}
    assert conformance.compare(exp, {"fault": "SigilFault: route dead-end at 'route'"}) == []
    assert conformance.compare(exp, {"fault": "SigilFault: scripted model ran out of replies"})
    assert conformance.compare(exp, {"crash": "TypeError: x"})
    assert conformance.compare({"fault": False, "visits": {}, "files": {}, "prompts": {}},
                               {"crash": "TypeError: x"})
    case = {"name": "c", "path": "c.yaml", "known_divergence": {
        "a": "differs", "b": {"reason": "differs", "shows": ["visits[x]"]}}}
    crash = conformance.compare(exp, {"crash": "TypeError: x"})
    assert conformance.verdict(case, "a", crash)[0] is False
    assert conformance.verdict(case, "a", ["visits[y]: expected 1, got 0"])[0] is True
    assert conformance.verdict(case, "b", ["visits[y]: expected 1, got 0"])[0] is False
    assert conformance.verdict(case, "b", ["visits[x]: expected 1, got 0"])[0] is True
    assert conformance.verdict(case, "a", [])[0] is False
