"""The Google ADK target: AG-IR -> one ADK 2.x Workflow module.

    carry file            ctx.state
    DU instruction        a FunctionNode (plain Python; the model cannot skip it)
    SU instruction        an LlmAgent whose output_schema IS the slot signature, invoked
                          from a FunctionNode via ctx.run_node — the node (code) owns the
                          envelope, the model owns only the body
    transition            sigil_decide() in code -> ctx.route -> routed Edges
    mandatory fan-in      JoinNode (waits for every sibling; re-arms per loop pass)

The emitted package (<name>/agent.py defining `root_agent`) is what `adk run`,
`adk web` and Vertex AI Agent Engine load. Analysis and shared emitters live in
agir_lower.py.
"""

from __future__ import annotations

import os
import sys

try:
    from .agir_lower import (
        AgirLowering, BUILTINS, _ident, _pystr, load_toolib_builtins, lower_to, main, parse_agir_file,
        write_package,
    )
except ImportError:          # standalone (`python adk_lower.py`): import the sibling
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from agir_lower import (
        AgirLowering, BUILTINS, _ident, _pystr, load_toolib_builtins, lower_to, main, parse_agir_file,
        write_package,
    )

__all__ = ["AdkLowering", "BUILTINS", "load_toolib_builtins", "lower_ir", "write_adk_package"]


class AdkLowering(AgirLowering):
    TARGET = "adk"
    FRAMEWORK = "Google ADK workflow"
    ADAPTER = "adk_runtime.py.txt"
    INSTALL = "pip install google-adk           # + litellm for non-Gemini models"
    RUN_HINTS = ["adk web <the directory holding this package>"]
    DEFAULT_MODEL = "gemini-3.5-flash-lite; any LiteLLM name works"
    SHAPE = "one ADK workflow node per AG-IR instruction, wired by the AG-IR's edges."
    EXPORTS = ["root_agent"]

    def _agent(self, p: dict) -> list[str]:
        tools = f"\n    tools=[{', '.join(p['tools'])}]," if p.get("tools") else ""
        out = [f"{p['agent']} = LlmAgent(",
               f"    name={(p['agent'][len('agent_'):] if p['kind'] == 'slot' else p['agent'])!r},",
               "    model=sigil_model(),"]
        if p["kind"] == "slot":
            out.append(f"    description={('SIGIL ' + p['opcode'] + ' slot ' + p['id'])!r},")
        out.append(f"    instruction=sigil_static({_pystr(p['instr'])}),")
        if p.get("cls"):
            out.append(f"    output_schema={p['cls']},{tools}")
        elif tools:
            out.append(tools.strip("\n"))
        out += ["    include_contents='none',", ")", ""]
        return out

    def emit(self) -> str:
        self.prepare()
        agents = self.slot_schema_lines()
        fns: list[str] = []
        for p in self.plans:
            if p["kind"] in ("slot", "workers"):
                agents += self._agent(p)
            is_async = p["kind"] in ("slot", "workers")
            body = ["st = ctx.state", f"_v = sigil_visit(st, {p['id']!r}, {(p['op'] + ' · ' + p['unit'])!r})"]
            if p["kind"] == "slot":
                body.append(f"await sigil_slot(ctx, {p['id']!r}, {p['agent']}, {p['reads']!r}, {p['writes']!r}, {p['opcode']!r})")
            elif p["kind"] == "workers":
                body.append(f"await sigil_parallel(ctx, {p['id']!r}, {p['agent']}, list({p['items']} or []), {p['writes']!r})")
            elif p["kind"] == "return":
                body.append(f"return sigil_report(st, {p['reads']!r})")
            else:
                body += p["code"]
            if p["routes"]:
                body.append("ctx.route = " + self.route_call(p))
            fns.append(f"@node(name={p['id']!r}" + (", rerun_on_resume=True" if is_async else "") + ")")
            fns.append(f"{'async ' if is_async else ''}def {p['fn']}(ctx: Context):")
            fns.append(f"    {p['headline']!r}")
            fns += ["    " + b for b in body] + ["", ""]
        seed = ["@node(name='sigil_seed')",
                "def sigil_seed_node(ctx: Context, node_input):",
                "    'Seed the carry file from the invocation (§7.5).'",
                "    sigil_seed(ctx.state, node_input)", "", ""]
        return self.assemble(agents, [
            ("INSTRUCTIONS (one workflow node per AG-IR instruction)", seed + fns),
            ("CONTROL (the AG-IR edges)", self._edges()),
        ], [f"root_agent = Workflow(name={self.wname!r}, edges=EDGES)",
            'if __name__ == "__main__":\n    sys.exit(sigil_main(root_agent))'])

    def _edges(self) -> list[str]:
        jvars = {t: "join_" + self.pyid[t] for t in self.joins}
        mvars = {m: "m_" + m for m in self.merges}
        out = ["EDGES = [", f"    (START, sigil_seed_node, n_{self.pyid[self.entry]}),"]
        for e in self.edges:
            f, t = e["from"], e["to"]
            if f not in self.reach or t not in self.reach:
                continue
            src, dst = "n_" + self.pyid[f], "n_" + self.pyid[t]
            if (f, t) in self.merge_of and (f, t) not in self.back:
                dst = mvars[self.merge_of[(f, t)]]
            elif t in jvars and f in self.joins[t] and (f, t) not in self.back:
                dst = jvars[t]
            if self._routing(f):
                out.append(f"    Edge(from_node={src}, to_node={dst}, route={self._label(f, t)!r}),")
            else:
                out.append(f"    ({src}, {dst}),")
        out += [f"    ({mv}, {jvars[self.merges[m]['join']]})," for m, mv in mvars.items()]
        out += [f"    ({jv}, n_{self.pyid[t]})," for t, jv in jvars.items()] + ["]"]
        head = [f"{jv} = JoinNode(name={('join__' + t)!r})  # mandatory fan-in of {', '.join(self.joins[t])}"
                for t, jv in jvars.items()]
        for m, mv in mvars.items():
            head += [f"@node(name={m!r})", f"def {mv}(ctx: Context):",
                     f"    {('one arrival at ' + self.merges[m]['join'] + ' from whichever of ' + ', '.join(self.merges[m]['preds']) + ' ran')!r}",
                     "    return None", ""]
        return head + ([""] if head else []) + out


def lower_ir(ir: dict, name: str = "") -> dict:
    """Lower a parsed AG-IR to an ADK module. Returns {source, deviations, root}."""
    return lower_to("adk", ir, name)


def write_adk_package(source: str, out_dir: str, package: str) -> str:
    return write_package(source, out_dir, package, AdkLowering.EXPORTS)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:] + ([] if "--target" in sys.argv else ["--target", "adk"])))
