#!/usr/bin/env python3
"""The files the lean compiler (`sigilc`, src/sigilc.jac) is made of.

    tools/lean_closure.py            print the list, one path per line
    tools/lean_closure.py --check    fail unless it equals tools/lean-files.txt
    tools/lean_closure.py --write    rewrite tools/lean-files.txt

The list is every module src/sigilc.jac imports, followed transitively through
both top-level and in-function imports, plus the files the lowerings load by name
at run time (EXTRA below). tools/build-lean.sh stages exactly these files, so
nothing else in the tree can end up inside the lean binary.

tools/lean-files.txt is the same list, committed. CI runs --check, so a change
that makes the lean compiler import something new shows up in review as a line
added to that file. That is the guard on "sigilc is the compiler alone": the
agent, the graph, the chat and the Observatory are not on the list, and adding
one of them is a visible decision instead of a side effect.

Standard library only.
"""

from __future__ import annotations

import glob
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
ENTRY = "src/sigilc.jac"
LISTING = "tools/lean-files.txt"

# Loaded by name at run time, so no import statement names them: the per-target
# lowerings (agir_lower.lowering_class), the runtime texts they paste into the
# programs they emit, and the skill file `sigilc skill` prints.
EXTRA = [
    "src/__init__.jac",
    "src/compiler/mechanical/*_lower.py",
    "src/compiler/mechanical/assets/*.txt",
    "src/compiler/skill/SKILL.md",
]

JAC_FROM = re.compile(r"^\s*import\s+from\s+([.\w]+)\s*\{", re.M)
JAC_PLAIN = re.compile(r"^\s*import\s+([.\w]+(?:\s*,\s*[.\w]+)*)\s*;", re.M)
PY_IMPORT = re.compile(r"^\s*(?:from\s+([.\w]+)\s+import|import\s+([.\w]+))", re.M)


def _resolve(mod: str, cur: str) -> str | None:
    """A module name as written in `cur` -> the repo file it names, if it is ours."""
    if mod.startswith("."):
        dots = len(mod) - len(mod.lstrip("."))
        base = os.path.dirname(cur)
        for _ in range(dots - 1):
            base = os.path.dirname(base)
        rel = mod.lstrip(".").replace(".", "/")
        cands = [os.path.join(base, rel) if rel else base]
    else:
        rel = mod.replace(".", "/")
        # absolute from the repo root (`src.x.y`), or a sibling of a Python module
        cands = [os.path.join(ROOT, rel), os.path.join(os.path.dirname(cur), rel)]
    for cand in cands:
        for ext in (".jac", ".py", "/__init__.jac", "/__init__.py"):
            if os.path.isfile(cand + ext):
                return os.path.normpath(cand + ext)
    return None


def closure() -> list[str]:
    seen: set[str] = set()
    todo = [os.path.join(ROOT, ENTRY)]
    for pat in EXTRA:
        todo += sorted(glob.glob(os.path.join(ROOT, pat)))
    while todo:
        f = os.path.normpath(todo.pop())
        if f in seen or not os.path.isfile(f):
            continue
        seen.add(f)
        if not f.endswith((".jac", ".py")):
            continue
        with open(f, encoding="utf-8") as fh:
            text = fh.read()
        mods: list[str] = []
        if f.endswith(".jac"):
            mods += JAC_FROM.findall(text)
            for group in JAC_PLAIN.findall(text):
                mods += [m.strip() for m in group.split(",")]
        else:
            mods += [a or b for a, b in PY_IMPORT.findall(text)]
        for m in mods:
            r = _resolve(m, f)
            if r:
                todo.append(r)
    return sorted(os.path.relpath(f, ROOT).replace(os.sep, "/") for f in seen)


def main(argv: list[str]) -> int:
    files = closure()
    listing = os.path.join(ROOT, LISTING)
    if "--write" in argv:
        with open(listing, "w", encoding="utf-8") as fh:
            fh.write("\n".join(files) + "\n")
        print(f"wrote {LISTING} ({len(files)} files)")
        return 0
    if "--check" in argv:
        with open(listing, encoding="utf-8") as fh:
            want = [ln.strip() for ln in fh if ln.strip()]
        added = sorted(set(files) - set(want))
        gone = sorted(set(want) - set(files))
        if not added and not gone:
            print(f"lean closure matches {LISTING} ({len(files)} files)")
            return 0
        for f in added:
            print(f"+ {f}    (sigilc now reaches this file; it is not in {LISTING})")
        for f in gone:
            print(f"- {f}    (listed in {LISTING}; sigilc no longer reaches it)")
        print(f"\nIf the change is intended, run tools/lean_closure.py --write and commit {LISTING}.")
        return 1
    print("\n".join(files))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
