"""Inline Python in a generated agent, in the form jac >= 0.40 accepts.

A lowered agent is one file of Jac with Python in it: the tool bodies, run verbatim
(the faithful "run the skill's own snippet" choice), and the runtime helpers. Until
jac 0.40 that Python sat in `::py::` blocks. jac 0.40 removed inline Python from the
language, and its stated replacement, a separate `.py` module, would break the
promise that `sigil lower --target jac` hands you ONE runnable file.

So the emitters keep writing `::py::` blocks, and this pass, run last, rewrites each
block into three things:

    glob _PY_<hash>: str = r'''<the block, byte for byte>''';
    with entry { exec(compile(_PY_<hash>, ...), globals()); }
    glob <name>: any = globals()["<name>"];     # one per name the block defines

`exec` into the module's OWN globals is what keeps behaviour identical to the inline
block: Python functions and Jac functions share one namespace, so a runtime helper
that finds a Jac `by llm` slot through `globals()` (`_scoped_author_run` and
`_gen_scoped`) still finds it. The `glob` bindings exist for the type checker, which
jac 0.40 runs on every compile: a name it cannot see declared is an error, and an
agent with one would not start.

The pass is idempotent (text with no blocks comes back unchanged) and safe to run
twice over a growing module: eject appends a second block after LOWER has run, and
naming each source by its content hash keeps the two from colliding.
"""

import ast;
import hashlib;
import re;

glob _FENCE: str = "::py::";

def _defined_names(src: str) -> list[str];

def _py_literal(src: str) -> str;

glob _JAC_KEYWORDS: set[str] = {
    "node",
    "edge",
    "walker",
    "obj",
    "enum",
    "impl",
    "glob",
    "has",
    "can",
    "with",
    "entry",
    "exit",
    "visit",
    "disengage",
    "report",
    "spawn",
    "flow",
    "wait",
    "skip",
    "include",
    "here",
    "visitor",
    "root",
    "sem",
    "by",
    "static",
    "test",
    "lent",
    "region",
    "match",
    "case",
    "switch",
    "default",
    "abs",
    "priv",
    "pub",
    "protect",
};

def _jac_declares(jac: str, name: str) -> bool;

def embedded_py(module_src: str) -> list[str];

def embed_py_blocks(module_src: str) -> str;
