# One source, two programs. This file is the compiler's (compiler/src/compiler/mechanical/envbind.py); the
# Sigil agent runs a copy of it (agent/src/compiler/mechanical/envbind.py) that CI holds byte for byte to
# this one. Edit this file, then run .github/scripts/sync-agir-lib.sh.
"""Environment binding (SkillRT AOT Pass 2, mechanized).

SkillRT's finding (arXiv 2604.03088 §Pass-2): skills depend on packages and
commands not guaranteed to exist at runtime; a missing dependency costs a
frontier model +56-69% tokens diagnosing the mismatch and drops weak models to
33-67% success. Their fix — extract a dependency manifest at compile time,
probe presence at install time, bind before the skill runs — is fully
mechanical, so it lands in the MECHANICAL half.

Our own caught-live bugs are exactly this class (pipeline B.9): the
slack-gif-creator `core/` module that was never shipped (ModuleNotFoundError
took the walker down AFTER tokens were spent — the OSP zero was a crash, not a
capability gap), the `sys.executable`-is-the-jac-binary trap, the
canvas-design relative bundle path. Every one was found at RUN time by a
debugging session; all were knowable at COMPILE time from the tool bodies.

Three exports:
  extract_manifest(ir)  -> {"py": {mod: {"pip": name, "tools": [...]}},
                            "bin": {cmd: [tools]}}
  probe_manifest(m)     -> {"missing_py": [[mod, pip, tools]],
                            "missing_bin": [[cmd, tools]]}   (probes THIS runtime)
  preflight_src(m)      -> the `_ENV_MANIFEST` + `_env_preflight()` python
                           source injected into every lowered module ("" when
                           the manifest is empty)

The compile-time probe feeds gate G6_ENV (ai/gates.jac); the emitted preflight
re-probes at `run()` entry on the EXECUTION host — SkillRT's install-time /
run-time split. Imports resolve in the hermetic rt-closure interpreter, so a
missing module cannot be fixed from OUTSIDE the artifact (#149: the agent's
`pip install` lands in an interpreter the closure never sees; under `jac run`
`sys.executable` is the jac binary, and `jac -m pip` IS the closure's pip).
The preflight therefore remediates by default: it installs missing modules
into the artifact-local `.jac/pydeps` beside the module via the closure's own
pip and rejoins that dir to sys.path on every run — the artifact owns its
runtime environment, mutating only its own directory, never the host.
SIGIL_ENV_AUTOBIND=0 opts out. Whatever still cannot bind fails LOUD (stderr
+ AGIR_PROGRESS, naming the probed interpreter and a copy-pasteable install
command) and never raises.
"""

from __future__ import annotations

import json
import shutil
import sys
import textwrap
from typing import Any


# import name -> pip distribution, where they differ (SkillRT's "system-aware
# probing" table, seeded with the imports the skill corpus actually uses)
PIP_MAP: dict[str, Any] = {
    "fitz": "pymupdf", "PIL": "pillow", "docx": "python-docx",
    "pptx": "python-pptx", "cv2": "opencv-python", "yaml": "pyyaml",
    "bs4": "beautifulsoup4", "sklearn": "scikit-learn",
    "Crypto": "pycryptodome", "dateutil": "python-dateutil",
    "dotenv": "python-dotenv", "PyPDF2": "pypdf2", "pdf2image": "pdf2image",
    "markdown_it": "markdown-it-py", "jwt": "pyjwt", "magic": "python-magic",
    "gifski": "gifski", "moviepy": "moviepy", "imageio_ffmpeg": "imageio-ffmpeg"
}

# modules the generated module's own runtime always provides — never manifest
_PROVIDED: list[Any] = ["byllm", "jaclang", "mtllm", "jac"]

# shell tokens that are flow/coreutils noise, not bindable dependencies
_SHELL_NOISE: list[Any] = [
    "cd", "ls", "cat", "echo", "mkdir", "cp", "mv", "rm", "tar", "touch",
    "test", "true", "false", "set", "export", "source", "if", "then", "else",
    "elif", "fi", "for", "while", "do", "done", "case", "esac", "exit",
    "return", "shift", "read", "wait", "trap", "printf", "pwd", "chmod",
    "chown", "sleep", "head", "tail", "grep", "sed", "awk", "cut", "sort",
    "uniq", "wc", "tee", "xargs", "find", "which", "env", "sh", "bash", "zsh",
    "kill", "nohup", "ln", "date", "basename", "dirname",
    # JS/CSS/HTML tokens that surface when a shell-ish body embeds web content
    # (a first token like `const` is never a PATH binary anyone would bind)
    "const", "let", "var", "function", "export", "import", "module",
    "require", "body", "html", "div", "span", "class", "await", "async",
    # python keywords/idioms: a python body that fails ast.parse (stray indent,
    # partial def) gets shell-classified, and its keywords must not surface as
    # "binaries" (caught live: canvas-design flagged 'def'/'from'/'with')
    "def", "return", "from", "with", "except", "try", "raise", "pass",
    "elif", "lambda", "yield", "global", "nonlocal", "del", "assert",
    "print", "in", "is", "not", "and", "or", "None", "True", "False"
]


