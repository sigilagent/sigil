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
import from .agir_lower { lower_to, write_package, BUILTINS as AGIR_BUILTINS, TARGETS, TARGET_ALIASES }
import from .toolib { BUILTINS as TOOLIB_BUILTINS }
import from ...sigil_agir_yaml { load_agir }


def _share_builtins() -> None {
    for k in TOOLIB_BUILTINS {
        AGIR_BUILTINS[k] = TOOLIB_BUILTINS[k];
    }
}


# The framework targets `lower` accepts (canonical names), for help text and errors.
def target_names() -> list[str] {
    return sorted(list(TARGETS));
}


def is_framework_target(target: str) -> bool {
    t = str(target).lower();
    return (t in TARGETS) or (t in TARGET_ALIASES);
}


# AG-IR text -> {source, deviations, root, target, exports}: one Python module.
def transpile_to(target: str, ir_text: str, name: str = "") -> dict[str, any] {
    _share_builtins();
    return lower_to(target, load_agir(ir_text), name);
}


# AG-IR text -> a package on disk: <out_dir>/<root>/agent.py (+ __init__.py exporting
# the target's entry objects). Adds "path" to the result.
def eject_to(target: str, ir_text: str, name: str, out_dir: str) -> dict[str, any] {
    r = transpile_to(target, ir_text, name);
    r["path"] = write_package(str(r["source"]), out_dir if out_dir else os.getcwd(), str(r["root"]),
                              list(r["exports"]));
    return r;
}
