# One source, two programs. This file is the compiler's (compiler/src/compiler/agir_util.py); the
# Sigil agent runs a copy of it (agent/src/compiler/agir_util.py) that CI holds byte for byte to
# this one. Edit this file, then run .github/scripts/sync-agir-lib.sh.
"""Small readers of an AG-IR document, a tool signature and a lowered module.

The compiler's Jac back-end (compiler/mechanical/compiler.jac) is built on them, and
the Sigil agent's compile loop reasons about a document with the same ones: whether
a tool parameter names a path, how a signature reads, which tools of a lowered
module did not parse. None of them lowers anything.
"""

from __future__ import annotations

import ast
import os
import re
import sys
import textwrap
from typing import Any

try:
    from ..sigil_agir_yaml import load_agir
except ImportError:          # imported as a top-level module: src/ is put on the path
    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    from sigil_agir_yaml import load_agir


# Tool params that name a DESTINATION rather than a value — an ACT tool's write
# path. Kept in sync with the `ppar` sniff in the embodiment ladder.
PATH_PARAMS: list[Any] = ["path", "out", "dest", "outfile", "filename", "file",
    "out_path", "output_path", "outpath", "target", "target_path", "dest_path"]

# Exact names were never enough: a skill names its locations in its own domain
# terms — `input_media`/`output_media` (ffmpeg), `image_paths` (object-counter),
# `wav_path`, `script_path`. None matched, so no input carry was minted and the
# artifact shipped _EJ_PARAM_KEYS = [] with the filename mined from the task
# sentence. Match the SHAPE of the name as well as the name, and keep content
# params out of it — binding content to a path param is the misbinding that
# wrote a 0-byte file named after its own contents.
_PATH_SUFFIXES: list[Any] = ["_path", "_paths", "_file", "_files", "_dir",
    "_folder", "_media", "_image", "_images", "_doc", "_workbook"]


def is_path_param(name: Any) -> bool:
    n = str(name or "").lower()
    if not n:
        return False
    if n in CONTENT_PARAMS:
        return False
    if n in PATH_PARAMS:
        return True
    for suf in _PATH_SUFFIXES:
        if n.endswith(suf):
            return True
    if n.startswith("input_") or n.startswith("output_") or n.startswith("dest_"):
        return True
    return False

# Tool params that carry the CONTENT being written. A write tool's content param
# must bind to the node's content carry BY ROLE — the blind positional fallback
# bound reads[0] (the content) to `path` and left `content` None, so every
# compiled deliverable was a 0-byte file named after its own content (caught
# live: algorithmic-art wrote an empty file literally called "Organic Fusion").
CONTENT_PARAMS: list[Any] = ["content", "text", "data", "body", "code",
    "source", "markdown", "html", "payload"]


def _pathish_carry(name: Any) -> bool:
    nl = str(name).lower()
    if nl in ["task"]:
        return False
    for sfx in ["_path", "_file", "_filename", "_dest", "_out", "_target"]:
        if nl.endswith(sfx):
            return True
    return ("path" == nl) or ("filename" == nl)

# Jac/Python reserved words that must not be emitted as bare identifiers.
# `match` and `case` are soft keywords in Python but keywords in Jac: a carry, a
# field or a node named either failed to lower (E0013).
RESERVED: list[Any] = [
    "True", "False", "None", "and", "or", "not", "in", "is", "if", "else",
    "elif", "for", "while", "def", "class", "return", "import", "from", "as",
    "walker", "node", "edge", "obj", "has", "can", "with", "visit", "spawn",
    "report", "root", "global", "nonlocal", "lambda", "del", "try", "except",
    "async", "await", "yield", "pass", "enum", "sem", "here", "self", "visitor",
    "match", "case"
]


def _safe(s: Any) -> str:
    r = str(re.sub(r"[^0-9a-zA-Z_]", "_", str(s)))
    if r and r[0:1].isdigit():
        r = "_" + r
    if r in RESERVED:
        r = r + "_"
    return r


# Sanitize a sig param token to a valid Python identifier (sigs sometimes use
# CLI-ish notation: `[out_prefix]`, `[--cols N]`, `model_id?`).
def _param(nm: Any) -> str:
    r = str(re.sub(r"[^0-9a-zA-Z_]", "_", str(nm))).strip("_")
    if not r:
        return "_arg"
    if r[0:1].isdigit():
        r = "_" + r
    return r


def _parse_sig(sig: Any) -> list[Any]:
    if not sig:
        return [[], "any"]
    m: Any = re.match(r"\s*\((.*?)\)\s*(->\s*(.*))?$", str(sig).strip())
    if not m:
        return [[], "any"]
    params_raw = str(m.group(1)).strip()
    ret = str(m.group(3) or "any").strip()
    params: list = []
    if params_raw:
        for p in params_raw.split(","):
            raw = p.split("=")[0].split(":")[0].strip()  # drop default + type ann
            nm = _param(raw)
            if nm and (nm not in params):
                params.append(nm)
    return [params, ret]