def _dct(v: Any) -> dict[str, Any]:
    return v if isinstance(v, dict) else {}


def _stdlib_names() -> Any:
    # sys.stdlib_module_names is py3.10+; the jac runtime is well past that.
    return sys.stdlib_module_names


def _top_module(name: Any) -> str:
    return str(name).split(".")[0]


def _body_imports(body: str) -> list[Any]:
    # AST over the verbatim tool body. Bodies arrive as bare statements (often
    # with a top-level `return`) or as a complete def — parse the wrapped form
    # first (accepts both), fall back to a plain parse.
    import ast
    src = textwrap.dedent(str(body))
    tree: Any = None
    try:
        tree = ast.parse("def _f():\n" + textwrap.indent(src, "    "))
    except Exception:
        try:
            tree = ast.parse(src)
        except Exception:
            return []
    mods: list = []
    # A code-EMITTING tool carries its product in a multi-line string literal and
    # exec()s it later, so the product's imports are invisible to a scan of the
    # body's own statements: drone-planning-control emitted a planner doing
    # `from scipy.interpolate import CubicSpline`, scipy never reached the
    # manifest, the preflight never bound it, and the exec died with
    # ModuleNotFoundError INSIDE the artifact's interpreter — while the task
    # image had scipy installed all along. Parse every multi-line string constant
    # that is itself valid Python and take its imports too.
    trees: list[Any] = [tree]
    for nd0 in ast.walk(tree):
        if isinstance(nd0, ast.Constant) and isinstance(nd0.value, str) and ("\n" in nd0.value) and ("import " in nd0.value):
            _cands: list[Any] = [str(nd0.value), textwrap.dedent(str(nd0.value))]
            # the wrapped parse above indents the body, which also indents the
            # interior of a multi-line literal while its FIRST line stays flush —
            # textwrap.dedent then finds no common prefix. Re-dedent lines 2+.
            _ls = str(nd0.value).splitlines()
            if len(_ls) > 1:
                _cands.append(_ls[0] + "\n" + textwrap.dedent("\n".join(_ls[1:])))
            for _c in _cands:
                try:
                    trees.append(ast.parse(_c))
                    break
                except Exception:
                    trees = trees
    for tr in trees:
        for nd in ast.walk(tr):
            if isinstance(nd, ast.Import):
                for al in nd.names:
                    mods.append(_top_module(al.name))
            elif isinstance(nd, ast.ImportFrom):
                # a relative import can never resolve inside a lowered module —
                # surface its target name so the gate names the missing ship
                if nd.module:
                    mods.append(_top_module(nd.module))
    out: list = []
    for m in mods:
        if m and (m not in out):
            out.append(m)
    return out


def _command_bins(text: str) -> list[Any]:
    # First token of each command line; skip comments, env-assignments,
    # heredoc bodies, continuation/flag lines and shell noise. Deliberately
    # conservative — a probe list full of coreutils (or of heredoc CONTENT
    # mistaken for commands) is worse than none (SkillRT: presence checks
    # must stay lightweight).
    import re
    out: list = []
    heredoc = ""
    for ln in str(text).splitlines():
        s = ln.strip()
        if heredoc:
            # inside a `<<EOF` block: content, not commands
            if s == heredoc:
                heredoc = ""
            continue
        if (not s) or s.startswith("#"):
            continue
        tok = s.split(" ")[0].strip()
        if ("=" in tok) or (not tok):
            continue
        if tok.startswith("./") or tok.startswith("$") or tok.startswith("-"):
            continue
        base = tok.split("/")[-1]
        # a PATH binary is lowercase alnum with dashes/underscores/plus and an
        # optional trailing version digit; dots / uppercase / punctuation mean
        # we drifted into file names, JS/CSS content, or prose. Single letters
        # are loop variables, never binaries.
        if not re.fullmatch(r"[a-z][a-z0-9_+-]*[0-9]?", base):
            continue
        if (len(base) < 2) or (base in _SHELL_NOISE):
            continue
        hd = re.search(r"<<-?\s*['\"]?(\w+)", s)
        if hd:
            heredoc = str(hd.group(1))
        if base not in out:
            out.append(base)
    return out


def _looks_shell_body(body: str) -> bool:
    # a body that does not parse as python but has command-looking lines
    import ast
    try:
        ast.parse("def _f():\n" + textwrap.indent(textwrap.dedent(str(body)), "    "))
        return False
    except Exception:
        return True


def pip_name(mod: str) -> str:
    return str(PIP_MAP.get(mod, mod))


