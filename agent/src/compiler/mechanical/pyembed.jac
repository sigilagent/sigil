"""Inline Python in a generated agent, in the form jac >= 0.40 accepts.

A lowered agent is one file of Jac with Python in it: the tool bodies, run verbatim
(the faithful "run the skill's own snippet" choice), and the runtime helpers. Until
jac 0.40 that Python sat in `::py::` blocks. jac 0.40 removed inline Python from the
language, and its stated replacement, a separate `.py` module, would break the
promise that `sigil-agent compile -e` hands you ONE runnable file.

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

# Top-level names a Python source defines: functions, classes, assignments.
def _defined_names(src: str) -> list[str] {
    names: list[str] = [];
    try {
        tree: any = ast.parse(src);
        for n in tree.body {
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) {
                names.append(str(n.name));
            } elif isinstance(n, (ast.Assign, ast.AnnAssign)) {
                targets: list[any] = list(n.targets) if isinstance(n, ast.Assign) else [n.target];
                for t in targets {
                    for x in ast.walk(t) {
                        if isinstance(x, ast.Name) { names.append(str(x.id)); }
                    }
                }
            }
        }
    } except SyntaxError {
        # Emitters stub out a tool body that does not parse, so a whole block that
        # does not parse should not happen. If it does, fall back to the names a
        # line scan finds: the module still type-checks, and the exec raises the
        # real SyntaxError, naming the line, the first time the agent loads.
        for m in re.finditer(r"(?m)^(?:async\s+)?(?:def|class)\s+(\w+)|^(\w+)\s*(?::[^=\n]*)?=(?!=)", src) {
            names.append(str(m.group(1) or m.group(2)));
        }
    }
    return list(dict.fromkeys(names));
}

# The source as a Jac string literal that reads back byte for byte, one source
# line per literal line so the agent file stays readable. A raw triple-quoted
# string is the first choice (regex backslashes stay as written). When the source
# holds both delimiters, as a tool body with ''' beside the runtime's """
# docstrings does, it is a plain ''' string with backslashes doubled and each '
# of a ''' run escaped: still line for line, never one enormous line.
def _py_literal(src: str) -> str {
    body = src if src.endswith("\n") else (src + "\n");
    if "'''" not in body { return "r'''" + body + "'''"; }
    if "\"\"\"" not in body { return "r\"\"\"" + body + "\"\"\""; }
    esc = body.replace("\\", "\\\\").replace("'''", "\\'\\'\\'");
    return "'''" + esc + "'''";
}

# Jac-only keywords. A Python helper may use one as a name, but a bare
# `glob <keyword>: any` does not parse, and generated Jac never refers to a helper
# by an escaped keyword, so such a name is left unbound.
glob _JAC_KEYWORDS: set[str] = {
    "node", "edge", "walker", "obj", "enum", "impl", "glob", "has", "can", "with",
    "entry", "exit", "visit", "disengage", "report", "spawn", "flow", "wait", "skip",
    "include", "here", "visitor", "root", "sem", "by", "static", "test", "lent",
    "region", "match", "case", "switch", "default", "abs", "priv", "pub", "protect"
};

# Names the Jac text itself declares or imports; binding one again would clash.
def _jac_declares(jac: str, name: str) -> bool {
    nm = re.escape(name);
    if re.search(r"\b(?:def|glob|obj|node|walker|edge|enum|class)(?::\w+)?\s+" + nm + r"\b", jac) {
        return True;
    }
    for m in re.finditer(r"import\s+from\s+[\w.]+\s*\{([^}]*)\}", jac) {
        for part in str(m.group(1)).split(",") {
            bits: list[str] = part.strip().split();
            if bits and (bits[len(bits) - 1] == name) { return True; }
        }
    }
    return bool(re.search(r"\bimport\s+" + nm + r"\s*;", jac));
}

# The Python sources embedded in a lowered module, in order: what tests (and
# anything else that used to split on the fence) read the Python half through.
def embedded_py(module_src: str) -> list[str] {
    out: list[str] = [];
    pat = r"^glob (_PY_[0-9a-f]+): str = (.*?);\nwith entry \{ exec\(compile\(\1,";
    for m in re.finditer(pat, str(module_src), re.M | re.S) {
        out.append(str(ast.literal_eval(m.group(2))));
    }
    return out;
}

def embed_py_blocks(module_src: str) -> str {
    lines: list[str] = str(module_src).split("\n");
    spans: list[any] = [];
    start = -1;
    for (i, ln) in enumerate(lines) {
        if ln.strip() == _FENCE {
            if start < 0 { start = i; }
            else { spans.append([start, i]); start = -1; }
        }
    }
    if not spans { return str(module_src); }
    # The Jac half: everything outside the blocks, read for the names it declares.
    inside: set[int] = set();
    for sp in spans { for k in range(int(sp[0]), int(sp[1]) + 1) { inside.add(k); } }
    jac_rest = "\n".join([lines[k] for k in range(len(lines)) if k not in inside]);
    out: list[str] = list(lines);
    for sp in reversed(spans) {
        a = int(sp[0]);
        b = int(sp[1]);
        src = "\n".join(lines[a + 1:b]);
        tag = "_PY_" + hashlib.sha1(src.encode("utf-8")).hexdigest()[:10];
        repl: list[str] = [
            "# Python half (tool bodies verbatim, runtime helpers). jac 0.40 removed inline",
            "# Python, so it runs here, in this module's own namespace, as the inline block did.",
            "glob " + tag + ": str = " + _py_literal(src) + ";",
            "with entry { exec(compile(" + tag + ", __file__ + \"#" + tag + "\", \"exec\"), globals()); }"
        ];
        # Every name the block defines is bound, not only those the Jac half uses
        # now: eject appends Jac (its __main__ shim) after LOWER has already run.
        for nm in _defined_names(src) {
            if nm in _JAC_KEYWORDS { continue; }
            if _jac_declares(jac_rest, nm) { continue; }
            repl.append("glob " + nm + ": any = globals()[\"" + nm + "\"];");
        }
        out[a:b + 1] = repl;
    }
    return "\n".join(out);
}
