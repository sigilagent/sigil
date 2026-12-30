"""The Microsoft Agent Framework target: AG-IR -> a WorkflowBuilder graph.

    carry file            workflow shared state (ctx.get_state / ctx.set_state)
    instruction           an `@executor`; it sends one SigilToken naming the routes it took
    SU instruction        an `Agent` with `response_format` = the slot signature, run
                          from inside the executor (the executor owns the envelope)
    DELEGATE              the same Agent with the autonomy tools
    transition            sigil_decide() in code; each outgoing edge carries
                          `condition=sigil_when("<src>-><dst>")` over the token
    AND-join              `add_fan_in_edges` — the target runs once all branches arrive,
                          and re-arms on the next pass of a loop
    output                RETURN yields the report as the workflow output

The emitted package exports `workflow` (what `agent_framework.devui.serve(entities=[...])`
and hosting take). Analysis and shared emitters live in agir_lower.py.
"""

from __future__ import annotations

import os
import sys

try:
    from .agir_lower import AgirLowering, _pystr, main
except ImportError:          # standalone (`python maf_lower.py`): import the sibling
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from agir_lower import AgirLowering, _pystr, main


class MafLowering(AgirLowering):
    TARGET = "maf"
    FRAMEWORK = "Microsoft Agent Framework workflow"
    ADAPTER = "maf_runtime.py.txt"
    INSTALL = "pip install agent-framework      # (agent-framework-gemini for Gemini models)"
    RUN_HINTS = ["from agent_framework.devui import serve; serve(entities=[workflow])"]
    DEFAULT_MODEL = "gpt-5.4-nano; gemini-* runs on the Gemini client"
    SHAPE = ("one workflow executor per AG-IR instruction, wired by the AG-IR's edges; routes are edge "
             "conditions over the token each executor sends, and joins are fan-in edge groups.")
    EXPORTS = ["workflow"]

    def _agent(self, p: dict) -> list[str]:
        name = p["agent"][len("agent_"):] if p["kind"] == "slot" else p["agent"]
        args = [f"{name!r}", _pystr(p["instr"])]
        if p.get("cls"):
            args.append(f"response_format={p['cls']}")
        if p.get("tools"):
            args.append(f"tools=[{', '.join(p['tools'])}]")
        return [f"{p['agent']} = sigil_agent(" + ", ".join(args) + ")", ""]

    def emit(self) -> str:
        self.prepare()
        agents = self.slot_schema_lines()
        fns: list[str] = []
        for p in self.plans:
            if p["kind"] in ("slot", "workers"):
                agents += self._agent(p)
            body = ["st = SigilState(ctx)", f"_v = sigil_visit(st, {p['id']!r}, {(p['op'] + ' · ' + p['unit'])!r})"]
            ctx_t = "WorkflowContext[SigilToken]"
            if p["kind"] == "slot":
                body.append(f"await sigil_slot(st, {p['id']!r}, {p['agent']}, {p['reads']!r}, {p['writes']!r}, {p['opcode']!r})")
            elif p["kind"] == "workers":
                body.append(f"await sigil_parallel(st, {p['id']!r}, {p['agent']}, list({p['items']} or []), {p['writes']!r})")
            elif p["kind"] == "return":
                ctx_t = "WorkflowContext[SigilToken, dict]"
                body += [f"_report = sigil_report(st, {p['reads']!r})",
                         "_SIGIL_LAST.update(st.snapshot())",
                         "await ctx.yield_output(_report)"]
            else:
                body += [c for c in p["code"] if not c.startswith("pass")]
            if p["kind"] != "return":
                routes = ("sigil_routes(" + self.route_call(p) + ")") if p["routes"] else "[]"
                body.append(f"await ctx.send_message(SigilToken({p['id']!r}, {routes}))")
            fns.append(f"@executor(id={p['id']!r})")
            fns.append(f"async def {p['fn']}(msg: SigilToken | list[SigilToken], ctx: {ctx_t}) -> None:")
            fns.append(f"    {p['headline']!r}")
            fns += ["    " + b for b in body] + ["", ""]
        seed = ["@executor(id='sigil_seed')",
                "async def sigil_seed_executor(msg: str | dict, ctx: WorkflowContext[SigilToken]) -> None:",
                "    'Seed the carry file from the invocation (§7.5): a task string, or {task, params}.'",
                "    st = SigilState(ctx)",
                "    task, params = (msg, {}) if isinstance(msg, str) else (str(msg.get('task') or ''), msg.get('params') or {})",
                "    for _k, _val in params.items():",
                "        st[_k] = _val",
                "    st['task'] = task",
                "    sigil_seed(st)",
                "    await ctx.send_message(SigilToken('sigil_seed'))", "", ""]
        return self.assemble(agents, [
            ("INSTRUCTIONS (one executor per AG-IR instruction)", seed + fns + self._merge_executors()),
            ("CONTROL (the AG-IR edges)", self._builder()),
        ], ['if __name__ == "__main__":\n    sys.exit(sigil_main(workflow))'])

    def _builder(self) -> list[str]:
        out = ["_builder = WorkflowBuilder(",
               f"    name={self.wname!r},",
               "    start_executor=sigil_seed_executor,",
               "    max_iterations=int(os.environ.get('SIGIL_STEP_BUDGET', '256') or 256) + 8,",
               ")",
               f"_builder.add_edge(sigil_seed_executor, n_{self.plans[0]['fn'][2:]})"]
        fanin_done: set = set()
        for e in self.edges:
            f, t = e["from"], e["to"]
            if f not in self.reach or t not in self.reach:
                continue
            cond = f", condition=sigil_when({self._label(f, t)!r})" if self._routing(f) else ""
            if (f, t) in self.merge_of and (f, t) not in self.back:
                out.append(f"_builder.add_edge(n_{self._pid(f)}, {self._pid(self.merge_of[(f, t)])}{cond})")
                continue
            if t in self.joins and f in self.joins[t] and (f, t) not in self.back:
                if t not in fanin_done:
                    fanin_done.add(t)
                    srcs = ", ".join(self._src(x) for x in self.joins[t])
                    out.append(f"_builder.add_fan_in_edges([{srcs}], n_{self._pid(t)})   # AND-join")
                continue
            out.append(f"_builder.add_edge(n_{self._pid(f)}, n_{self._pid(t)}{cond})")
        for t, srcs in self.joins.items():
            if t not in fanin_done:
                fanin_done.add(t)
                out.append(f"_builder.add_fan_in_edges([{', '.join(self._src(x) for x in srcs)}], n_{self._pid(t)})   # AND-join")
        out.append("workflow = _builder.build()")
        return out

    def _pid(self, nid: str) -> str:
        if nid in self.merges:
            return "m_" + nid   # sigil_merge__<join pyid>__<n>: already an identifier
        return next(p["fn"][2:] for p in self.plans if p["id"] == nid)

    def _src(self, x: str) -> str:
        """A fan-in source: an instruction's executor, or a synthetic OR-merge."""
        return self._pid(x) if x in self.merges else "n_" + self._pid(x)

    def _merge_executors(self) -> list[str]:
        out: list[str] = []
        for m, md in self.merges.items():
            out += [f"@executor(id={m!r})",
                    f"async def {self._pid(m)}(msg: SigilToken | list[SigilToken], ctx: WorkflowContext[SigilToken]) -> None:",
                    f"    {('one arrival at ' + md['join'] + ' from whichever of ' + ', '.join(md['preds']) + ' ran')!r}",
                    f"    await ctx.send_message(SigilToken({m!r}))", "", ""]
        return out


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:] + ([] if "--target" in sys.argv else ["--target", "maf"])))