def extract_manifest(ir: Any) -> dict[str, Any]:
    # The dependency manifest of a loaded AG-IR: every non-stdlib python
    # import in a tool body, every non-noise binary in a tool command,
    # each mapped to the tools that need it.
    py: dict[str, Any] = {}
    bins: dict[str, Any] = {}
    stdlib = _stdlib_names()
    tools = ir.get("tools") if isinstance(ir, dict) else None
    if not isinstance(tools, dict):
        return {"py": {}, "bin": {}, "proc_io": {}, "unguarded_read": {},
                "fabricated_path": {}, "task_scraped_paths": {}}
    for kv in tools.items():
        tname = str(kv[0])
        t = kv[1]
        if not isinstance(t, dict):
            continue
        body = str(t.get("body") or "")
        cmd = str(t.get("command") or "")
        if body.strip() and (not _looks_shell_body(body)):
            for m in _body_imports(body):
                if (m in stdlib) or (m in _PROVIDED):
                    continue
                ent: dict[str, Any] = py.get(m, {"pip": pip_name(m), "tools": []})
                if tname not in ent["tools"]:
                    ent["tools"].append(tname)
                py[m] = ent
        elif body.strip():
            for b in _command_bins(body):
                cur: list[Any] = list(bins.get(b, []))
                if tname not in cur:
                    cur.append(tname)
                bins[b] = cur
        if cmd.strip():
            for b2 in _command_bins(cmd):
                cur2: list[Any] = list(bins.get(b2, []))
                if tname not in cur2:
                    cur2.append(tname)
                bins[b2] = cur2
    return {"py": py, "bin": bins, "proc_io": _proc_io_tools(tools),
            "unguarded_read": _unguarded_read_tools(tools),
            "fabricated_path": _fabricated_path_tools(tools),
            "task_scraped_paths": scraped_path_inputs(tools)}


# Tool bodies that read PROCESS-level IO instead of their params. A skill's
# hook script lifted verbatim keeps its `json.load(sys.stdin)` / `sys.argv`
# input plumbing — under any harness that owns argv/stdin the tool opens the
# harness's flags as files or hangs on EOF (caught live: using-superpowers
# crashed all cells with FileNotFoundError('--arm'); xlsx died at node 1 on
# json.load of an EOF stdin). A compiled tool receives inputs via params only.
def _proc_io_tools(tools: dict[str, Any]) -> dict[str, Any]:
    import re
    hits: dict[str, Any] = {}
    for kv in tools.items():
        t = kv[1]
        if not isinstance(t, dict):
            continue
        body = str(t.get("body") or "")
        if not body.strip():
            continue
        m = re.search(r"sys\.argv|sys\.stdin|(?<![\w.])input\(\)", body)
        if m:
            hits[str(kv[0])] = str(m.group(0))
    return hits


# Tool bodies that OPEN an external artifact with no not-found route, and
# tools that INVENT the path they hand downstream. Both turn a missing input
# into a walker-killing exception instead of a branch (caught live:
# brand-guidelines made 0 model calls in all 27 cells across 3 models —
# find_deck_path fell back to the literal "presentation.pptx" and inspect_deck
# opened it unguarded, so PackageNotFoundError killed every run before its
# first slot, and the skill scored a legitimate-looking 0). A compiled tool
# reports "absent" so the graph can route; it does not guess a filename.
def _unguarded_read_tools(tools: dict[str, Any]) -> dict[str, Any]:
    import re
    # opener(...) calls whose argument is an EXPRESSION over a param/carry, not a
    # literal the tool just wrote. Restricting the capture to a bare name missed
    # the commonest emitted shape — `Document(spec.get("template_path"))`, a path
    # threaded through the SENSE tool's return dict — so the read that actually
    # took the walker down was never flagged (caught live: offer-letter-generator,
    # PackageNotFoundError before the first slot in every cell). Leading `[A-Za-z_]`
    # keeps literals out: `open("out.html", "w")` is a write, not an external read.
    opener = re.compile(
        r"(?<![\w.])(?:open|Presentation|Document|load_workbook|Image\.open"
        r"|pd\.read_\w+|json\.load|yaml\.safe_load)\s*\(\s*"
        r"([A-Za-z_][\w.]*(?:\s*\([^()]*\))?(?:\s*\[[^\]]*\])?)")
    # any of these makes the read defensive enough to route or recover
    guard = re.compile(
        r"os\.path\.(?:exists|isfile)|(?<![\w.])Path\([^)]*\)\.exists\(\)"
        r"|\.exists\(\)|(?<![\w.])try\s*:|os\.access\(")
    hits: dict[str, Any] = {}
    for kv in tools.items():
        t = kv[1]
        if not isinstance(t, dict):
            continue
        body = str(t.get("body") or "")
        if not body.strip():
            continue
        if guard.search(body):
            continue
        m = opener.search(body)
        if m:
            hits[str(kv[0])] = str(m.group(0)).strip()
    return hits


