"""The OpenAI Agents SDK target: AG-IR -> Agents + the workflow as plain Python.

The Agents SDK (the code half of OpenAI's AgentKit) has no graph primitive:
orchestration is ordinary Python around `Runner.run`, which is also the shape
AgentKit's Agent Builder exports. So this target emits:

    carry file            a plain dict `st`
    SU instruction        an `Agent` whose `output_type` IS the slot signature
                          (an enum -> Literal, a declared object -> pydantic model);
                          a single-text GENERATE is an Agent with no output_type
    DELEGATE              an Agent with `function_tool`s and an output_type
    instruction           an async step function `n_<id>(st) -> [successor ids]`
    transition            sigil_decide() in code, returned as the successor
    fan-out / AND-join    asyncio.gather over the branches, each driven up to the join,
                          which then runs once
    run                   `run_workflow(task)`, inside one SDK trace

Analysis and shared emitters live in agir_lower.py.
"""

from __future__ import annotations

import os
import sys

try:
    from .agir_lower import AgirLowering, _pystr, main
except ImportError:          # standalone (`python openai_agents_lower.py`): import the sibling
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from agir_lower import AgirLowering, _pystr, main


class OpenAIAgentsLowering(AgirLowering):
    TARGET = "openai-agents"
    FRAMEWORK = "OpenAI Agents SDK"
    ADAPTER = "openai_agents_runtime.py.txt"
    INSTALL = "pip install openai-agents         # + 'openai-agents[litellm]' for non-OpenAI models"
    RUN_HINTS = ["from <package>.agent import run_workflow; await run_workflow(task)"]
    DEFAULT_MODEL = "gpt-5.4-nano; gemini-*, claude-* or any provider/model name runs via LiteLLM"
    SHAPE = ("one Agent per semantic slot and one async step function per AG-IR instruction; the "
             "control flow between them is generated Python, not an LLM handoff.")
    EXPORTS = ["run_workflow", "STEPS"]

    def _agent(self, p: dict) -> list[str]:
        name = p["agent"][len("agent_"):] if p["kind"] == "slot" else p["agent"]
        out = [f"{p['agent']} = Agent(", f"    name={name!r},",
               f"    instructions={_pystr(p['instr'])},", "    model=sigil_model(),"]
        if p.get("cls"):
            out.append(f"    output_type={p['cls']},")
        if p.get("tools"):
            out.append(f"    tools=[{', '.join('function_tool(' + t + ')' for t in p['tools'])}],")
        return out + [")", ""]

    def _join_of(self) -> dict[str, str]:
        """For each node that fans out (several successors at once), the AND-join its
        branches converge on: the nearest join whose predecessors it reaches."""
        out: dict[str, str] = {}
        for p in self.plans:
            succ = self.successors(p["id"])
            if len(succ) < 2 and not (p["routes"] and sum(1 for _, g in p["routes"] if g is None) > 1):
                continue
            seen, order, frontier = {p["id"]}, [], list(succ)
            while frontier:
                x = frontier.pop(0)
                if x in seen:
                    continue
                seen.add(x)
                order.append(x)
                frontier += [e["to"] for e in self._out(x) if (x, e["to"]) not in self.back]
            for x in order:
                if x in self.joins and all(pr in seen for pr in self.joins[x]):
                    out[p["id"]] = x
                    break
        return out

    def emit(self) -> str:
        self.prepare()
        agents = self.slot_schema_lines()
        steps: list[str] = []
        for p in self.plans:
            if p["kind"] in ("slot", "workers"):
                agents += self._agent(p)
            body = [f"_v = sigil_visit(st, {p['id']!r}, {(p['op'] + ' · ' + p['unit'])!r})"]
            if p["kind"] == "slot":
                body.append(f"await sigil_slot(st, {p['id']!r}, {p['agent']}, {p['reads']!r}, {p['writes']!r}, {p['opcode']!r})")
            elif p["kind"] == "workers":
                body.append(f"await sigil_parallel(st, {p['id']!r}, {p['agent']}, list({p['items']} or []), {p['writes']!r})")
            elif p["kind"] == "return":
                body += [f"sigil_report(st, {p['reads']!r})", "return []"]
            else:
                body += [c for c in p["code"] if not c.startswith("pass")]
            if p["kind"] != "return":
                body.append("return sigil_targets(" + self.route_call(p) + ")" if p["routes"]
                            else f"return {self.successors(p['id'])!r}")
            steps.append(f"async def {p['fn']}(st):")
            steps.append(f"    {p['headline']!r}")
            steps += ["    " + b for b in body] + ["", ""]
        control = ["STEPS = {"] + [f"    {p['id']!r}: {p['fn']}," for p in self.plans] + ["}"]
        control.append(f"JOIN_OF = {self._join_of()!r}   # fan-out -> the AND-join its branches rejoin at")
        control.append(f"SIGIL_ENTRY = {self.entry!r}")
        control.append(f"SIGIL_WORKFLOW_NAME = {self.wname!r}")
        control += ["", "", "async def run_workflow(task: str, params: dict | None = None) -> dict | None:",
                    '    """Run the workflow once and return its report (the produced carries)."""',
                    "    report, _st = await sigil_run(task, params)",
                    "    return report"]
        return self.assemble(agents, [
            ("INSTRUCTIONS (one step function per AG-IR instruction; each returns its successors)", steps),
            ("CONTROL (the AG-IR edges, as code)", control),
        ], ['if __name__ == "__main__":\n    sys.exit(sigil_main())'])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:] + ([] if "--target" in sys.argv else ["--target", "openai-agents"])))
