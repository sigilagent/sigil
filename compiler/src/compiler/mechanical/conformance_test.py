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

import pytest

_HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, _HERE)
sys.path.insert(0, os.path.join(_HERE, "..", "conformance"))

import conformance  # noqa: E402
from targets_test import HARNESSES, lower, visits  # noqa: E402


@pytest.fixture(params=HARNESSES, ids=lambda h: h.target)
def h(request):
    if not request.param.available():
        pytest.skip(f"{request.param.module} is not installed")
    return request.param


@pytest.mark.parametrize("case_name,run_id", conformance.run_ids(),
                         ids=[f"{c}/{r}" for c, r in conformance.run_ids()])
def test_conformance(h, case_name, run_id, tmp_path, monkeypatch):
    case, run = conformance.find(case_name, run_id)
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
    got: dict = {}
    try:
        _report, st = h.run(mod, run["task"], dict(run["params"]) or None)
    except BaseException as e:  # a fault is an exception here; SystemExit included
        got = {"fault": f"{type(e).__name__}: {e}"}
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
    passed, msg = conformance.verdict(case, h.target, conformance.compare(exp, got))
    if passed and msg:
        pytest.xfail(msg)
    assert passed, msg