# A SENSE tool that RESOLVES a path must not manufacture one. Returning a
# plausible literal when the lookup fails converts "no input" into "wrong
# input", which the graph cannot distinguish from success.
def _fabricated_path_tools(tools: dict[str, Any]) -> dict[str, Any]:
    import re
    # a filename literal used as a fallback: `... else "x.ext"`, `or "x.ext"`,
    # or a default arg `= "x.ext"` — extension list kept to real artifacts
    fab = re.compile(
        r"(?:else|or|=)\s*[\"\']([\w./-]+\.(?:pptx|potx|docx|xlsx|pdf|csv|json|ya?ml"
        r"|html?|md|txt|png|jpe?g|zip))[\"\']")
    # …and the same fabrication one level in: `template_path = <lookup> else
    # "template.docx"` inside a tool whose NAME and SIG say nothing about paths
    # (`load_template_data(task) -> dict`). Gating the whole check on "path" in
    # the name or signature is what let that shape through — the invented literal
    # is a defect wherever it is assigned, so the assignment target decides.
    fab_assign = re.compile(
        r"(?m)^[ \t]*([A-Za-z_]\w*)[ \t]*=.*?(?:else|or)[ \t]*[\"\']([\w./-]+\.(?:pptx|potx|docx|xlsx|pdf|csv|json|ya?ml"
        r"|html?|md|txt|png|jpe?g|zip))[\"\']")
    hits: dict[str, Any] = {}
    for kv in tools.items():
        t = kv[1]
        if not isinstance(t, dict):
            continue
        sig = str(t.get("sig") or "")
        body = str(t.get("body") or "")
        if not body.strip():
            continue
        # tools whose job is to produce a path downstream: by signature/name…
        if ("path" in sig.lower()) or ("path" in str(kv[0]).lower()):
            m = fab.search(body)
            if m:
                hits[str(kv[0])] = str(m.group(1))
                continue
        # …or by what the body assigns
        m2 = fab_assign.search(body)
        if m2 and _pathish_name(str(m2.group(1))):
            hits[str(kv[0])] = str(m2.group(2))
    return hits

# ---------------------------------------------------------------------------
# INPUT PROVENANCE — the location of an external artifact is an INPUT.
# ---------------------------------------------------------------------------
# A tool that mines its file paths out of the task prose gives the caller no way
# to NAME them: whichever path the sentence happens to mention first becomes the
# one that is opened. Live proof (offer-letter-generator): `template_path =
# docxs[0] if docxs else "template.docx"` over an agent sentence that named only
# the OUTPUT opened the output as the template, so every cell failed while the
# delivery layer worked perfectly. The scrape is a fine FALLBACK; it is not an
# input surface. These names belong on the walker as role:input carries, where
# the lowering already turns them into `--flags`, MCP schema properties and
# `_EJ_PARAM_KEYS` entries.
_PATHISH_SFX: list[Any] = ["_path", "_file", "_dir", "_filename", "_dest", "_target", "_out"]


def _pathish_name(name: str) -> bool:
    nl = str(name).lower()
    for sfx in _PATHISH_SFX:
        if nl.endswith(sfx):
            return True
    return nl in ["path", "filename", "infile", "outfile"]


def _scrape_vars(body: str) -> list[Any]:
    # names bound from a regex over the tool's own text argument
    import re
    out: list = []
    for m in re.finditer(r"(?m)^[ \t]*([A-Za-z_]\w*)[ \t]*=[ \t]*re\.(?:findall|search|match|finditer)\b", body):
        out.append(str(m.group(1)))
    return out


def scraped_path_inputs(tools: Any) -> dict[str, Any]:
    # tool -> [pathish names it derives from the task prose]
    import re
    hits: dict[str, Any] = {}
    if not isinstance(tools, dict):
        return hits
    for kv in tools.items():
        t = kv[1]
        if not isinstance(t, dict):
            continue
        body = str(t.get("body") or "")
        sig = str(t.get("sig") or "").lower()
        if not body.strip():
            continue
        if "task" not in sig:
            continue
        sv = _scrape_vars(body)
        if not sv:
            continue
        names: list = []
        for m in re.finditer(r"(?m)^[ \t]*([a-z_]\w*)[ \t]*=[ \t]*([^=\n].*)$", body):
            n = str(m.group(1))
            rhs = str(m.group(2))
            if (n in names) or (not _pathish_name(n)):
                continue
            derived = False
            for v in sv:
                if re.search(r"\b" + re.escape(str(v)) + r"\b", rhs):
                    derived = True
            if (not derived) and re.search(r"[\"\'][\w./-]+\.[A-Za-z0-9]{1,5}[\"\']", rhs):
                derived = True
            if derived:
                names.append(n)
        if names:
            hits[str(kv[0])] = names
    return hits

# The FILE TYPE a derived path was guessing at. The guess itself is what the
# lift wrote — `network_path = m.group(0) if m else "network.json"`, or a regex
# over `\.json` — so the extension sits right there in the body and is then
# thrown away when the name is lifted to an input. It is the one fact that tells
# a caller WHICH neighbouring file to hand over: energy-ac bound `network_path`
# to the maths write-up while network.json sat in the same directory, because
# the parameter advertised a name and nothing else. Assignments to the name
# first; any filename literal in the body as the fallback.
_OPENER_EXTS: list[list[str]] = [
    [r"(?<![\w.])load_workbook\s*\(|pd\.read_excel\s*\(", ".xlsx"],
    [r"(?<![\w.])Presentation\s*\(", ".pptx"],
    [r"(?<![\w.])Document\s*\(", ".docx"],
    [r"(?<![\w.])(?:PdfReader|PdfFileReader|pdfplumber\.open|fitz\.open)\s*\(", ".pdf"],
    [r"(?<![\w.])pd\.read_csv\s*\(|csv\.(?:DictReader|reader)\s*\(", ".csv"],
    [r"(?<![\w.])yaml\.(?:safe_load|load)\s*\(", ".yaml"],
    [r"(?<![\w.])json\.load\s*\(", ".json"]
]


