"""Sigil as an MCP server — every compiled skill becomes a Claude Code tool.

The mirror of `sigil_mcp.jac`. That module *consumes* MCP servers so the compiler
can bind their tools into the skills it builds; this one *serves*, so the skills
it built become tools in someone else's harness:

    claude mcp add sigil -- sigil-agent mcp-serve

Claude Code then sees one tool per compiled skill, named by its signature and
described by its intent. The description is the trigger — the same mechanism a
subagent uses — so Claude reaches for `csv-clean` when a task looks like a
csv-clean task, and the compiled harness (not the model) guarantees the steps.
Two extra tools cover the rest of the loop: `sigil_solve` routes a task the
agent's own way (compiling a new skill on a miss), and `sigil_library` lists
what exists.

Wire protocol is JSON-RPC 2.0 over stdio, hand-rolled here rather than pulled
from the MCP SDK: it is ~100 lines, it adds no dependency to a project that
deliberately keeps them few, and — the deciding reason — it lets us own stdout.
An MCP server's stdout carries the protocol and NOTHING else, while Sigil's run
path legitimately prints progress. So the real stdout is dup'd for the protocol
and `sys.stdout` is repointed at stderr before any skill runs.

Pure Python-runtime work (fd surgery, a dispatch loop), so the body is Python,
in sigil_mcp_serve_py.py; `serve_stdio` is imported here and src/main.jac passes
Sigil's own callables into it.
"""

import from .sigil_mcp_serve_py { serve_stdio, PROTOCOL_VERSION, _tool_name, _dispatch }