# RECORD SLOTS. A model slot whose untyped `list` carry holds RECORDS ("Each
# record has story_id, title, url, publication_timestamp, source_limitations")
# has no element type to give byLLM, and both fallbacks are broken by
# construction: `list[str]` hands every consumer strings to `.get()` on, and
# the multi-write object typed the field `str`, so the walker's `list(...)` of
# the model's JSON reply split it into characters (hackernews_chat_summary's
# parse_entries -> prioritize: "'str' object has no attribute 'get'", every
# run, caught live). A generated obj with one field per named key is what
# byLLM fills reliably (measured 4/4, vs 0/4 for list[dict[str, str]]).
# Field names come only from an explicit list in the prose: `{a, b, c}` or
# "each record/item/entry ... has a, b and c". Anything vaguer yields no fields
# and the slot keeps the list[str] + _record_items fallback.
def _record_fields(text: Any) -> list[str]:
    t = re.sub(r"\s+", " ", str(text or ""))
    ident = r"[A-Za-z_][A-Za-z0-9_]*"
    cands: list[str] = []
    mb: Any = re.search(r"\{\s*(" + ident + r"(?:\s*,\s*" + ident + r")+)\s*\}", t)
    if mb:
        cands.append(str(mb.group(1)))
    for m2 in re.finditer(r"\b(?:each|every)\s+(?:[A-Za-z-]+\s+){0,2}?(?:record|item|entry|object|row|element|result)s?\s+(?:has|have|contains|includes|carries|holds|with)\s*:?\s*([^.;]+)", t, re.I):
        cands.append(str(m2.group(1)))
    for c in cands:
        toks: list[str] = [str(x).strip().strip("`'\"").strip() for x in re.split(r",|\band\b|\bor\b", c)]
        toks = [x for x in toks if x]
        if (len(toks) < 2) or (len(toks) > 24) or (len(set(toks)) != len(toks)):
            continue
        # every token must be a bare identifier the module can declare as-is: a
        # renamed field (`type` -> `type_`) would break the consumer's .get("type")
        if all([(re.fullmatch(ident, x) is not None) and (_safe(x) == x) for x in toks]):
            return toks
    return []


# ---------------------------------------------------------------------------
# IR loading
# ---------------------------------------------------------------------------
def _load_ir(text: str) -> Any:
    # Delegates to the shared AG-IR reader — the Observatory parses the same
    # documents to draw them, and a viewer that disagreed with the compiler about
    # what parses would render a graph the compiler never built.
    return load_agir(text)


# A tool body in the IR is the verbatim snippet, but NOT always Python — some are
# shell commands (pandoc/soffice/qpdf), CSS, or JSON templates. Emitting those as a
# Python function body breaks compilation. Detect + lower them so the agent loads.
def _py_ok(code: str) -> bool:
    import ast
    try:
        ast.parse("def _f():\n" + textwrap.indent(code, "    "))
        return True
    except Exception:
        return False


# Tools whose Python body did not parse, as gate diagnostics. Such a tool lowers
# to a stub that raises SyntaxError, which is itself valid Python: `jac check`
# passes, the compile reports FAITHFUL, and the skill dies the first time the
# walker reaches the tool (hackernews_chat_summary v4: `from datetime import
# datetime import datetime, timezone` in order_records, caught live). A gate
# that reads this list fails the compile instead, with the line to fix.
def unparseable_tools(osp: str) -> list[str]:
    out: list[str] = []
    cur = ""
    for ln in str(osp).splitlines():
        m: Any = re.match(r"def _?([A-Za-z0-9_]+?)__impl\(", ln)
        if m:
            cur = str(m.group(1))
            continue
        if "sigil: tool body failed to parse as Python" in ln:
            detail = ""
            md: Any = re.search(r"failed to parse as Python \((.*?)\); the compiler refused", ln)
            if md:
                detail = " (" + str(md.group(1)) + ")"
            out.append("tool '" + (cur if cur else "?") + "': body is not valid Python" + detail
                       + " — rewrite that tool's `body:` so it parses")
    return out


# The Python sources embedded in a lowered module, in order (the compiler's
# pyembed pass turns each `::py::` block into one): how tests read a module's
# Python half.
def embedded_py(module_src: str) -> list[str]:
    out: list[str] = []
    pat = r"^glob (_PY_[0-9a-f]+): str = (.*?);\nwith entry \{ exec\(compile\(\1,"
    for m in re.finditer(pat, str(module_src), re.M | re.S):
        out.append(str(ast.literal_eval(m.group(2))))
    return out


# The name sigil files an AG-IR under: its frontmatter `name`, or a top-level
# `name:` key, slugged. Only a `name:` at the start of a line counts: a walker's,
# a type's or a tool's `name:` is indented under its own key, and reading the first
# one anywhere named a program after its walker (`name: AbiA` gave abia.jac). With
# none, `sigil lower` and `sigil check` use the file's stem, for every target alike
# (src/sigil.jac `_default_name`); this returns "untitled_agent".
def agir_name(agir: str) -> str:
    for line in str(agir).splitlines():
        s = line.rstrip()
        if s.startswith("name:"):
            raw = s.split(":", 1)[1].strip().strip("\"").strip("'")
            return re.sub(r"[^a-z0-9_]+", "_", raw.lower()).strip("_") or "untitled_agent"
    return "untitled_agent"