def path_ext_hint(body: str, name: str) -> list[Any]:
    import re
    b = str(body)
    if not b.strip():
        return []
    rhs_all: list = []
    for m in re.finditer(r"(?m)^[ \t]*" + re.escape(str(name)) + r"[ \t]*=[ \t]*([^=\n].*)$", b):
        rhs_all.append(str(m.group(1)))
    for rhs in [str(x) for x in rhs_all] + ([b] if not rhs_all else []):
        exts: list = []
        # a literal default ("network.json")…
        for lm in re.finditer(r"[\"\'][\w./-]*\.([A-Za-z0-9]{1,5})[\"\']", rhs):
            e = "." + str(lm.group(1)).lower()
            if e not in exts:
                exts.append(e)
        # …and an escaped-dot alternation in a scrape pattern (`\.(json|csv)`)
        for rm in re.finditer(r"\\\.\(?([A-Za-z0-9|]{1,24})\)?", rhs):
            for piece in str(rm.group(1)).split("|"):
                e2 = "." + str(piece).lower()
                if piece and (e2 not in exts):
                    exts.append(e2)
        if exts:
            return exts[:3]
    # No literal to read: the OPENER still names the type. `json.load(open(path))`
    # says .json as plainly as the filename would, and this is the commonest
    # shape by far — a tool that takes `path` as a parameter has no filename in
    # it at all, which is exactly the case that left `network_path` and
    # `size_path` advertising the identical description.
    for pair in _OPENER_EXTS:
        if re.search(str(pair[0]), b):
            return [str(pair[1])]
    return []


# ---------------------------------------------------------------------------
# IN-PROCESS PYTHON: a tool that shells out with `sys.executable` escapes the
# environment the preflight bound.
# ---------------------------------------------------------------------------
# Under jac, `sys.executable` IS the jac binary, and the child's module search
# path is the runtime closure. That closure does not include the artifact-local
# `.jac/pydeps` the preflight installs into, and jac does not honour PYTHONPATH,
# so the child cannot be fixed from outside either. Live proof
# (court-form-filling): 12 of 12 calls returned `No module named 'pypdf'` with
# pypdf sitting in the manifest, installed, and importable in the PARENT — the
# artifact bound its environment correctly and then handed the work to a process
# that could not see it, so every cell scored 0/5 with the delivery layer and
# the argument binding both perfect.
#
# The fix is to stop leaving the interpreter: run the script HERE, where the
# dependency already imports, and hand back something shaped like CompletedProcess
# so the tool body around it is unchanged.
def exec_subprocess_tools(tools: Any) -> list[Any]:
    import re
    out: list = []
    if not isinstance(tools, dict):
        return out
    pat = re.compile(r"[A-Za-z_]\w*\.(?:run|call|check_call|check_output|Popen)\s*\(\s*\[\s*[A-Za-z_]\w*\.executable\b")
    for kv in tools.items():
        t = kv[1]
        if not isinstance(t, dict):
            continue
        if pat.search(str(t.get("body") or "")):
            out.append(str(kv[0]))
    return out


