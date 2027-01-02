"""Agent-framework targets — `sigil lower <file.agir> --target adk|openai-agents|maf`.

Mechanical back-ends beside compiler.jac. Where compiler.jac lowers an AG-IR onto a
Jac/OSP walker, these lower the same document onto the agent frameworks teams
already run:

    adk             Google ADK 2.x Workflow       (adk run / adk web / Agent Engine)
    openai-agents   OpenAI Agents SDK             (AgentKit's code half)
    maf             Microsoft Agent Framework     (WorkflowBuilder graph, DevUI)

Each emitted program needs its framework and nothing of Sigil; in every one a model
only fills typed slots and every transition is a guard evaluated in code.

The lowerings themselves are the Python modules beside this file (agir_lower.py and
one module per target): the targets are Python, and keeping the generators in Python
lets them be tested against the real frameworks with no jac toolchain in the loop.
This module is the seam to the rest of Sigil — it reads the document with the SAME
reader the Jac back-end and the Observatory use (`load_agir`, which also
canonicalizes legacy AIS forms), and hands the lowering the standard tool library so
a builtin-named tool with no body gets its body here exactly as on the Jac target.
"""

import os;
import from jaclang.comptime { embed }

glob RUNTIMES: dict[str, str] = {
    "agir_core_runtime.py.txt": embed("assets/agir_core_runtime.py.txt").decode("utf-8"),
    "adk_runtime.py.txt": embed("assets/adk_runtime.py.txt").decode("utf-8"),
    "maf_runtime.py.txt": embed("assets/maf_runtime.py.txt").decode("utf-8"),
    "openai_agents_runtime.py.txt": embed("assets/openai_agents_runtime.py.txt").decode("utf-8")
};

def _share_builtins;

def target_names -> list[str];

def is_framework_target(target: str) -> bool;

def transpile_to(target: str, ir_text: str, name: str = "") -> dict[str, any];

def eject_to(target: str, ir_text: str, name: str, out_dir: str) -> dict[str, any];