def runpy_src() -> str:
    lines: list[Any] = [
        "::py::",
        "class _SigilProc:",
        "    # the CompletedProcess surface the rewritten tool bodies already use",
        "    def __init__(self, returncode, stdout, stderr):",
        "        self.returncode = returncode",
        "        self.stdout = stdout",
        "        self.stderr = stderr",
        "        self.args = None",
        "    def check_returncode(self):",
        "        if self.returncode:",
        "            raise RuntimeError(self.stderr or (\"exit %d\" % self.returncode))",
        "",
        "def _sigil_image_python():",
        "    # the system python on PATH, unless it IS this (jac) interpreter",
        "    import os, shutil, sys",
        "    for _n in (\"python3\", \"python\"):",
        "        _p = shutil.which(_n)",
        "        if not _p:",
        "            continue",
        "        try:",
        "            _rp = os.path.realpath(_p)",
        "            if _rp == os.path.realpath(sys.executable) or os.path.basename(_rp) == \"jac\":",
        "                continue",
        "        except Exception:",
        "            pass",
        "        return _p",
        "    return \"\"",
        "",
        "def _sigil_run_py(argv, capture_output=False, text=True, timeout=None,",
        "                  cwd=None, env=None, input=None, check=False, **_kw):",
        "    # Run a python script in THIS interpreter instead of spawning one.",
        "    # `sys.executable` is the jac binary and its child cannot see the",
        "    # artifact-local .jac/pydeps the preflight bound (jac ignores",
        "    # PYTHONPATH), so a shelled-out script fails on a dependency the",
        "    # artifact has already installed. stdout/stderr are captured either",
        "    # way; `env` cannot be applied to an in-process run and is ignored.",
        "    import io, os, sys",
        "    args = [str(a) for a in (argv or [])]",
        "    if args and (args[0] == sys.executable or",
        "                 os.path.basename(args[0]) in (\"jac\", \"python\", \"python3\")):",
        "        args = args[1:]",
        "    mod = None",
        "    if len(args) >= 2 and args[0] == \"-m\":",
        "        mod = args[1]",
        "        args = args[1:]",
        "    if not args:",
        "        return _SigilProc(1, \"\", \"sigil: empty python command\")",
        "    # PREFER the image interpreter. In a task container the libraries a",
        "    # generated script needs (pyscipopt, pandas, GaMMA, ...) live in the IMAGE",
        "    # python, not in jac's embedded one: exam-block-sequencing's PySCIPOpt",
        "    # script ran in-process and produced nothing (5/9 -> heuristic fallback).",
        "    # The artifact's own .jac/pydeps ride along on PYTHONPATH (a real python",
        "    # honours it); if the image python lacks a module the preflight bound,",
        "    # fall through to the in-process run below. SIGIL_RUNPY_INPROC=1 opts out.",
        "    _img = \"\" if os.environ.get(\"SIGIL_RUNPY_INPROC\") == \"1\" else _sigil_image_python()",
        "    if _img:",
        "        import subprocess as _subp",
        "        _envp = dict(os.environ if env is None else env)",
        "        try:",
        "            _here = os.path.dirname(os.path.abspath(__file__))",
        "        except Exception:",
        "            _here = os.getcwd()",
        "        _pd = os.path.join(_here, \".jac\", \"pydeps\")",
        "        if os.path.isdir(_pd):",
        "            _envp[\"PYTHONPATH\"] = _pd + ((os.pathsep + _envp[\"PYTHONPATH\"]) if _envp.get(\"PYTHONPATH\") else \"\")",
        "        _cmd = ([_img, \"-m\"] + list(args)) if mod else ([_img] + list(args))",
        "        try:",
        "            _r = _subp.run(_cmd, capture_output=True, text=True, timeout=timeout, cwd=cwd, env=_envp, input=input)",
        "            if _r.returncode == 0 or \"ModuleNotFoundError\" not in str(_r.stderr or \"\"):",
        "                _p = _SigilProc(_r.returncode, _r.stdout or \"\", _r.stderr or \"\")",
        "                if check and _r.returncode:",
        "                    _p.check_returncode()",
        "                return _p",
        "        except _subp.TimeoutExpired as _te:",
        "            return _SigilProc(124, str(getattr(_te, \"stdout\", \"\") or \"\"), \"sigil: timed out after %s s\" % timeout)",
        "        except Exception:",
        "            pass",
        "    out, err = io.StringIO(), io.StringIO()",
        "    _argv, _out, _err = list(sys.argv), sys.stdout, sys.stderr",
        "    _cwd = os.getcwd()",
        "    rc = 0",
        "    try:",
        "        if cwd:",
        "            os.chdir(cwd)",
        "        sys.argv = list(args)",
        "        sys.stdout, sys.stderr = out, err",
        "        if mod:",
        "            import runpy",
        "            runpy.run_module(mod, run_name=\"__main__\", alter_sys=True)",
        "        else:",
        "            # compile+exec, NOT runpy: under the jac runtime run_path goes",
        "            # through jac's import machinery and fails with",
        "            # ModuleNotFoundError naming the SCRIPT (observed: 'No module",
        "            # named extract_form_field_info'), while the identical call",
        "            # under system python runs the file fine.",
        "            _sp = os.path.abspath(args[0])",
        "            with open(_sp, \"rb\") as _fh:",
        "                _code = compile(_fh.read(), _sp, \"exec\")",
        "            _g = {\"__name__\": \"__main__\", \"__file__\": _sp,",
        "                  \"__builtins__\": __builtins__, \"__package__\": None,",
        "                  \"__spec__\": None, \"__doc__\": None}",
        "            _sd = os.path.dirname(_sp)",
        "            if _sd and _sd not in sys.path:",
        "                sys.path.insert(0, _sd)",
        "            exec(_code, _g)",
        "    except SystemExit as _e:",
        "        _c = _e.code",
        "        rc = 0 if _c is None else (_c if isinstance(_c, int) else 1)",
        "    except BaseException as _e:",
        "        rc = 1",
        "        err.write(\"%s: %s\\n\" % (type(_e).__name__, _e))",
        "    finally:",
        "        sys.argv, sys.stdout, sys.stderr = _argv, _out, _err",
        "        try:",
        "            os.chdir(_cwd)",
        "        except Exception:",
        "            pass",
        "    p = _SigilProc(rc, out.getvalue(), err.getvalue())",
        "    if check and rc:",
        "        p.check_returncode()",
        "    return p",
        "::py::"
    ]
    return "\n".join(lines)


def probe_manifest(manifest: dict[str, Any]) -> dict[str, Any]:
    # Install-time presence check, in THIS runtime — the same embedded python
    # that will execute the lowered tool bodies, so find_spec is ground truth
    # (probing a separate interpreter would be exactly the sys.executable trap).
    import importlib.util
    missing_py: list[Any] = []
    missing_bin: list[Any] = []
    for kv in _dct(manifest.get("py")).items():
        mod = str(kv[0])
        ent = _dct(kv[1])
        found = False
        try:
            found = importlib.util.find_spec(mod) is not None
        except Exception:
            found = False
        if not found:
            missing_py.append([mod, str(ent.get("pip", mod)), list(ent.get("tools", []))])
    for kv2 in manifest.get("bin", {}).items():
        b = str(kv2[0])
        if shutil.which(b) is None:
            missing_bin.append([b, list(kv2[1])])
    return {"missing_py": missing_py, "missing_bin": missing_bin}


def manifest_empty(manifest: dict[str, Any]) -> bool:
    return (not manifest.get("py")) and (not manifest.get("bin"))


def preflight_src(manifest: dict[str, Any]) -> str:
    # The runtime half: `_ENV_MANIFEST` + `_env_preflight()` as a ::py:: block
    # for the lowered module. Re-probes on the EXECUTION host at run() entry
    # and BINDS what is missing into the artifact-local `.jac/pydeps` via the
    # closure's own pip (default on; SIGIL_ENV_AUTOBIND=0 opts out) — the
    # closure interpreter is the only one these imports resolve in, and pydeps
    # rejoins sys.path before every probe, so binds persist across runs.
    # Reports loud (stderr + AGIR_PROGRESS), never raises. "" when there is
    # nothing to bind.
    if manifest_empty(manifest):
        return ""
    lite: dict[str, Any] = {"py": {}, "bin": []}
    for kv in manifest.get("py", {}).items():
        lite["py"][str(kv[0])] = str(kv[1].get("pip", kv[0]))
    for kv2 in manifest.get("bin", {}).items():
        lite["bin"].append(str(kv2[0]))
    lines: list[Any] = [
        "::py::",
        "_ENV_MANIFEST = " + json.dumps(lite),
        "def _env_preflight():",
        "    # Environment binding (SkillRT AOT pass 2): probe every dependency the",
        "    # compiled tools need BEFORE the walker runs. Imports resolve in the",
        "    # hermetic closure interpreter, so nothing installed from OUTSIDE the",
        "    # artifact can fix a missing module (#149) — remediate here instead:",
        "    # bind into ./.jac/pydeps beside this module (mutates the artifact,",
        "    # never the host). SIGIL_ENV_AUTOBIND=0 opts out. Never raises.",
        "    import importlib as _il, importlib.util as _ilu, shutil as _shu, os as _os, sys as _sys, json as _jsn",
        "    try:",
        "        _here = _os.path.dirname(_os.path.abspath(__file__))",
        "    except Exception:",
        "        _here = _os.getcwd()",
        "    _bind = _os.path.join(_here, \".jac\", \"pydeps\")",
        "    if _os.path.isdir(_bind) and _bind not in _sys.path:",
        "        _sys.path.insert(0, _bind)",
        "        _il.invalidate_caches()",
        "    import importlib.metadata as _md, subprocess as _sp0",
        "    def _image_version(_mod):",
        "        # SIGIL_VERSION_PARITY=0 (false/no/off) skips the image probe: bind latest, as before",
        "        if str(_os.environ.get(\"SIGIL_VERSION_PARITY\", \"\")).strip().lower() in (\"0\", \"false\", \"no\", \"off\"):",
        "            return \"\"",
        "        for _cand in (\"/usr/local/bin/python3\", \"/usr/bin/python3\", \"python3\"):",
        "            try:",
        "                _q = _sp0.run([_cand, \"-c\", \"import importlib.metadata as m;print(m.version(%r))\" % _mod],",
        "                              capture_output=True, text=True, timeout=30)",
        "                _v = (_q.stdout or \"\").strip()",
        "                if _q.returncode == 0 and _v:",
        "                    return _v",
        "            except Exception:",
        "                continue",
        "        return \"\"",
        "    miss_py, miss_bin = [], []",
        "    for _m, _p in _ENV_MANIFEST.get(\"py\", {}).items():",
        "        _ok = False",
        "        try:",
        "            _ok = _ilu.find_spec(_m) is not None",
        "        except Exception:",
        "            _ok = False",
        "        if not _ok:",
        "            miss_py.append((_m, _p))",
        "        else:",
        "            # PRESENT is not enough: a module the artifact already carries at a",
        "            # DIFFERENT version than the task image silently changes numeric answers",
        "            # (EPSG:4087 distances moved 0.3% between PROJ releases, so the same",
        "            # script returned 3866.83 km here and 3878.27 in the image). Re-bind to",
        "            # the image's pin whenever the two disagree.",
        "            try:",
        "                _have = _md.version(_p)",
        "            except Exception:",
        "                _have = \"\"",
        "            _img = _image_version(_p) if _have else \"\"",
        "            if _have and _img and _have != _img:",
        "                miss_py.append((_m, _p))",
        "    for _b in _ENV_MANIFEST.get(\"bin\", []):",
        "        if _shu.which(_b) is None:",
        "            miss_bin.append(_b)",
        "    if miss_py and _os.environ.get(\"SIGIL_ENV_AUTOBIND\", \"\") != \"0\":",
        "        # bind with _sys.executable — under jac that IS the jac binary, and",
        "        # `jac -m pip` is the closure's own pip. `which python3` would install",
        "        # into an interpreter these imports never see (the #149 dead end).",
        "        import subprocess as _sp",
        "        _bound, _can = [], True",
        "        try:",
        "            _os.makedirs(_bind, exist_ok=True)",
        "        except Exception:",
        "            _can = False",
        "        if _can and _bind not in _sys.path:",
        "            _sys.path.insert(0, _bind)",
        "        # VERSION PARITY with the task image: the image pins the scientific stack",
        "        # (geopandas==1.0.1, pyproj==3.7.0, ...), and binding the LATEST release",
        "        # instead silently changes numeric answers — EPSG:4087 distances moved by",
        "        # 0.3% between PROJ releases, so the same script produced 3866.83 km here",
        "        # and 3878.27 km in the image, and the task's 0.01 km tolerance rejected it.",
        "        # Ask the image interpreter what it has and bind exactly that.",
        "        # capture_output on every pip call: --quiet hides progress, not failures, and a",
        "        # failed build printed pip's ~20K-char internal traceback into the terminal of",
        "        # whoever called the program (SkillsBench travel: 20,124 of 27,206 chars per",
        "        # call). Only the return code is used; the notes line below reports failures.",
        "        for _m, _p in (list(miss_py) if _can else []):",
        "            try:",
        "                _ver = _image_version(_p)",
        "                _spec = (_p + \"==\" + _ver) if _ver else _p",
        "                _args = [_sys.executable, \"-m\", \"pip\", \"install\", \"--quiet\", \"--upgrade\", \"--target\", _bind, _spec]",
        "                _r = _sp.run(_args, timeout=600, capture_output=True)",
        "                if _r.returncode != 0 and _ver:",
        "                    _r = _sp.run([_sys.executable, \"-m\", \"pip\", \"install\", \"--quiet\", \"--upgrade\", \"--target\", _bind, _p], timeout=600, capture_output=True)",
        "                _il.invalidate_caches()",
        "                if _r.returncode == 0 and _ilu.find_spec(_m) is not None:",
        "                    miss_py.remove((_m, _p))",
        "                    _bound.append(_p)",
        "            except Exception:",
        "                _bind_failed = True",
        "        if _bound:",
        "            _sys.stderr.write(\"ENV_PREFLIGHT: bound %s into %s\\n\" % (\", \".join(_bound), _bind))",
        "        # pip drags the whole dependency CLOSURE in at its latest versions and",
        "        # --target puts every one of them AHEAD of the image's own copies, so",
        "        # binding geopandas to the image pin still shadowed the image's pyproj",
        "        # with a newer PROJ: EPSG:4087 distances moved 0.3% (3866.83 km here,",
        "        # 3878.27 km in the image) and a 0.01 km tolerance rejected the answer.",
        "        # Reconcile every distribution this bind created against the image,",
        "        # pinned and --no-deps so the correction cannot cascade further.",
        "        # ...and reconcile even when THIS run bound nothing: a bind dir left by an",
        "        # earlier run keeps shadowing the image until its closure is pinned too.",
        "        if _bound or _os.path.isdir(_bind):",
        "            _rebound = []",
        "            try:",
        "                _ents = sorted(_os.listdir(_bind))",
        "            except Exception:",
        "                _ents = []",
        "            _seen = set()",
        "            for _e in _ents:",
        "                if not _e.endswith(\".dist-info\"):",
        "                    continue",
        "                _nm = _e[:-10].rsplit(\"-\", 1)[0]",
        "                if not _nm or _nm in _seen:",
        "                    continue",
        "                _seen.add(_nm)",
        "                try:",
        "                    _hv = _md.version(_nm)",
        "                except Exception:",
        "                    _hv = \"\"",
        "                _iv = _image_version(_nm) if _hv else \"\"",
        "                if _hv and _iv and _hv != _iv:",
        "                    try:",
        "                        _rr = _sp.run([_sys.executable, \"-m\", \"pip\", \"install\", \"--quiet\", \"--target\", _bind, \"--upgrade\", \"--no-deps\", _nm + \"==\" + _iv], timeout=600, capture_output=True)",
        "                        if _rr.returncode == 0:",
        "                            _rebound.append(_nm + \"==\" + _iv)",
        "                    except Exception:",
        "                        pass",
        "            if _rebound:",
        "                _il.invalidate_caches()",
        "                _sys.stderr.write(\"ENV_PREFLIGHT: pinned %s to the image\\n\" % \", \".join(_rebound))",
        "    notes = [\"python module '%s' missing (probed %s; bind: %s -m pip install --target %s %s)\" % (_m, _sys.executable, _sys.executable, _bind, _p) for _m, _p in miss_py]",
        "    notes += [\"command '%s' not on PATH\" % _b for _b in miss_bin]",
        "    if notes:",
        "        _sys.stderr.write(\"ENV_PREFLIGHT: \" + \"; \".join(notes) + \"\\n\")",
        "        _pf = _os.environ.get(\"AGIR_PROGRESS\", \"\")",
        "        if _pf:",
        "            try:",
        "                with open(_pf, \"a\") as _f:",
        "                    _f.write(_jsn.dumps({\"node\": \"_env_preflight\", \"missing\": notes}) + \"\\n\")",
        "            except Exception:",
        "                _trace_failed = True",
        "    return notes",
        "::py::"
    ]
    return "\n".join(lines)
