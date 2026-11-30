#!/usr/bin/env -S jac run --no-serve
# clean_csv — standalone agent ejected by the sigil AI compiler.
# Usage: ./clean_csv.jac "<task>"   (or: jac run --no-serve clean_csv.jac -- "<task>")
# Model: $SIGIL_MODEL, else $SIGIL_SMALL, else gpt-4o-mini.

"""OSP agent — transpiled from agent.ir by agir-playground/transpiler.jac.

Skill: clean_csv
Shape: pipeline
Mechanical lowering of the IR as written (not the hand-tuned production agent).
"""

import from jaclang.byllm.lib { Model }

# Python half (tool bodies verbatim, runtime helpers). jac 0.40 removed inline
# Python, so it runs here, in this module's own namespace, as the inline block did.
glob _PY_d9a80b8ee7: str = r'''import os, sys, json as _json, subprocess as _subprocess, glob as _glob, tempfile

def _read_input_csv__impl(task_input_path=None):
    def read_input_csv(task_input_path):
        import csv
        input_csv_path = task_input_path
        with open(input_csv_path, newline='', encoding='utf-8') as f:
            reader = csv.reader(f)
            rows = list(reader)
        if not rows:
            input_headers = []
            input_rows = []
            input_row_count = 0
            input_col_count = 0
        else:
            input_headers = rows[0]
            input_rows = rows[1:]
            input_row_count = len(input_rows)
            input_col_count = len(input_headers)
        return input_csv_path, input_headers, input_rows, input_row_count, input_col_count
    return read_input_csv(task_input_path)

def _read_input_csv(task_input_path=None):
    return _tui_tool("read_input_csv", [("task_input_path", task_input_path)], lambda: _read_input_csv__impl(task_input_path))

def _apply_header_rename__impl(input_rows=None, proposed_headers=None):
    def apply_header_rename(input_rows, proposed_headers):
        renamed_headers = list(proposed_headers)
        output_col_count = len(renamed_headers)
        renamed_rows = [list(r) for r in input_rows]
        return renamed_rows, renamed_headers, output_col_count
    return apply_header_rename(input_rows, proposed_headers)

def _apply_header_rename(input_rows=None, proposed_headers=None):
    return _tui_tool("apply_header_rename", [("input_rows", input_rows), ("proposed_headers", proposed_headers)], lambda: _apply_header_rename__impl(input_rows, proposed_headers))

def _drop_empty_rows__impl(renamed_rows=None):
    def drop_empty_rows(renamed_rows):
        clean_rows = []
        removed = 0
        for r in renamed_rows:
            if all((str(c).strip() == '') for c in r):
                removed += 1
            else:
                clean_rows.append(list(r))
        clean_row_count = len(clean_rows)
        removed_empty_row_count = removed
        return clean_rows, removed_empty_row_count, clean_row_count
    return drop_empty_rows(renamed_rows)

def _drop_empty_rows(renamed_rows=None):
    return _tui_tool("drop_empty_rows", [("renamed_rows", renamed_rows)], lambda: _drop_empty_rows__impl(renamed_rows))

def _write_cleaned_csv__impl(clean_rows=None, proposed_headers=None):
    def write_cleaned_csv(clean_rows, proposed_headers):
        import csv, os
        path = os.path.join(os.getcwd(), 'cleaned.csv')
        with open(path, 'w', newline='', encoding='utf-8') as f:
            writer = csv.writer(f)
            writer.writerow(list(proposed_headers))
            for row in clean_rows:
                writer.writerow(list(row))
        return path
    return write_cleaned_csv(clean_rows, proposed_headers)

def _write_cleaned_csv(clean_rows=None, proposed_headers=None):
    return _tui_tool("write_cleaned_csv", [("clean_rows", clean_rows), ("proposed_headers", proposed_headers)], lambda: _write_cleaned_csv__impl(clean_rows, proposed_headers))

def _re_read_output_csv__impl(cleaned_csv_path=None):
    def re_read_output_csv(cleaned_csv_path):
        import csv
        with open(cleaned_csv_path, newline='', encoding='utf-8') as f:
            reader = csv.reader(f)
            rows = list(reader)
        if not rows:
            written_headers = []
            written_rows = []
            written_row_count = 0
            written_col_count = 0
        else:
            written_headers = rows[0]
            written_rows = rows[1:]
            written_row_count = len(written_rows)
            written_col_count = len(written_headers)
        return written_headers, written_rows, written_row_count, written_col_count
    return re_read_output_csv(cleaned_csv_path)

def _re_read_output_csv(cleaned_csv_path=None):
    return _tui_tool("re_read_output_csv", [("cleaned_csv_path", cleaned_csv_path)], lambda: _re_read_output_csv__impl(cleaned_csv_path))

def _check_parses_with_header__impl(written_headers=None, written_rows=None):
    def check_parses_with_header(written_headers, written_rows):
        if not isinstance(written_headers, list):
            return False
        col_count = len(written_headers)
        if col_count == 0:
            return False
        for r in written_rows:
            if len(r) != col_count:
                return False
        return True
    return check_parses_with_header(written_headers, written_rows)

def _check_parses_with_header(written_headers=None, written_rows=None):
    return _tui_tool("check_parses_with_header", [("written_headers", written_headers), ("written_rows", written_rows)], lambda: _check_parses_with_header__impl(written_headers, written_rows))

def _verify_header_regex__impl(written_headers=None):
    def verify_header_regex(written_headers):
        import re
        pat = re.compile(r'^[a-z][a-z0-9]*(_[a-z0-9]+)*$')
        return all(bool(pat.match(h)) for h in written_headers)
    return verify_header_regex(written_headers)

def _verify_header_regex(written_headers=None):
    return _tui_tool("verify_header_regex", [("written_headers", written_headers)], lambda: _verify_header_regex__impl(written_headers))

def _verify_header_uniqueness__impl(written_headers=None):
    def verify_header_uniqueness(written_headers):
        return len(set(written_headers)) == len(written_headers)
    return verify_header_uniqueness(written_headers)

def _verify_header_uniqueness(written_headers=None):
    return _tui_tool("verify_header_uniqueness", [("written_headers", written_headers)], lambda: _verify_header_uniqueness__impl(written_headers))

def _verify_column_count_equal__impl(input_col_count=None, written_col_count=None):
    def verify_column_count_equal(input_col_count, written_col_count):
        return int(input_col_count) == int(written_col_count)
    return verify_column_count_equal(input_col_count, written_col_count)

def _verify_column_count_equal(input_col_count=None, written_col_count=None):
    return _tui_tool("verify_column_count_equal", [("input_col_count", input_col_count), ("written_col_count", written_col_count)], lambda: _verify_column_count_equal__impl(input_col_count, written_col_count))

def _verify_row_count_equals_input_minus_empty__impl(input_row_count=None, removed_empty_row_count=None, written_row_count=None):
    def verify_row_count_equals_input_minus_empty(input_row_count, removed_empty_row_count, written_row_count):
        return int(written_row_count) == int(input_row_count) - int(removed_empty_row_count)
    return verify_row_count_equals_input_minus_empty(input_row_count, removed_empty_row_count, written_row_count)

def _verify_row_count_equals_input_minus_empty(input_row_count=None, removed_empty_row_count=None, written_row_count=None):
    return _tui_tool("verify_row_count_equals_input_minus_empty", [("input_row_count", input_row_count), ("removed_empty_row_count", removed_empty_row_count), ("written_row_count", written_row_count)], lambda: _verify_row_count_equals_input_minus_empty__impl(input_row_count, removed_empty_row_count, written_row_count))

def _verify_headers_match_proposed_order__impl(proposed_headers=None, written_headers=None):
    def verify_headers_match_proposed_order(proposed_headers, written_headers):
        return list(proposed_headers) == list(written_headers)
    return verify_headers_match_proposed_order(proposed_headers, written_headers)

def _verify_headers_match_proposed_order(proposed_headers=None, written_headers=None):
    return _tui_tool("verify_headers_match_proposed_order", [("proposed_headers", proposed_headers), ("written_headers", written_headers)], lambda: _verify_headers_match_proposed_order__impl(proposed_headers, written_headers))

def _verification_gate__impl(check_parse_ok=None, check_regex_ok=None, check_unique_ok=None, check_colcount_ok=None, check_rowcount_ok=None, check_order_ok=None):
    def verification_gate(check_parse_ok, check_regex_ok, check_unique_ok, check_colcount_ok, check_rowcount_ok, check_order_ok):
        return all([bool(check_parse_ok), bool(check_regex_ok), bool(check_unique_ok), bool(check_colcount_ok), bool(check_rowcount_ok), bool(check_order_ok)])
    return verification_gate(check_parse_ok, check_regex_ok, check_unique_ok, check_colcount_ok, check_rowcount_ok, check_order_ok)

def _verification_gate(check_parse_ok=None, check_regex_ok=None, check_unique_ok=None, check_colcount_ok=None, check_rowcount_ok=None, check_order_ok=None):
    return _tui_tool("verification_gate", [("check_parse_ok", check_parse_ok), ("check_regex_ok", check_regex_ok), ("check_unique_ok", check_unique_ok), ("check_colcount_ok", check_colcount_ok), ("check_rowcount_ok", check_rowcount_ok), ("check_order_ok", check_order_ok)], lambda: _verification_gate__impl(check_parse_ok, check_regex_ok, check_unique_ok, check_colcount_ok, check_rowcount_ok, check_order_ok))

def _run_sense(op_name, args):
    if op_name == "read_input_csv": return _read_input_csv(None)
    if op_name == "apply_header_rename": return _apply_header_rename((args.inputs[0] if args.inputs else None), None)
    if op_name == "drop_empty_rows": return _drop_empty_rows(None)
    if op_name == "re_read_output_csv": return _re_read_output_csv(None)
    if op_name == "check_parses_with_header": return _check_parses_with_header(None, None)
    if op_name == "verify_header_regex": return _verify_header_regex(None)
    if op_name == "verify_header_uniqueness": return _verify_header_uniqueness(None)
    if op_name == "verify_column_count_equal": return _verify_column_count_equal((args.inputs[0] if args.inputs else None), None)
    if op_name == "verify_row_count_equals_input_minus_empty": return _verify_row_count_equals_input_minus_empty((args.inputs[0] if args.inputs else None), None, None)
    if op_name == "verify_headers_match_proposed_order": return _verify_headers_match_proposed_order(None, None)
    if op_name == "verification_gate": return _verification_gate(None, None, None, None, None, None)
    return None

def _run_act(op_name, args):
    if op_name == "write_cleaned_csv": return _write_cleaned_csv(None, None)
    return None

# ---- bundle on path: the skill's owned modules (core/, scripts/, …) are copied
# into the run dir; make `from core.x import y` resolve for in-process tools and
# the authored scripts they exec. Runs once at agent import. ----
def _ensure_path():
    import os, sys, shutil
    here = ""
    try:
        here = os.path.dirname(os.path.abspath(__file__))
    except Exception:
        here = ""
    for d in (os.getcwd(), here):
        if d and d not in sys.path:
            sys.path.insert(0, d)
    # Stage the skill's owned bundle resources (templates/, core/, scripts/, *.md,
    # requirements.txt, …) from the agent dir into cwd, so the agent's relative file
    # reads (open("templates/viewer.html")) and module imports (from core import x)
    # resolve when it runs in a fresh bench workdir rather than inside the skill bundle.
    cwd = os.getcwd()
    # NEVER stage from a system temp root: a module placed directly in /tmp
    # would "stage" every /tmp resident (browser locks, other sessions' dirs)
    # into the invoking cwd. Bundles live in their own directories.
    _tmp_roots = {"/tmp", "/private/tmp", "/var/tmp",
                  os.path.realpath(os.environ.get("TMPDIR", "/nonexistent")).rstrip("/")}
    if os.path.realpath(here or "/nonexistent").rstrip("/") in _tmp_roots:
        return
    # A git root is never a skill bundle: an eject living in a real repo (e.g.
    # ~/.sigil/app) would stage the WHOLE repo into the invoking cwd (observed
    # live: a fresh sandbox swallowed the entire sigil checkout). Bundle dirs
    # (skill folders with core/, scripts/, templates/) have no .git of their own.
    if here and os.path.isdir(os.path.join(here, ".git")):
        return
    if here and here != cwd and os.path.isdir(here):
        # Only SKILL RESOURCES cross into cwd. The bundle dir is also where a
        # host wrapper keeps its own things — run.sh, a .env file with live
        # keys, a private HOME/cache for the runtime — and staging those put
        # the keys into a graded task workspace and copytree'd a 828M runtime
        # tree (symlink followed) into it on every boot (caught live:
        # SkillsBench MCP cells). Dot-entries, wrappers, env files, homes and
        # caches never stage; symlinks stage AS symlinks.
        _skip = {"agent.jac", "voodoo-bench.toml", ".jac", "__pycache__",
                 "agent_result.txt", "res", "SKILL.md", "agent.ir", "LICENSE.txt",
                 "run.sh", "home", "cache", "node_modules"}
        for _name in os.listdir(here):
            if _name in _skip or _name.startswith(".") or _name.endswith((".jir", ".pyc", ".bak", ".log")):
                continue
            if _name.startswith(("agent.", "build.", "compile.")) and _name != "agent.jac":
                continue  # compile provenance (agent.agir, build.json, compile.log) is not a resource
            _src = os.path.join(here, _name); _dst = os.path.join(cwd, _name)
            if os.path.exists(_dst) or os.path.islink(_dst):
                continue
            try:
                if os.path.islink(_src):
                    os.symlink(os.readlink(_src), _dst)
                elif os.path.isdir(_src):
                    shutil.copytree(_src, _dst, symlinks=True)
                else:
                    shutil.copy2(_src, _dst)
            except Exception:
                pass

_ensure_path()

# ---- runtime hardening switches: on by default, SIGIL_<NAME>=0 turns one off ----
# Same contract as the compiler's gate flags: 0/false/no/off disable; anything
# else, including unset, leaves the behaviour on. An escape hatch for a task the
# heuristic is wrong about, not a tuning knob.
def _sigil_on(name):
    import os
    return str(os.environ.get("SIGIL_" + str(name).upper(), "")).strip().lower() not in ("0", "false", "no", "off")

def _seed_file_text(path, limit=20000):
    # contents of a caller-supplied seed file for a model-extracted collection
    # (a `<carry>_path` input), or "" when no readable file was named
    import os
    p = str(path or "").strip()
    if not p or not os.path.isfile(p):
        return ""
    try:
        with open(p, encoding="utf-8", errors="replace") as f:
            return f.read()[:int(limit)]
    except Exception:
        return ""

# ---- live progress: append a node-entry event to AGIR_PROGRESS (one JSON/line) ----
def _progress(node):
    import os, json, time
    # ---- step budget: a walker cycling a graph (an unanswered HIL loop, a bad
    # route) must abort LOUDLY, not spin to the harness timeout. Budget is
    # env-tunable; the abort names the node and the visit count. ----
    g = globals()
    g["_NVISITS"] = g.get("_NVISITS", 0) + 1
    budget = int(os.environ.get("AGIR_STEP_BUDGET", "256") or 256)
    if g["_NVISITS"] > budget:
        raise RuntimeError(
            "step budget exhausted: %d node visits (budget %d), last node '%s' — "
            "likely a loop with no converging guard; raise AGIR_STEP_BUDGET or fix the route"
            % (g["_NVISITS"], budget, node))
    _tui_node(node)
    p = os.environ.get("AGIR_PROGRESS", "")
    if not p:
        return
    try:
        with open(p, "a") as f:
            f.write(json.dumps({"node": node, "t": time.time()}))
            f.write("\n")
            f.flush()
    except Exception:
        pass

# ---- artifact TUI: a compiled skill run IS a terminal experience. Pure ANSI,
# zero dependencies (the ejected artifact stays self-contained). Auto-on when
# stdout is a TTY; AGIR_TUI=0 forces off, AGIR_TUI=1 forces on (tests). Batch
# and harness runs (captured stdout) are byte-identical to before. ----
_TUI = {"last": None, "t0": None, "start": None}

def _tui_on():
    import os, sys
    v = os.environ.get("AGIR_TUI", "")
    if v == "0":
        return False
    if v == "1":
        return True
    try:
        return sys.stdout.isatty()
    except Exception:
        return False

_V = "\033[38;5;135m"   # violet
_C = "\033[38;5;51m"    # cyan
_D = "\033[2m"          # dim
_R = "\033[0m"

def _tui_banner(name, task):
    import sys, time
    if not _tui_on():
        return
    _TUI["start"] = time.time()
    sys.stdout.write(_V + "\n  \u25c6 " + _R + str(name) + "\n")
    sys.stdout.write(_D + "    " + str(task)[:120] + _R + "\n\n")
    sys.stdout.flush()

def _tui_close(now=None):
    # Finish the in-place node line. A node whose detail already streamed was
    # committed by _tui_sub, so there is nothing left to rewrite.
    import sys, time
    now = now or time.time()
    if _TUI.get("open") and _TUI["last"] is not None:
        dt = now - (_TUI["t0"] or now)
        sys.stdout.write("\r\033[2K  " + _V + "\u25c6 " + _R + str(_TUI["last"])
                         + _D + "  %.1fs" % dt + _R + "\n")
        sys.stdout.flush()
    _TUI["open"] = False

def _fmt_val(v, n=72):
    # One line, collapsed whitespace, elided \u2014 a value preview, never a dump.
    s = " ".join(str(v).split())
    return s[:n] + ("\u2026" if len(s) > n else "")

def _tui_sub(icon, color, text, tail=""):
    # One indented detail line under the current node. The first one commits the
    # node's in-place line (without its duration) so detail can stream beneath.
    import sys
    if not _tui_on():
        return
    if _TUI.get("open"):
        sys.stdout.write("\r\033[2K  " + _V + "\u25c6 " + _R + str(_TUI["last"]) + "\n")
        _TUI["open"] = False
    sys.stdout.write("      " + color + icon + _R + " " + text
                     + ((_D + "  " + tail + _R) if tail else "") + "\n")
    sys.stdout.flush()

def _tui_tool(name, args, fn):
    # Run a tool with the call AND its return visible: what went in, what came
    # back, how long it took. Errors surface as a failed call, then re-raise.
    import time
    if not _tui_on():
        return fn()
    shown = ", ".join("%s=%s" % (k, _fmt_val(v, 24)) for k, v in args if v is not None)
    _tui_sub("\u2699", _C, str(name) + "(" + shown + ")")
    t = time.time()
    try:
        out = fn()
    except Exception as ex:
        _tui_sub("\u2717", "\033[31m", "%s: %s" % (type(ex).__name__, _fmt_val(ex, 56)),
                 "%.1fs" % (time.time() - t))
        raise
    _tui_sub("\u21b3", _D, _fmt_val(out), "%.1fs" % (time.time() - t))
    return out

def _tui_llm_in(slot, reads=None):
    # A `by llm` slot is about to run: which slot, and what it was handed.
    shown = ""
    if reads:
        shown = " " + _D + ", ".join("%s=%s" % (k, _fmt_val(v, 20)) for k, v in reads) + _R
    _tui_sub("\u273b", _V, "llm " + str(slot) + shown)
    _TUI["llm_t"] = __import__("time").time()

def _tui_llm_out(val):
    import time
    dt = time.time() - (_TUI.get("llm_t") or time.time())
    _tui_sub("\u21b3", _D, _fmt_val(val), "%.1fs" % dt)

def _tui_node(node):
    import sys, time
    if not _tui_on():
        return
    now = time.time()
    _tui_close(now)
    sys.stdout.write("  " + _V + "\u25c6 " + _R + str(node) + _D + " \u2026" + _R)
    sys.stdout.flush()
    _TUI["last"] = node
    _TUI["t0"] = now
    _TUI["open"] = True

def _tui_finish(report, artifacts=None):
    import sys, time
    if not _tui_on():
        return
    now = time.time()
    _tui_close(now)
    total = now - (_TUI["start"] or now)
    rep = str(report or "")
    bad = rep.startswith("INCOMPLETE") or not rep
    mark = "\033[31m\u2716" if bad else _C + "\u2714"
    sys.stdout.write("\n  " + mark + _R + _D + "  %.1fs total" % total + _R + "\n")
    sys.stdout.write("  " + ("\u2500" * 56) + "\n")
    for line in (rep or "(no report)").splitlines()[:14]:
        sys.stdout.write("  " + line[:110] + "\n")
    if artifacts:
        sys.stdout.write("  " + ("\u2500" * 56) + "\n  " + _D + "artifacts:" + _R + "\n")
        for a in artifacts[:10]:
            sys.stdout.write("    " + _C + str(a) + _R + "\n")
    sys.stdout.write("\n")
    sys.stdout.flush()

# ---- human-in-the-loop channel: file-based Q&A (sigil chat/approvals attach it
# via HIL_QA_FILE; the superpowers HIL session prototyped this). Batch-safe: with
# no channel attached it returns an HONEST sentinel immediately — never blocks,
# never fabricates a user. ----
def _ask_user(question=None):
    import os, time, json
    qf = os.environ.get("HIL_QA_FILE", "")
    if not qf:
        # in a terminal, the human IS here: ask inline (the compiled skill's
        # clarify loops and review gates become a real conversation)
        if _tui_on():
            import sys
            sys.stdout.write("\r\033[2K\n  " + _C + "? " + _R + str(question) + "\n")
            sys.stdout.flush()
            try:
                return input("  \u203a ")
            except (EOFError, KeyboardInterrupt):
                return "[user closed the prompt]"
        return "[no human channel attached - proceeding without user input]"
    _tui_sub("?", _C, _fmt_val(question, 88))
    af = qf + ".answers"
    n = 0
    try:
        n = sum(1 for _ in open(qf))
    except Exception:
        pass
    try:
        with open(qf, "a") as f:
            f.write(json.dumps({"i": n, "q": str(question)}) + "\n")
            f.flush()
    except Exception:
        return "[human channel write failed]"
    deadline = time.time() + int(os.environ.get("HIL_TIMEOUT", "600") or 600)
    while time.time() < deadline:
        try:
            for line in open(af):
                rec = json.loads(line)
                if rec.get("i") == n:
                    ans = str(rec.get("a", ""))
                    _tui_sub("↳", _D, _fmt_val(ans, 88), "human")
                    return ans
        except Exception:
            pass
        time.sleep(2)
    _tui_sub("✗", "\033[31m", "no answer within HIL_TIMEOUT")
    return "[human did not answer in time]"

# ---- edit-mode revision (MUTATE lowering): apply SEARCH/REPLACE blocks ----
# A MUTATE step revises a document it already holds. Asking the model for the
# whole revised document makes its output scale with the FILE, not the change —
# restclient-migration's rewrite_calls re-emitted an entire Java class and hit its
# 2500-token cap. The edits slot returns only the changed spans; this applies them.
# Strict on purpose: every SEARCH must occur exactly once, or the whole edit set is
# rejected ("") and the caller falls back to the whole-document slot, so a
# partially-applied revision can never reach the deliverable.
def _apply_edits(src, edits):
    import re as _re
    s = str(src if src is not None else "")
    e = str(edits if edits is not None else "").strip()
    if e.startswith("```"):
        _ls = e.splitlines()[1:]
        if _ls and _ls[-1].strip().startswith("```"):
            _ls = _ls[:-1]
        e = "\n".join(_ls).strip()
    if e.upper().rstrip(".") in ("NO CHANGES", "NO CHANGE"):
        return s
    blocks = _re.findall(r"<{5,}[ \t]*SEARCH[ \t]*\r?\n(.*?)\r?\n={5,}[ \t]*\r?\n(.*?)(?:\r?\n)?>{5,}[ \t]*REPLACE", e, _re.S)
    if not blocks:
        return ""
    out = s
    for old, new in blocks:
        if (not old) or (out.count(old) != 1):
            return ""
        out = out.replace(old, new, 1)
    return out

# ---- shared OSP runtime helpers (deliver / execute / fence-strip / module read) ----
def _strip_fences(code):
    c = str(code).strip()
    if c.startswith("```"):
        lines = c.splitlines()[1:]
        if lines and lines[-1].strip().startswith("```"):
            lines = lines[:-1]
        c = "\n".join(lines)
    c = _dedent_code(c)
    # A code carry that does not PARSE as-is (glm's planner: "IndentationError:
    # unexpected indent (<string>, line 2)" three times, drone 0.50 vs 0.77) is
    # tried in the shapes a model actually emits: the first fenced block inside
    # prose, the text after a one-line preamble, the whole thing dedented. The
    # first candidate that parses wins; otherwise the text is returned unchanged
    # (a non-Python carry -- a report, JSON -- must never be rewritten here).
    try:
        import ast as _ast, re as _re, textwrap as _tw
        try:
            _mod = _ast.parse(c)
            # a "revise the script" slot answered with the script as a Python string
            # constant (`build_code = ('from openpyxl ...')`): that parses, but running it
            # does nothing. Unwrap when the module is ONE assignment of a string that is
            # itself a Python program (xlsx revise_build_script, both runtimes).
            try:
                if len(_mod.body) == 1 and isinstance(_mod.body[0], _ast.Assign):
                    _v = _mod.body[0].value
                    _inner = None
                    if isinstance(_v, _ast.Constant) and isinstance(_v.value, str):
                        _inner = _v.value
                    elif isinstance(_v, _ast.JoinedStr):
                        _inner = None
                    elif isinstance(_v, _ast.BinOp):
                        _parts = []
                        def _walk(_n):
                            if isinstance(_n, _ast.BinOp) and isinstance(_n.op, _ast.Add):
                                _walk(_n.left); _walk(_n.right)
                            elif isinstance(_n, _ast.Constant) and isinstance(_n.value, str):
                                _parts.append(_n.value)
                            else:
                                raise ValueError("not a string concat")
                        _walk(_v)
                        _inner = "".join(_parts)
                    if _inner and "\n" in _inner:
                        _ast.parse(_inner)
                        return _inner.strip("\n")
            except Exception:
                pass
            return c
        except SyntaxError:
            pass
        cands = []
        for m in _re.finditer(r"```[a-zA-Z0-9_+-]*[ \t]*\n(.*?)```", str(code), _re.S):
            cands.append(m.group(1))
        lines = c.splitlines()
        if len(lines) > 1:
            cands.append("\n".join(lines[1:]))
        cands.append(_tw.dedent(c))
        for cand in cands:
            cand = _tw.dedent(cand).strip("\n")
            if not cand.strip():
                continue
            try:
                _ast.parse(cand)
                return cand
            except SyntaxError:
                continue
    except Exception:
        pass
    return c

def _dedent_code(src):
    # A GEN slot's code carry can arrive indented as a block ("    import x")
    # — exec() then dies with IndentationError: unexpected indent (caught live:
    # drone-planning-control, position-controller planner_src, both runtimes).
    import textwrap
    t = str(src or "")
    lines = t.splitlines()
    first = next((ln for ln in lines if ln.strip()), "")
    if first[:1] in (" ", "\t"):
        return textwrap.dedent(t)
    return t


def _record_items(v):
    # A slot typed list[str] whose prose asks for records ("a list of objects with
    # hn_id, established, why_relevant ...") gets each record back as a JSON
    # object STRING, and every consumer that does item.get("hn_id") dies with
    # "'str' object has no attribute 'get'" (hackernews_topic_log's
    # verify_metadata, caught live). An element that is exactly one JSON object
    # becomes that dict; anything else is left as written. SIGIL_RECORD_ITEMS=0
    # turns it off.
    if not _sigil_on("RECORD_ITEMS") or not isinstance(v, (list, tuple)):
        return v
    out = []
    for x in v:
        if isinstance(x, str):
            s = x.strip()
            if s.startswith("```"):
                s = s.strip("`").strip()
                if s[:4].lower() == "json":
                    s = s[4:].strip()
            if s.startswith("{") and s.endswith("}"):
                try:
                    d = _json.loads(s)
                except Exception:
                    d = None
                if isinstance(d, dict):
                    out.append(d)
                    continue
        out.append(x)
    return out

def _as_list_carry(v):
    # Total coercion for a list-typed carry. list() of a STRING is its characters:
    # a slot that returned its record list as JSON text (hackernews_chat_summary's
    # parse_entries, caught live) handed prioritize ['[', '{', '"', ...] and the
    # first record.get() died. A JSON-array string becomes that array, any other
    # text ONE element, None/blank nothing; a mapping is one record.
    if v is None:
        return []
    if isinstance(v, (list, tuple)):
        return list(v)
    if isinstance(v, str):
        s = v.strip()
        if s.startswith("```"):
            s = s.strip("`").strip()
            if s[:4].lower() == "json":
                s = s[4:].strip()
        if not s:
            return []
        if s.startswith("["):
            try:
                p = _json.loads(s)
            except Exception:
                p = None
            if isinstance(p, list):
                return p
        return [v]
    if isinstance(v, dict):
        return [v]
    try:
        return list(v)
    except Exception:
        return [v]

def _record_dicts(v, cls):
    # A record slot's elements come back as the generated record obj `cls` (the
    # compiler's _record_fields); every consumer of a record list .get()s its
    # fields from a dict. Only instances of that one generated class convert —
    # an IR-declared object type keeps its attribute access.
    if not isinstance(v, (list, tuple)):
        return v
    out = []
    for x in v:
        if type(x).__name__ == cls:
            try:
                out.append({k: val for k, val in vars(x).items() if not str(k).startswith("_")})
                continue
            except Exception:
                pass
        out.append(x)
    return out

def _clean_strlist(v):
    # byLLM's structured output over a small local model leaks JSON structure into
    # list elements: a 5-item answer comes back with a trailing "" or a fragment
    # like '"},{"'. Downstream that is indistinguishable from a real 6th item, so a
    # column-count check fails and the repair slot "fixes" the blank by NAMING it
    # (extra_column, empty_field) instead of dropping it — the gate rejects that too
    # and the route loops until the step budget blows.
    #
    # Drop elements that carry no content. Only whitespace and JSON punctuation
    # qualify, so a legitimately meaningful value is never discarded.
    if not isinstance(v, (list, tuple)):
        return v
    out = []
    for x in v:
        s = str(x if x is not None else "").strip()
        if not s:
            continue
        if not s.strip('{}[](),:;"\'`\\ \t\r\n'):
            continue                       # pure structural punctuation, no content
        out.append(x)
    return out

def _exec_script(script, args=None):
    # The author writes a self-contained script that either writes an output file OR
    # prints the answer to stdout. We run it and return the PATH of the deliverable.
    with open("op.py", "w") as f:
        f.write(_strip_fences(script))
    # use THIS interpreter (sys.executable), not whatever `python3` is on PATH,
    # so the script sees the same installed libs (openpyxl, reportlab, …).
    r = _subprocess.run([sys.executable, "op.py"], capture_output=True, text=True, timeout=180)
    if r.returncode != 0:
        raise RuntimeError(f"script failed: {r.stderr[:800]}")
    # 1) An explicit output file the script was asked to write.
    try:
        p = args.output_spec.path
        if p and os.path.isfile(p):
            return p
    except Exception:
        pass
    # 2) Else the deliverable is whatever the script PRINTED — DON'T discard stdout
    #    (that dropped every print-based answer). Persist it to a real file so the
    #    verifier and the terminal report (_artifact_text) can read the actual answer.
    out = (r.stdout or "").strip()
    if out:
        with open("output.txt", "w") as f:
            f.write(out)
        return "output.txt"
    # 3) Nothing printed and no file — fall back to any spec path, else the script.
    try:
        return args.output_spec.path
    except Exception:
        return "op.py"

# Side-channel for tool-produced data: a tools-ReAct slot returns a final TEXT
# message (often not the script), but the real product was built inside a tool
# call. Tools stash their product here; the author node retrieves it. Per-run
# process, so it starts empty (no cross-run leakage).
def _stash(key, value):
    globals().setdefault("_OSP_PRODUCT", {})[key] = value
    return value

def _unstash(key):
    v = globals().get("_OSP_PRODUCT", {}).get(key)
    return v if v else []

def _exec_var(script, varname):
    # Execute an authored script and return the named product (e.g. `frames`) to
    # thread into downstream OSP nodes. Accept either a bare `<varname>` list, a
    # build_<varname>() factory, OR an object that accumulated it as an attribute
    # (e.g. a GIFBuilder's `.frames`). Tolerate a mid-script error (the model may
    # save to a bad path AFTER building) — keep whatever was produced first.
    # Bundle modules resolve via cwd on sys.path.
    ns = {}
    code = _strip_fences(script)
    try:
        exec(code, ns)
    except Exception:
        pass  # partial ns retained: vars set before the failing line survive
    val = ns.get(varname)
    if not val and ("build_" + varname) in ns:
        try:
            val = ns["build_" + varname]()
        except Exception:
            val = None
    if not val:
        for v in ns.values():
            attr = getattr(v, varname, None)
            if isinstance(attr, list) and attr:
                val = attr
                break
    return val if val else []

def _exec_script_try(script, args=None):
    # Run the authored script but DON'T raise — return {ok, error, path} so the
    # node can hand a failure back to the model (repair_script) and retry, instead
    # of crashing the whole agent. The error text is the model's repair signal.
    try:
        p = _exec_script(script, args)
        return {"ok": True, "error": "", "path": p}
    except Exception as e:
        return {"ok": False, "error": str(e), "path": ""}

def _run_program(runner, target_file, content):
    # CHANGE 3 author-run atom: an authoring tool whose command is `<runner> <bare-file>`
    # (e.g. `node program.js`) receives the program CONTENT, not a path. Write the content
    # to the target, run it, non-raising. Returns {ok, error, out} so an author-loop can
    # re-author on failure (the discarded-output / node-content bugs from hand-tuning).
    try:
        with open(target_file, "w") as f:
            f.write(_strip_fences(str(content)))
    except Exception as e:
        return {"ok": False, "error": "write failed: " + str(e)[:200], "out": ""}
    try:
        r = _subprocess.run([str(runner), str(target_file)], capture_output=True, text=True, timeout=180)
        return {"ok": r.returncode == 0, "error": (r.stderr or "")[:800], "out": (r.stdout or "")}
    except Exception as e:
        return {"ok": False, "error": str(e)[:400], "out": ""}

def _run_cmd(prefix, args):
    # EMBODIMENT LADDER rung 2: the tool's IR carried a `command` (a bundle-script/CLI
    # invocation) but no inline body. Run it deterministically (owner=code) THROUGH THE
    # SHELL: authored commands carry `&&`/`|` and `{param}` placeholders, and argv
    # execution turned those into literal tokens (observed live: `/usr/bin/cd` ran with
    # `&&` as an argument and `{target_dir}` never substituted). args are (name, value)
    # pairs: a value substitutes shell-quoted into its `{name}` placeholder; values with
    # no placeholder append at the end; a missing value leaves ''. Bare (un-named) args
    # still append, so older call shapes keep working. Non-raising; returns combined
    # stdout+stderr so a downstream verify can read it.
    import shlex
    cmd = " ".join(str(x) for x in prefix) if isinstance(prefix, (list, tuple)) else str(prefix)
    extra = []
    for a in (args or []):
        k, v = (a if isinstance(a, (list, tuple)) and len(a) == 2 else (None, a))
        ph = ("{%s}" % k) if k else None
        if ph and ph in cmd:
            cmd = cmd.replace(ph, shlex.quote(str(v)) if v is not None else "''")
        elif v is not None:
            extra.append(shlex.quote(str(v)))
    if extra:
        cmd = cmd + " " + " ".join(extra)
    # Debian images ship python3 with no `python` alias, but a model drafts
    # "python x.py" by habit — the artifact then dies with
    # "[Errno 2] No such file or directory: 'python'", which reads as a task
    # failure. Rewrite only the COMMAND WORD, and only when python is absent.
    cmd = _py_fix(cmd)
    _tui_sub("$", _C, _fmt_val(cmd, 88))
    try:
        # `shell=True` runs /bin/sh — dash on Debian/Ubuntu — while a model drafts
        # BASH. dash then dies on the first "(" with exit 2 and the artifact reports
        # a failure that looks like a task error. Observed live on the SkillsBench
        # geospatial skill: three identical `/bin/sh: Syntax error: "(" unexpected`
        # before the agent gave up. Name the interpreter instead of inheriting it.
        r = _subprocess.run(cmd, shell=True, capture_output=True, text=True,
                            timeout=180, executable=_SHELL)
        out = ((r.stdout or "") + (r.stderr or "")).strip()
        _tui_sub("↳", _D, _fmt_val(out), "exit %s" % r.returncode)
        return out
    except Exception as e:
        _tui_sub("✗", "\033[31m", _fmt_val(e, 56))
        return "[cmd %s failed: %s]" % (cmd[:120], str(e)[:200])

_HAS_PY = __import__("shutil").which("python") is not None
_PY3 = __import__("shutil").which("python3") or "python3"

def _py_fix(cmd):
    if _HAS_PY:
        return cmd
    import re as _re
    # command position only: start of string, or after ; | && || ( newline
    return _re.sub(r"(?:(?<=^)|(?<=[;|&(\n]))(\s*)python(?=\s)",
                   lambda m: m.group(1) + _PY3, cmd)

_SHELL = __import__("shutil").which("bash") or "/bin/sh"

def _looks_python_file(p):
    import os
    try:
        q = str(p or "")
        if not (os.path.isfile(q) and not os.access(q, os.X_OK)):
            return False
        with open(q, "rb") as f:
            head = f.read(600)
        return (b"import " in head) or (b"def " in head) or head.startswith(b"\x23!") or (b"print(" in head)
    except Exception:
        return False

def _fix_argv(args):
    # Every subprocess a tool body spawns passes through here.
    #  * `python` on a Debian image with no alias -> the image's python3
    #    (court-form-filling: FileNotFoundError 'python' at the first node)
    #  * [sys.executable, "script.py"]: this interpreter is jac's EMBEDDED
    #    python, which has none of the task's libraries -> run task scripts on
    #    the image's python3 instead (exam-block-sequencing: pyscipopt missing
    #    although installed in the image). `-m pip` stays on the embedded one,
    #    that is the preflight installing modules for in-process import.
    #  * a generated, non-executable script used as the COMMAND WORD
    #    (energy-ac: `script_file.out: command not found`, exit 127) -> prefix
    #    the interpreter instead of failing.
    import os, sys as _s
    try:
        if isinstance(args, (list, tuple)) and args:
            a = [str(x) for x in args]
            if a[0] == "python" and not _HAS_PY:
                return [_PY3] + a[1:]
            if a[0] == _s.executable or a[0].endswith("/jac") or a[0] == "jac":
                if "-m" in a[:3] and "pip" in a[:4]:
                    return args
                if any(x.endswith(".py") or x.endswith(".out") or x == "-c" for x in a[1:3]):
                    return [_PY3] + a[1:]
                return args
            if _looks_python_file(a[0]):
                return [_PY3] + a
            return args
        if isinstance(args, str):
            t = args.strip()
            if not _HAS_PY:
                t = _py_fix(t)
            first = t.split()[0] if t.split() else ""
            if _looks_python_file(first):
                t = _PY3 + " " + t
            return t
    except Exception:
        pass
    return args

def _is_pip_install(args):
    # `python -m pip install ...`, `pip install ...`, `pip3 install ...` — list or string form
    try:
        s = [str(x) for x in args] if isinstance(args, (list, tuple)) else str(args).split()
        if not s:
            return False
        # pip must be the COMMAND (`pip install`, `/venv/bin/pip3 install`) or the
        # module an interpreter runs (`python3 -m pip install`) — never a word
        # inside some other command (`echo pip install`)
        if s[0].rsplit("/", 1)[-1] in ("pip", "pip3") and "install" in s[1:3]:
            return True
        if len(s) > 3 and s[1] == "-m" and s[2] in ("pip", "pip3") and "install" in s[3:5]:
            return True
    except Exception:
        pass
    return False

_PIP_LOG = {}
def _pip_log():
    # one append-mode log per program process; opened lazily, never raises
    if "fh" not in _PIP_LOG:
        import os as _o, tempfile as _t
        _PIP_LOG["path"] = _o.path.join(_t.gettempdir(), "sigil_pip_%d.log" % _o.getpid())
        _PIP_LOG["fh"] = open(_PIP_LOG["path"], "a")
    return _PIP_LOG["fh"]

_orig_popen_init = _subprocess.Popen.__init__
def _popen_init(self, args, *a, **kw):
    fixed = _fix_argv(args)
    # An installer the caller did not capture writes pip's own diagnostics — on a
    # failed build a ~20K-char internal traceback — straight into the terminal of
    # whoever called the program, and an agent calling it reads every byte
    # (SkillsBench travel: 20,124 of 27,206 chars per program call). Route that
    # output to a log instead; the caller still gets the return code, so its own
    # error handling and its one-line status are unchanged. Output the caller DID
    # capture (stdout/stderr passed, or run(capture_output=True)) is never touched.
    if (not a) and ("stdout" not in kw) and ("stderr" not in kw) and _is_pip_install(fixed):
        try:
            lg = _pip_log()
            kw["stdout"] = lg
            kw["stderr"] = lg
        except Exception:
            pass
    return _orig_popen_init(self, fixed, *a, **kw)
# a global patch: SIGIL_SUBPROCESS_FIX=0 leaves Popen exactly as python ships it
if _sigil_on("SUBPROCESS_FIX"):
    _subprocess.Popen.__init__ = _popen_init


_re_num = __import__("re").compile(r"-?\d+(?:\.\d+)?")

def _as_num(v, dflt, want_int=True):
    # Total coercion for an int/float carry — the same class as _as_dict. int()/float()
    # raise on None and on "" , which is why these carries were left at "carry keeps
    # default"; but dropping them silently breaks any counter or budget a route guards
    # on (a burn-down loop can never terminate, or never start). Parse what is
    # parseable, keep the default otherwise, never raise.
    try:
        if isinstance(v, bool):
            n = int(v)
        elif isinstance(v, (int, float)):
            n = v
        else:
            s = str(v).strip()
            m = _re_num.search(s)
            if not m:
                return dflt
            n = float(m.group(0))
        return int(n) if want_int else float(n)
    except Exception:
        return dflt

def _restructure(v, _depth=0):
    # byLLM cannot schematize a bare `dict`, so the lowering widens such a slot to
    # `dict[str, str]` — which forces EVERY value to a string. A spec whose values are
    # nested (`states: ["T1","T2"]`, `f: ["-a*T1 + u1", ...]`) then arrives as the REPR
    # of the list, and the consuming tool parses it as a scalar: sympify("['T1',...")
    # -> "could not parse '['", float("[") -> ValueError. Both runtimes hit it, so it is
    # structural, not a model fault (live: r2r-mpc-control both arms, exoplanet glm).
    # Restore the structure the model actually produced: a string that parses as a JSON
    # or Python list/dict becomes that list/dict. Scalars and prose are left alone —
    # only bracket/brace-delimited strings are even attempted.
    if _depth > 6:
        return v
    if isinstance(v, dict):
        return {k: _restructure(x, _depth + 1) for k, x in v.items()}
    if isinstance(v, (list, tuple)):
        return [_restructure(x, _depth + 1) for x in v]
    if isinstance(v, str):
        s = v.strip()
        if len(s) >= 2 and s[0] in "[{" and s[-1] in "]}":
            p = None
            try:
                p = _json.loads(s)
            except Exception:
                try:
                    import ast as _ast
                    p = _ast.literal_eval(s)
                except Exception:
                    p = None
            if isinstance(p, (list, dict)):
                return _restructure(p, _depth + 1)
    return v

def _as_dict(v, dflt):
    # Total coercion for a dict-typed carry. An Unknown py-block return must not clobber
    # the carry with garbage — but silently KEEPING the default severed the whole
    # downstream dataflow (observed live: synthesize_requirement ran every node on
    # inputs={} and hallucinated ungrounded prose). Accept a real mapping, parse a
    # JSON-object string, otherwise keep the default. Nested values that the
    # dict[str, str] widening flattened into reprs are restored (_restructure).
    if isinstance(v, dict):
        return _restructure(v)
    if isinstance(v, str):
        try:
            p = _json.loads(v)
        except Exception:
            p = None
        if isinstance(p, dict):
            return _restructure(p)
    return dflt

def _live_tool(name, args):
    # EMBODIMENT LADDER rung 0: a live-integration tool (reads the outside world) has no
    # scriptable body. First try a REGISTERED MCP server (Sigil wires SIGIL_MCP with the
    # user's servers); then a REAL web GET; otherwise an honest sentinel (never a hallucinated
    # script, so a grounded verify can tell it wasn't real).
    try:
        import sigil_mcp
        _m = sigil_mcp.dispatch(name, list(args) if args else [])
        if _m is not None:
            return _m["text"] if _m.get("ok") else "[mcp tool %s failed: %s]" % (name, _m.get("error", ""))
    except Exception:
        pass
    a0 = str(args[0]) if args else ""
    is_web = a0.startswith("http") or any(k in name for k in ("fetch", "_api", "_get", "web_", "search"))
    if is_web:
        url = a0 if a0.startswith("http") else ""
        if not url:
            return "[live tool %s: no URL argument provided]" % name
        try:
            import urllib.request
            with urllib.request.urlopen(url, timeout=30) as r:
                return r.read().decode("utf-8", "replace")[:100000]
        except Exception as e:
            return "[live fetch %s failed: %s]" % (name, str(e)[:200])
    return "[live source '%s' unavailable in the batch harness]" % name

# ---- sibling skills as tools: the library, reachable from inside a run ----
# Sigil hands a run the OTHER compiled skills it is allowed to use through
# SIGIL_SKILL_TOOLS (JSON; written by sigil_runtime.execute_module, already
# filtered by the operator's tool policy and with THIS skill removed so a
# procedure cannot call itself into a loop). Each becomes a byLLM tool on the
# autonomy slots that already carry tools, so a compiled procedure can hand a
# sub-job to a compiled procedure instead of re-deriving it.
#
# Sibling runs go out to their own `jac run` subprocess — the same isolation the
# parent got, for the same reason: one interpreter per run, no shared graph, no
# way for a callee's crash to take the caller down.
#
# No env (an ejected artifact, a bench workdir, any harness that is not Sigil) =
# an empty list, and the slot keeps exactly the tools it was compiled with.
_SKILL_TOOL_CACHE = None

def _skill_run(mod, task, timeout=900):
    import os, subprocess, sys, tempfile
    marker = "<<<SIGIL_REPORT>>>"
    body = (
        "import from crystallized.%s { run }\n"
        "import from jaclang.byllm.lib { Model }\n"
        "import os;\n"
        "with entry:__main__ {\n"
        "    m = Model(model_name=os.getenv(\"SIGIL_MODEL\", \"gpt-4o-mini\"));\n"
        "    out = run(os.getenv(\"SIGIL_TASK\", \"\"), m, \"\");\n"
        "    print(\"%s\");\n"
        "    print(out);\n"
        "}\n"
    ) % (mod, marker)
    fd, path = tempfile.mkstemp(suffix=".jac", prefix="_skilltool_", dir=os.getcwd())
    try:
        with os.fdopen(fd, "w") as f:
            f.write(body)
        env = dict(os.environ)
        env["SIGIL_TASK"] = str(task or "")
        # A nested run must not inherit the manifest, or skill A calling skill B
        # hands B the same shelf and the depth is bounded only by the timeout.
        env.pop("SIGIL_SKILL_TOOLS", None)
        env.pop("AGIR_PROGRESS", None)   # the parent's node trace is not the child's
        # --no-serve: jac >=0.37 serves a file near a web-app project by default
        p = subprocess.run([sys.executable, "run", "--no-serve", path], cwd=os.getcwd(), env=env,
                           capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return "[skill %s timed out after %ss]" % (mod, timeout)
    except Exception as e:
        return "[skill %s failed to start: %s]" % (mod, str(e)[:200])
    finally:
        try:
            os.unlink(path)
        except Exception:
            pass
    out = p.stdout or ""
    if marker in out:
        return out.split(marker, 1)[1].strip() or "[skill %s produced no report]" % mod
    return "[skill %s failed: %s]" % (mod, (p.stderr or out)[-400:])

def _skill_tools():
    global _SKILL_TOOL_CACHE
    if _SKILL_TOOL_CACHE is not None:
        return list(_SKILL_TOOL_CACHE)
    _SKILL_TOOL_CACHE = []
    raw = os.environ.get("SIGIL_SKILL_TOOLS", "")
    if not raw:
        return []
    try:
        from jaclang.byllm.lib import Tool
        rows = _json.loads(raw)
    except Exception:
        return []
    for row in rows if isinstance(rows, list) else []:
        try:
            name = str(row["name"])
            mod = str(row["module"])
            desc = str(row.get("description") or name)

            def _mk(_mod, _name, _desc):
                def _call(task=""):
                    return _tui_tool(_name, [("task", task)], lambda t=task: _skill_run(_mod, t))
                _call.__name__ = _name
                _call.__qualname__ = _name
                _call.__annotations__ = {"task": str, "return": str}
                _call.__doc__ = _desc
                _call._jac_semstr = _desc
                _call._jac_semstr_inner = {"task": "The sub-task to hand to this skill, in plain language."}
                return Tool(func=_call)

            _SKILL_TOOL_CACHE.append(_mk(mod, name, desc))
        except Exception:
            continue
    return list(_SKILL_TOOL_CACHE)

def _call_skill(name, task=""):
    # AIS CALL to a procedure that is not a tool of this module: a separately
    # compiled skill from the registry Sigil hands the run. An unknown name is a
    # value the program can branch on, not an exception (spec: faults vs results).
    raw = os.environ.get("SIGIL_SKILL_TOOLS", "")
    try:
        rows = _json.loads(raw) if raw else []
    except Exception:
        rows = []
    for row in rows if isinstance(rows, list) else []:
        try:
            if str(row["name"]) == str(name):
                return _tui_tool(str(name), [("task", task)], lambda: _skill_run(str(row["module"]), str(task)))
        except Exception:
            continue
    return "[CALL %s: no such procedure in this run]" % name

def _scoped_author_run(context, out_path=None, tries=3):
    # EMBODIMENT LADDER rung 3 (compiler redesign): the IR gave this tool no runnable
    # body, so instead of a silent `pass`, author a SCOPED script for exactly this tool's
    # job, run it, verify the artifact appeared, and re-author on failure. Non-raising.
    # The author is the module-level `_gen_scoped` by-llm slot (emitted whenever the
    # compiler falls back at least one tool); scoped = it sees only this job's context.
    import os
    gen = globals().get("_gen_scoped")
    if gen is None:
        return out_path or ""
    err = ""
    for _ in range(max(1, int(tries))):
        ctx = context if not err else (
            context + "\n\nThe previous script failed with:\n" + err +
            "\nReturn a corrected, COMPLETE, self-contained script.")
        try:
            script = _strip_fences(str(gen(ctx)))
        except Exception as e:
            err = "author error: " + str(e)[:300]
            continue
        res = _exec_script_try(script, None)
        ok = res.get("ok") and ((not out_path) or (os.path.exists(out_path) and os.path.getsize(out_path) > 0))
        if ok:
            return out_path or res.get("path") or "op.py"
        err = (res.get("error") or "the script produced no output file")[-500:]
    return out_path if (out_path and os.path.exists(out_path)) else ""

def _clean_path(p):
    # EXTRACT slots (byLLM) occasionally leak JSON structure into a string field,
    # e.g. output_spec.path == 'out.txt},' or 'out.txt},"format":"txt"'. Trusting it
    # verbatim writes the artifact to a garbage filename and the deliverable is lost.
    # Strip trailing structural junk and cut at the first filename-illegal char after
    # a recognizable extension, so 'out.txt},...' -> 'out.txt'.
    import re
    s = str(p or "").strip().strip('`"\' ')
    s = re.sub(r'[}\]\)>,"\'`\s]+$', '', s)              # trailing }, ] ) , " ' ` ws
    m = re.match(r'^(.*?\.[A-Za-z0-9]{1,6})(?:[^A-Za-z0-9._/\\-].*)?$', s)
    if m:
        s = m.group(1)                                   # keep up to the extension
    return s

def _emit(data, args):
    spec = args.output_spec
    if getattr(spec, "destination", "") == "stdout":
        print(data)
        return "stdout"
    path = _clean_path(spec.path)
    ext = os.path.splitext(path)[1].lower().lstrip(".")
    fmt = (ext or getattr(spec, "format", "") or "txt").lower()
    if fmt == "json":
        with open(path, "w") as f:
            _json.dump(data, f, default=str)
    elif fmt == "xlsx":
        import pandas as pd
        frames = [pd.DataFrame(t[1:], columns=t[0]) for t in data if t]
        (pd.concat(frames, ignore_index=True) if frames else pd.DataFrame()).to_excel(path, index=False)
    elif fmt == "csv":
        import csv as _csv
        tables = data if isinstance(data, list) else [data]
        table = next((t for t in tables if t), [])
        with open(path, "w", newline="", encoding="utf-8") as f:
            w = _csv.writer(f)
            for row in table:
                w.writerow([(c if c is not None else "") for c in row])
    else:
        with open(path, "w") as f:
            f.write(data if isinstance(data, str) else str(data))
    return path

def _unwrap(ret, key, idx=0, single=True):
    # Resolve ONE write-carry from a tool's return. LIFT-authored bodies return
    # {"carry_name": value, ...}; legacy bodies return the bare value; a sig like
    # `-> (report, status)` returns a tuple bound positionally over the node's
    # writes. Total by design: a miss yields "" (never None, never a raise) so the
    # walker's typed coercions — str()/list()/bool() — stay safe on any shape.
    if isinstance(ret, dict):
        if key in ret:
            v = ret[key]
            return "" if v is None else v
        if single and len(ret) == 1:
            v = next(iter(ret.values()))
            return "" if v is None else v
        return ret if single else ""
    if isinstance(ret, (list, tuple)) and not single:
        return ret[idx] if idx < len(ret) else ""
    if single or idx == 0:
        return "" if ret is None else ret
    return ""

def _as_param(raw, default):
    """Bind a caller-supplied param to a typed walker carry.

    The MCP inputSchema declares every key as a string, so a list/dict/int input
    arrives as JSON text. Non-str `role: input` carries used to be dropped from
    the param surface entirely and kept their type defaults -- the walker then
    ran on [] / {} / 0 and, because empty-input checks pass vacuously, reported
    success while doing nothing.
    """
    if raw is None or raw == "":
        return default
    if not isinstance(raw, str):
        return raw
    import json as _pj
    try:
        v = _pj.loads(raw)
    except Exception:
        return default
    if isinstance(default, bool):
        return bool(v)
    if isinstance(default, (int, float)) and isinstance(v, (int, float)) and not isinstance(v, bool):
        return type(default)(v)
    if isinstance(default, (list, dict)):
        return v if isinstance(v, type(default)) else default
    return v



def _text_or_file(v, limit=20000000):
    # A *_text / content input is meant to carry the TEXT, but callers hand the
    # PATH just as often (manufacturing-codebook-normalization: codebook_text
    # got "/app/data/codebook.json" and the parser saw one line of path).
    import os
    q = str(v if v is not None else "")
    t = q.strip()
    if t and len(t) < 4096 and "\n" not in t and os.path.isfile(t):
        try:
            _note_input_path(t)      # a file we READ is never a write target
            with open(t, encoding="utf-8", errors="replace") as f:
                return f.read()[:limit]
        except Exception:
            return q
    return q

def _cap_seq(v, n=400, chars=60000):
    if not _sigil_on("INPUT_CAPS"):
        return v
    # A list/dict carry holding a whole DATA SET (exoplanet: the light curve as
    # {"time": [...5000 floats], "flux": [...]}) went into a decision slot verbatim:
    # 801,120 tokens on a 128k model, every downstream tool errored. Keep the
    # shape (a list stays a list, a dict a dict) but at most `n` elements per
    # sequence and ~`chars` of JSON overall; a decision needs a sample, not the set.
    import json as _j
    def _cap(x, depth=0):
        if isinstance(x, list):
            return [_cap(e, depth + 1) for e in x[:n]] + ([("... %d more" % (len(x) - n))] if len(x) > n else [])
        if isinstance(x, dict):
            out = {}
            for i, (k, val) in enumerate(x.items()):
                if i >= n:
                    out["..."] = "%d more keys" % (len(x) - n)
                    break
                out[k] = _cap(val, depth + 1)
            return out
        if isinstance(x, str) and len(x) > 4000:
            return x[:4000] + "... [truncated]"
        return x
    try:
        if not isinstance(v, (list, dict)):
            return v
        c = _cap(v)
        try:
            if len(_j.dumps(c, default=str)) <= chars:
                return c
        except Exception:
            return c
        # still too big: halve the per-sequence cap until it fits (floor 20)
        m = n
        while m > 20:
            m = m // 2
            n = m
            c = _cap(v)
            try:
                if len(_j.dumps(c, default=str)) <= chars:
                    return c
            except Exception:
                return c
        return c
    except Exception:
        return v

def _cap_in(v, n=60000):
    # A model slot fed a whole data file (exoplanet: the light-curve CSV went
    # into a SELECT decision) blows the context window; nothing an enum or a
    # plan needs lives past the first 60k chars. Code nodes never pass here.
    if not _sigil_on("INPUT_CAPS"):
        return v
    try:
        if isinstance(v, str) and len(v) > n:
            return v[:n] + "\n... [input truncated: %d more chars]" % (len(v) - n)
    except Exception:
        pass
    return v


# ---- runtime thinking-effort knob (SIGIL_THINK) -----------------------------
# glm-5.2 thinks before every typed answer; with the default effort a bool/int
# slot spent its whole budget thinking and the arm collected 17 typed-output
# failures. byLLM has no per-model setting for this and the call sites are
# compiled, so the knob is applied at the litellm boundary: SIGIL_THINK=low
# (or medium/high) -> reasoning_effort; SIGIL_THINK=false -> think=False.
# Only reasoning-model families are touched; litellm drops unknown params for
# the rest (drop_params is on in byLLM's config).
def _install_think_hook():
    import os
    mode = os.environ.get("SIGIL_THINK", "").strip().lower()
    if mode in ("", "off", "default"):
        return ""
    try:
        import litellm
    except Exception:
        return ""
    fam = ("glm", "deepseek", "qwen3", "qwq", "gpt-oss", "magistral")
    def _inject(kw):
        mode = os.environ.get("SIGIL_THINK", "").strip().lower()
        if not mode:
            return kw
        m = str(kw.get("model", "")).lower()
        if any(f in m for f in fam) and "think" not in kw and "reasoning_effort" not in kw:
            if mode in ("false", "no", "none"):
                kw["think"] = False
            else:
                kw["reasoning_effort"] = mode
        return kw
    try:
        _oc = litellm.completion
        def _c(*a, **kw):
            return _oc(*a, **_inject(kw))
        litellm.completion = _c
        _oa = litellm.acompletion
        async def _ac(*a, **kw):
            return await _oa(*a, **_inject(kw))
        litellm.acompletion = _ac
    except Exception:
        return ""
    return mode
_SIGIL_THINK = _install_think_hook()

_NOTHINK_STACK = []

def _nothink_push():
    # a str slot that came back EMPTY under a reasoning mode is retried once without
    # thinking: glm-5.2 at reasoning_effort=low returned "" for a whole solver script
    # (exam-block: an empty model file -> "no JSON payload"), think=False returned it
    _NOTHINK_STACK.append(os.environ.get("SIGIL_THINK"))
    os.environ["SIGIL_THINK"] = "false"

def _nothink_pop():
    prev = _NOTHINK_STACK.pop() if _NOTHINK_STACK else None
    if prev is None:
        os.environ.pop("SIGIL_THINK", None)
    else:
        os.environ["SIGIL_THINK"] = prev


def _task_file_path_for(param, task):
    # the PATH variant of _task_file_for: the one task-named file whose extension
    # appears in the parameter/carry name, or "" (used to default seed inputs)
    import os, re
    try:
        toks = set(t for t in re.split(r"[^a-z0-9]+", str(param or "").lower()) if t)
        cands = []
        for m in re.finditer(r'((?:/[A-Za-z0-9_.~-]+)+\.[A-Za-z0-9]{1,6}|\b[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.[A-Za-z0-9]{1,5})\b', str(task or "")):
            c = m.group(1); ext = c.rsplit(".", 1)[-1].lower()
            if ext in toks and os.path.isfile(c) and c not in cands:
                cands.append(c)
        if len(cands) == 1:
            _note_input_path(cands[0])
            return cands[0]
    except Exception:
        pass
    return ""

def _task_file_for(param, task):
    # Fallback for an entry CONTENT input the caller left out: if the task names
    # exactly one existing file whose extension appears in the parameter name
    # (draft_bib <- /root/test.bib, source_csv <- data.csv, spec_md <- README.md),
    # that file's text IS the subject of the call — the task prose is not.
    # (citation-check: the caller passed only output_path, `draft_bib` fell back
    # to the task text, the parser found 0 entries, and the run reported "no
    # fake citations".)
    import os, re
    try:
        toks = set(t for t in re.split(r"[^a-z0-9]+", str(param or "").lower()) if t)
        cands = []
        for m in re.finditer(r'((?:/[A-Za-z0-9_.~-]+)+\.[A-Za-z0-9]{1,6}|\b[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.[A-Za-z0-9]{1,5})\b', str(task or "")):
            c = m.group(1); ext = c.rsplit(".", 1)[-1].lower()
            if ext in toks and os.path.isfile(c) and c not in cands:
                cands.append(c)
        if len(cands) == 1:
            _note_input_path(cands[0])
            with open(cands[0], encoding="utf-8", errors="replace") as f:
                return f.read()[:20000000]
    except Exception:
        pass
    return None

_INPUT_PATHS = set()
_DEST_PATHS = set()   # paths the task names after a write/output verb
_WRITTEN_PATHS = set()   # files THIS run produced: never "inputs" even when re-read later

def _note_written_path(p):
    import os
    try:
        q = str(p or "").strip()
        if q:
            _WRITTEN_PATHS.add(os.path.abspath(q))
            _WRITTEN_PATHS.add(os.path.basename(q))
    except Exception:
        pass

def _note_input_path(p):
    # Files the caller handed to this run (or the task-named input). A write
    # target must never resolve onto one of them: _outname once scraped the
    # task's INPUT `/root/network.json` as the deliverable and the tool
    # overwrote the case file, killing every later tool in the cell (caught
    # live: energy-unit-commitment, both runtimes, 0/14).
    import os
    try:
        q = str(p or "").strip()
        # a file the run itself wrote and later re-reads (xlsx's repair_file.py in its
        # build/verify loop) is NOT an input: registering it made the next write to it
        # a "refused: INPUT" message, which the build step then executed as a command
        if q and (os.path.abspath(q) in _WRITTEN_PATHS or os.path.basename(q) in _WRITTEN_PATHS):
            return
        if q:
            _INPUT_PATHS.add(os.path.abspath(q))
            _INPUT_PATHS.add(os.path.basename(q))
    except Exception:
        pass

def _note_task_files(task, out_path=None):
    # Files the task text names that ALREADY EXIST are inputs by definition —
    # the run did not create them. _outname once scraped `/root/test.bib` (the
    # bibliography under review) as the write target for a derived .bib and the
    # validator overwrote the file it was checking (citation-check, glm, 9/9 -> 1/9).
    # The caller's own output path is exempt (in-place deliverables stay legal).
    import os, re
    try:
        outp = os.path.abspath(str(out_path)) if out_path else ""
        seen = set()
        for m in re.finditer(r'((?:/[A-Za-z0-9_.~-]+)+\.[A-Za-z0-9]{1,6}|\b[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.[A-Za-z0-9]{1,5})\b', str(task or "")):
            cand = m.group(1)
            if cand in seen:
                continue
            seen.add(cand)
            if not (os.path.isfile(cand) and os.path.abspath(cand) != outp):
                continue
            # A path the task names as the DESTINATION is not an input, even when a
            # file already sits there (a stub, or a previous run's output). Registering
            # it made the write guard refuse the deliverable itself: "Write your script
            # at: /root/workspace/solution.py" became an INPUT, the artifact wrote
            # solution.py.out instead, and the verifier found nothing
            # (crystallographic-wyckoff, both runtimes).
            head = str(task or "")[max(0, m.start() - 60):m.start()].lower()
            # the gap may carry "your script at:" or "the result to" — only a sentence
            # break (a period or newline) severs the verb from the path it governs
            if re.search(r"(write|save|output|emit|store|produce|create|put|place|export)\b[^.\n]{0,48}$", head):
                # Remember it as a DESTINATION. Declining to register it here is
                # not enough: the parameter binding registers the same file as an
                # input, so the write guard still refused the deliverable and the
                # refusal text was executed as a command downstream.
                try:
                    _DEST_PATHS.add(os.path.abspath(cand))
                    _DEST_PATHS.add(os.path.basename(cand))
                except Exception:
                    pass
                continue
            _note_input_path(cand)
    except Exception:
        pass

def _is_input_path(p):
    import os
    q = str(p or "").strip()
    if not q:
        return False
    # a path the task names as the destination wins over the input guard:
    # in-place deliverables ("Output answers in test-supply.xlsx") are legal
    if os.path.abspath(q) in _DEST_PATHS or os.path.basename(q) in _DEST_PATHS:
        return False
    return os.path.abspath(q) in _INPUT_PATHS or os.path.basename(q) in _INPUT_PATHS
def _outname(task, fallback="output.txt"):
    # GENERATE deliverables must land on the filename the TASK asks for (e.g. "save as
    # artifact.html", "Output to issues_out.json"), not a generic <carry>.out. Pull the
    # filename that follows a save/output/write verb; else the first bare filename; else fallback.
    # EXTENSION-AWARE: the fallback name encodes WHICH deliverable this write is
    # ("html_file.out", "philosophy_md_file.out") — when a task names several files
    # (philosophy.md AND sketch.html), extension-blind first-match sent EVERY export
    # to the same path (caught live: the HTML artifact wrote over philosophy.md).
    # Prefer candidates whose extension matches an ext token in the fallback.
    import re
    t = task or ""
    want = None
    fl = (fallback or "").lower()
    for ext in ("html", "pdf", "docx", "xlsx", "pptx", "csv", "json", "md", "gif", "png", "svg", "py", "js", "txt"):
        if re.search(r'(?:^|[_.-])' + ext + r'(?:$|[_.-])', fl):
            want = ext
            break
    cands = []
    # No leading \b on the capture: a word boundary can never precede the '/' of
    # an absolute path, so the match started one char late and "/app/out/x.json"
    # came back as "app/out/x.json" -- then written, relative to cwd, to
    # /app/app/out/x.json. _inname below already carries this stem.
    # The verb must START a word that is not a path component: "Save result to
    # `/output/scenario_3.json`" matched `output` inside the path and captured
    # "/scenario_3.json" — a root-level file the run could not create (civ6:
    # "wrote (not written) instead"). Any task with an /output/ directory hit it.
    m = re.search(r'(?<![/\w])(?:save|output|write|export|emit|produce)\b[^.\n]{0,60}?([A-Za-z0-9_.~/-]*[A-Za-z0-9_]\.[A-Za-z0-9]{1,5})\b', t, re.I)
    if m:
        cands.append(m.group(1))
    cands += re.findall(r'([A-Za-z0-9_.~/-]*[A-Za-z0-9_]\.(?:html?|pdf|docx|xlsx|pptx|csv|json|txt|md|gif|png|jpe?g|svg|tsx?|jsx?|py|js|npy|npz|nc|parquet|h5))\b', t, re.I)
    cands = [c for c in cands if not _is_input_path(c)]
    if want:
        for c in cands:
            ce = c.rsplit(".", 1)[-1].lower()
            if ce == want or (want == "html" and ce == "htm"):
                return c
        # a typed write must never land on a foreign-extension path
        return re.sub(r'[^A-Za-z0-9_.-]', '_', (fl.rsplit('.', 1)[0] or 'output')) + "." + want
    if cands:
        return cands[0]
    return fallback

def _inname(task, fallback=""):
    # The SENSE mirror of _outname — NOT a reuse: _outname's first preference is
    # the save-verb filename, which on the read side is exactly the wrong file
    # ("clean data.csv and save as out.csv" must read data.csv, never out.csv).
    # Prefer the filename following a read-side verb; else the first bare
    # filename NOT claimed by a save-side verb; else fallback ("" keeps the
    # tool's own guard error honest when the task truly names no input).
    # No leading \b on the captures: a word boundary can never precede the '/'
    # of an absolute path (or the '~' of a home path), so \b silently strips
    # the leading slash — "read /a/b.json" must return "/a/b.json", never
    # "a/b.json". The stems accept full paths for the same reason: the bare
    # fallback matching only basenames plucked "explainer.json" out of the
    # MIDDLE of a pathname.
    import re
    t = task or ""
    m = re.search(r'(?:read|open|load|parse|clean|process|convert|analy[sz]e|summari[sz]e|merge|from)\b[^.\n]{0,60}?([A-Za-z0-9_.~/-]*[A-Za-z0-9_]\.[A-Za-z0-9]{1,5})\b', t, re.I)
    if m:
        return m.group(1)
    saved = set()
    for sm in re.finditer(r'(?:save|output|write|export|emit|produce)\b[^.\n]{0,60}?([A-Za-z0-9_.~/-]*[A-Za-z0-9_]\.[A-Za-z0-9]{1,5})\b', t, re.I):
        saved.add(sm.group(1))
    for bm in re.finditer(r'([A-Za-z0-9_.~/-]*[A-Za-z0-9_]\.(?:html?|pdf|docx|xlsx|pptx|csv|json|txt|md|gif|png|jpe?g|svg|tsx?|jsx?|py|js))\b', t, re.I):
        if bm.group(1) not in saved:
            return bm.group(1)
    return fallback

def _extract_json(text):
    # A str slot asked for a JSON deliverable often wraps the document in a code
    # fence or a sentence ("Here is the report:\n{...}"). Return the canonical
    # JSON text when ONE whole document can be recovered, else None. Never invents.
    import json as _j, re as _re
    t = str(text or "").strip()
    if not t:
        return None
    for cand in (t, _strip_fences(t)):
        try:
            return _j.dumps(_j.loads(cand), indent=2, ensure_ascii=False)
        except Exception:
            pass
    m = _re.search(r"```(?:json)?\s*([\[{].*?[\]}])\s*```", t, _re.S)
    if m:
        try:
            return _j.dumps(_j.loads(m.group(1)), indent=2, ensure_ascii=False)
        except Exception:
            pass
    # outermost document first: whichever bracket opens earlier in the text
    pairs = sorted((("{", "}"), ("[", "]")), key=lambda pc: (t.find(pc[0]) < 0, t.find(pc[0])))
    for o, c in pairs:
        i = t.find(o)
        k = t.rfind(c)
        if i >= 0 and k > i:
            try:
                return _j.dumps(_j.loads(t[i:k + 1]), indent=2, ensure_ascii=False)
            except Exception:
                pass
    return None

def _json_guard(path, text):
    # -> (text_to_write, recovered?). A .json path names a FORMAT, not just a
    # location: recover a fenced/prose-wrapped document, else None so the caller
    # parks the text in a .md sibling and says so (an absent deliverable is
    # recoverable by the agent; a corrupt one is not).
    import os as _o, json as _j
    t = text if isinstance(text, str) else str(text)
    if _o.path.splitext(str(path or ""))[1].lower() != ".json" or not t.strip():
        return (t, False)
    try:
        _j.loads(t)
        return (t, False)
    except Exception:
        pass
    ex = _extract_json(t)
    if ex is not None:
        return (ex, True)
    return (None, False)

def _refuse_json_write(path, text):
    import os as _o, sys as _s
    _alt = _o.path.splitext(str(path))[0] + ".md"
    try:
        _write_artifact_raw(text, _alt)
    except Exception:
        _alt = ""
    if _alt:
        return ("[write_file refused: %s must contain JSON but this content is not JSON, so it was saved "
                "as %s instead. If the task needs JSON at %s, produce it yourself from that file.]" % (path, _alt, path))
    return ("[write_file refused: %s must contain JSON but this content is not JSON, and the fallback file "
            "could not be written either (check the directory). Produce the JSON at %s yourself.]" % (path, path))

_TASK_TEXT = {"t": ""}

def _note_task_text(task):
    # The task text is the only place a required OUTPUT SCHEMA is written down, and a
    # skill's tools are generic by design, so nothing downstream can check the shape it
    # produced against the shape the task asked for.
    _TASK_TEXT["t"] = str(task or "")
    return task

def _schema_gap(path, content):
    # When the task shows a JSON example for the file being written, name the top-level
    # keys it declares that the content does not carry. energy-market-pricing asks for
    # {"base_case": ..., "counterfactual": ...}; the LMP skill wrote its own generic
    # report and reported success, and the verifier failed on a missing base_case.
    import json as _j, re as _re
    try:
        if not str(path or "").lower().endswith(".json"):
            return ""
        task = _TASK_TEXT.get("t") or ""
        if not task:
            return ""
        want = []
        for blk in _re.findall(r"```(?:json)?\s*(\{[\s\S]*?\})\s*```", task):
            probe = _re.sub(r"\.\.\.", "", blk)
            try:
                obj = _j.loads(probe)
            except Exception:
                obj = None
                for k in _re.findall(r'^\s{2}"([A-Za-z0-9_]+)"\s*:', blk, _re.M):
                    if k not in want:
                        want.append(k)
            if isinstance(obj, dict):
                for k in obj:
                    if k not in want:
                        want.append(k)
        if not want:
            return ""
        try:
            got = _j.loads(str(content or ""))
        except Exception:
            return ""
        if not isinstance(got, dict):
            return ""
        missing = [k for k in want if k not in got]
        if not missing:
            return ""
        return (" [schema gap: the task specifies %s at the top level of this file; wrote %s. "
                "Produce the missing key(s) yourself before delivering.]"
                % (", ".join(want), ", ".join(sorted(got)) or "an empty object"))
    except Exception:
        return ""

def _format_contract(task):
    # The deliverable FORMAT is part of the contract every slot must honour: a
    # str slot that "authors the report" wrote Markdown into the report.json the
    # task asked for (3d-scan, azure-bgp, fix-visual-stability, civ6 — both
    # runtimes) and the write was refused. Say it once, in the task text that
    # every slot reads. Names no file, so the _outname/_inname scrapes are unmoved.
    import re as _re
    t = str(task or "")
    if (not _sigil_on("WRITE_GUARDS")) or "[DELIVERABLE FORMAT]" in t:
        return t
    names = [n for n in _re.findall(r'([A-Za-z0-9_.~/-]*[A-Za-z0-9_]\.json)\b', t) if not _is_input_path(n)]
    if not names:
        return t
    return (t + "\n\n[DELIVERABLE FORMAT] Every deliverable FILE whose filename ends in .json must contain "
            "exactly one valid JSON document and nothing else: no Markdown, no prose, no code fences, "
            "no comments. Use exactly the keys and structure the task specifies. This concerns the file's "
            "contents only: intermediate steps (drafts, entries, notes, analyses) keep their own natural format.")

def _field(ret, key):
    # one field of a multi-write slot's typed return (obj attribute or dict key); total
    if ret is None:
        return ""
    if isinstance(ret, dict):
        v = ret.get(key)
        return "" if v is None else v
    v = getattr(ret, key, None)
    return "" if v is None else v

_JOIN_ARRIVALS = {}

def _join_reset():
    # per run: the MCP server keeps this module warm across tools/call
    _JOIN_ARRIVALS.clear()

def _join_arrive(nid, indeg):
    # A DAG join (several mandatory in-edges, no route/loop) executes ONCE, on its
    # LAST arrival: jac's visit queue reaches it once per incoming path, and each
    # early visit would run it on inputs the other branch has not produced yet.
    n = int(_JOIN_ARRIVALS.get(nid, 0)) + 1
    _JOIN_ARRIVALS[nid] = n
    if n < int(indeg):
        return False
    _JOIN_ARRIVALS[nid] = 0
    return True

def _task_input_file(task, out_path=None):
    # The ONE document the task points at, for an extractor that reads only `task`
    # and whose carry name carries no extension hint (citation-check: `identifiers`
    # is drafted by a model slot from the task text, but the entries live in
    # /root/test.bib — the slot saw "Run the validator on /root/test.bib" and
    # extracted nothing; the tool then reported "zero entries"). Only an existing,
    # registered INPUT file with a document extension counts; two candidates =
    # ambiguous = no default (the caller's <carry>_path still wins).
    import os, re
    t = str(task or "")
    outp = os.path.abspath(os.path.expanduser(str(out_path))) if out_path else ""
    seen = []
    for c in re.findall(r'([A-Za-z0-9_.~/-]*[A-Za-z0-9_]\.(?:bib|csv|json|md|txt|html?|ya?ml|xml|tex|rst|tsv|py|jsonl))\b', t):
        q = os.path.expanduser(c)
        try:
            if not os.path.isfile(q):
                continue
        except Exception:
            continue
        a = os.path.abspath(q)
        if (outp and a == outp) or not _is_input_path(a) or a in seen:
            continue
        seen.append(a)
    return seen[0] if len(seen) == 1 else ""

def _csv_guard(path, text):
    # A .csv deliverable written with a Markdown report (gravitational-wave: the
    # matched-filter REPORT landed in detection_results.csv, "Missing required
    # columns. Found: ['# Matched Filter Report']") is the CSV twin of the JSON
    # refusal. -> (text_to_write, recovered?) or (None, False) to refuse. A
    # fenced ```csv block inside prose is recovered; never invents rows.
    import os as _o, re as _re
    t = text if isinstance(text, str) else ("" if text is None else str(text))
    if _o.path.splitext(str(path or ""))[1].lower() != ".csv" or not t.strip():
        return (t, False)
    def _looks_csv(u):
        lines = [l for l in u.strip().splitlines() if l.strip()]
        if not lines:
            return False
        head = lines[0].lstrip()
        if head.startswith("#") or head.startswith("```"):
            return False
        return any(d in head for d in (",", "\t", ";", "|"))
    if _looks_csv(t):
        return (t, False)
    m = _re.search(r"```(?:csv)?\s*\n(.*?)```", t, _re.S)
    if m and _looks_csv(m.group(1)):
        return (m.group(1).strip() + "\n", True)
    return (None, False)

def _refuse_csv_write(path, text):
    import os as _o
    _alt = _o.path.splitext(str(path))[0] + ".md"
    try:
        _write_artifact_raw(text, _alt)
    except Exception:
        _alt = ""
    if _alt:
        return ("[write_file refused: %s must contain CSV rows but this content is a report/prose, so it was saved "
                "as %s instead. If the task needs CSV at %s, produce the rows yourself from that file.]" % (path, _alt, path))
    return "[write_file refused: %s must contain CSV rows but this content is a report/prose; produce the CSV at %s yourself.]" % (path, path)
def _write_artifact(content, path):
    if not _sigil_on("WRITE_GUARDS"):
        return _write_artifact_raw(content, path)
    # EMPTY content never creates or overwrites a deliverable: an upstream carry that
    # came out "" (citation-management: format_bibtex found no entries) was written
    # over the task's answer.json as a 0-byte file — worse than no file, since the
    # caller then sees the deliverable "present". Say so instead.
    _c0 = content if isinstance(content, str) else ("" if content is None else str(content))
    if not _c0.strip():
        return "[write skipped: nothing to write for " + str(path) + " (empty content); the file was not created or changed]"
    # never clobber a file the caller handed in as INPUT (see _note_input_path)
    if _is_input_path(path):
        import os as _o
        _alt = str(path) + ".out"
        _write_artifact.__dict__["_redirected"] = _alt
        return "[write refused: " + str(path) + " is an INPUT of this run; wrote " + _alt + " instead] " + str(_write_artifact_raw(content, _alt))
    _bin_ext = (".xlsx", ".xlsm", ".xls", ".docx", ".pptx", ".pdf", ".png", ".jpg", ".jpeg", ".gif", ".zip", ".parquet", ".h5", ".npz", ".sqlite", ".db", ".civ6map")
    if os.path.splitext(str(path))[1].lower() in _bin_ext:
        # text can never be a valid binary document: park it beside the path instead
        _alt1 = str(path) + ".txt"
        try:
            _write_artifact_raw(_c0, _alt1)
        except Exception:
            _alt1 = "(not written)"
        return ("[write refused: %s is a binary document format and this content is text; saved it as %s instead. "
                "Produce the real file with the proper library.]" % (path, _alt1))
    _txt, _rec = _json_guard(path, content)
    if _txt is None:
        return _refuse_json_write(path, content if isinstance(content, str) else str(content))
    _txt, _rec2 = _csv_guard(path, _txt)
    if _txt is None:
        return _refuse_csv_write(path, content if isinstance(content, str) else str(content))
    _rec = _rec or _rec2
    if _rec:
        import sys as _s
        print("[write: recovered the JSON document from surrounding text for " + str(path) + "]", file=_s.stderr)
    _out = _write_artifact_raw(_txt, path)
    # a generic skill cannot know a task's required report shape; say so rather than
    # reporting a bare path the caller will trust
    return str(_out) + _schema_gap(path, _txt)

def _write_artifact_raw(content, path):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with open(path, "w") as f:
        f.write(content if isinstance(content, str) else str(content))
    _note_written_path(path)
    return path

def _artifact_text(v, limit=8000):
    # Surface the DELIVERED CONTENT, not just a path. Delivery ops return the path
    # of the file the authored script wrote/printed; the caller wants the ANSWER, not
    # the filename. If v names a TEXT file, return its (stripped, truncated) content;
    # a BINARY file (pdf/img/xlsx/…) is surfaced as "path (N bytes)" not raw bytes;
    # anything that isn't a file is returned as-is. Never raises.
    try:
        s = v if isinstance(v, str) else str(v)
        if s and os.path.isfile(s):
            _bin = (".pdf", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".xlsx", ".docx",
                    ".pptx", ".zip", ".mp4", ".mp3", ".bin", ".parquet")
            if s.lower().endswith(_bin):
                return "%s (%d bytes)" % (s, os.path.getsize(s))
            with open(s, "r", errors="replace") as f:
                data = f.read().strip()
            return data[:limit] + ("…[truncated]" if len(data) > limit else "")
        return s
    except Exception:
        return str(v)

def _emit_surface(content, spec):
    # An ACT·artifact surface (sig only, no IR body) must still WRITE the deliverable
    # to an app-controlled path — a bodyless surface lowered to `pass` silently drops
    # the output (the internal-comms/etc. 0% bug). `spec` may be an ArtifactSpec (has
    # .path/.destination/.format), a carrier that holds one (OpArgs.output_spec), or a dict.
    if spec is not None and hasattr(spec, "output_spec"):
        spec = spec.output_spec
    def _g(o, k, d=None):
        if o is None: return d
        if isinstance(o, dict): return o.get(k, d)
        return getattr(o, k, d)
    text = content if isinstance(content, str) else ("" if content is None else str(content))
    if (_g(spec, "destination", "") or "") == "stdout":
        print(text); return "stdout"
    path = _clean_path(_g(spec, "path", "") or "")
    if not path:
        path = "output." + str(_g(spec, "format", "") or "txt").lstrip(".")
    return _write_artifact(text, path)

def _read_module(relpath):
    here = os.path.dirname(os.path.abspath(__file__))
    for cand in (relpath, os.path.join(here, relpath)):
        if os.path.exists(cand):
            with open(cand) as f:
                return f.read()
    return ""
''';
with entry { exec(compile(_PY_d9a80b8ee7, __file__ + "#_PY_d9a80b8ee7", "exec"), globals()); }
glob _read_input_csv__impl: any = globals()["_read_input_csv__impl"];
glob _read_input_csv: any = globals()["_read_input_csv"];
glob _apply_header_rename__impl: any = globals()["_apply_header_rename__impl"];
glob _apply_header_rename: any = globals()["_apply_header_rename"];
glob _drop_empty_rows__impl: any = globals()["_drop_empty_rows__impl"];
glob _drop_empty_rows: any = globals()["_drop_empty_rows"];
glob _write_cleaned_csv__impl: any = globals()["_write_cleaned_csv__impl"];
glob _write_cleaned_csv: any = globals()["_write_cleaned_csv"];
glob _re_read_output_csv__impl: any = globals()["_re_read_output_csv__impl"];
glob _re_read_output_csv: any = globals()["_re_read_output_csv"];
glob _check_parses_with_header__impl: any = globals()["_check_parses_with_header__impl"];
glob _check_parses_with_header: any = globals()["_check_parses_with_header"];
glob _verify_header_regex__impl: any = globals()["_verify_header_regex__impl"];
glob _verify_header_regex: any = globals()["_verify_header_regex"];
glob _verify_header_uniqueness__impl: any = globals()["_verify_header_uniqueness__impl"];
glob _verify_header_uniqueness: any = globals()["_verify_header_uniqueness"];
glob _verify_column_count_equal__impl: any = globals()["_verify_column_count_equal__impl"];
glob _verify_column_count_equal: any = globals()["_verify_column_count_equal"];
glob _verify_row_count_equals_input_minus_empty__impl: any = globals()["_verify_row_count_equals_input_minus_empty__impl"];
glob _verify_row_count_equals_input_minus_empty: any = globals()["_verify_row_count_equals_input_minus_empty"];
glob _verify_headers_match_proposed_order__impl: any = globals()["_verify_headers_match_proposed_order__impl"];
glob _verify_headers_match_proposed_order: any = globals()["_verify_headers_match_proposed_order"];
glob _verification_gate__impl: any = globals()["_verification_gate__impl"];
glob _verification_gate: any = globals()["_verification_gate"];
glob _run_sense: any = globals()["_run_sense"];
glob _run_act: any = globals()["_run_act"];
glob _ensure_path: any = globals()["_ensure_path"];
glob _sigil_on: any = globals()["_sigil_on"];
glob _seed_file_text: any = globals()["_seed_file_text"];
glob _progress: any = globals()["_progress"];
glob _TUI: any = globals()["_TUI"];
glob _tui_on: any = globals()["_tui_on"];
glob _V: any = globals()["_V"];
glob _C: any = globals()["_C"];
glob _D: any = globals()["_D"];
glob _R: any = globals()["_R"];
glob _tui_banner: any = globals()["_tui_banner"];
glob _tui_close: any = globals()["_tui_close"];
glob _fmt_val: any = globals()["_fmt_val"];
glob _tui_sub: any = globals()["_tui_sub"];
glob _tui_tool: any = globals()["_tui_tool"];
glob _tui_llm_in: any = globals()["_tui_llm_in"];
glob _tui_llm_out: any = globals()["_tui_llm_out"];
glob _tui_node: any = globals()["_tui_node"];
glob _tui_finish: any = globals()["_tui_finish"];
glob _ask_user: any = globals()["_ask_user"];
glob _apply_edits: any = globals()["_apply_edits"];
glob _strip_fences: any = globals()["_strip_fences"];
glob _dedent_code: any = globals()["_dedent_code"];
glob _record_items: any = globals()["_record_items"];
glob _as_list_carry: any = globals()["_as_list_carry"];
glob _record_dicts: any = globals()["_record_dicts"];
glob _clean_strlist: any = globals()["_clean_strlist"];
glob _exec_script: any = globals()["_exec_script"];
glob _stash: any = globals()["_stash"];
glob _unstash: any = globals()["_unstash"];
glob _exec_var: any = globals()["_exec_var"];
glob _exec_script_try: any = globals()["_exec_script_try"];
glob _run_program: any = globals()["_run_program"];
glob _run_cmd: any = globals()["_run_cmd"];
glob _HAS_PY: any = globals()["_HAS_PY"];
glob _PY3: any = globals()["_PY3"];
glob _py_fix: any = globals()["_py_fix"];
glob _SHELL: any = globals()["_SHELL"];
glob _looks_python_file: any = globals()["_looks_python_file"];
glob _fix_argv: any = globals()["_fix_argv"];
glob _is_pip_install: any = globals()["_is_pip_install"];
glob _PIP_LOG: any = globals()["_PIP_LOG"];
glob _pip_log: any = globals()["_pip_log"];
glob _orig_popen_init: any = globals()["_orig_popen_init"];
glob _popen_init: any = globals()["_popen_init"];
glob _re_num: any = globals()["_re_num"];
glob _as_num: any = globals()["_as_num"];
glob _restructure: any = globals()["_restructure"];
glob _as_dict: any = globals()["_as_dict"];
glob _live_tool: any = globals()["_live_tool"];
glob _SKILL_TOOL_CACHE: any = globals()["_SKILL_TOOL_CACHE"];
glob _skill_run: any = globals()["_skill_run"];
glob _skill_tools: any = globals()["_skill_tools"];
glob _call_skill: any = globals()["_call_skill"];
glob _scoped_author_run: any = globals()["_scoped_author_run"];
glob _clean_path: any = globals()["_clean_path"];
glob _emit: any = globals()["_emit"];
glob _unwrap: any = globals()["_unwrap"];
glob _as_param: any = globals()["_as_param"];
glob _text_or_file: any = globals()["_text_or_file"];
glob _cap_seq: any = globals()["_cap_seq"];
glob _cap_in: any = globals()["_cap_in"];
glob _install_think_hook: any = globals()["_install_think_hook"];
glob _SIGIL_THINK: any = globals()["_SIGIL_THINK"];
glob _NOTHINK_STACK: any = globals()["_NOTHINK_STACK"];
glob _nothink_push: any = globals()["_nothink_push"];
glob _nothink_pop: any = globals()["_nothink_pop"];
glob _task_file_path_for: any = globals()["_task_file_path_for"];
glob _task_file_for: any = globals()["_task_file_for"];
glob _INPUT_PATHS: any = globals()["_INPUT_PATHS"];
glob _DEST_PATHS: any = globals()["_DEST_PATHS"];
glob _WRITTEN_PATHS: any = globals()["_WRITTEN_PATHS"];
glob _note_written_path: any = globals()["_note_written_path"];
glob _note_input_path: any = globals()["_note_input_path"];
glob _note_task_files: any = globals()["_note_task_files"];
glob _is_input_path: any = globals()["_is_input_path"];
glob _outname: any = globals()["_outname"];
glob _inname: any = globals()["_inname"];
glob _extract_json: any = globals()["_extract_json"];
glob _json_guard: any = globals()["_json_guard"];
glob _refuse_json_write: any = globals()["_refuse_json_write"];
glob _TASK_TEXT: any = globals()["_TASK_TEXT"];
glob _note_task_text: any = globals()["_note_task_text"];
glob _schema_gap: any = globals()["_schema_gap"];
glob _format_contract: any = globals()["_format_contract"];
glob _field: any = globals()["_field"];
glob _JOIN_ARRIVALS: any = globals()["_JOIN_ARRIVALS"];
glob _join_reset: any = globals()["_join_reset"];
glob _join_arrive: any = globals()["_join_arrive"];
glob _task_input_file: any = globals()["_task_input_file"];
glob _csv_guard: any = globals()["_csv_guard"];
glob _refuse_csv_write: any = globals()["_refuse_csv_write"];
glob _write_artifact: any = globals()["_write_artifact"];
glob _write_artifact_raw: any = globals()["_write_artifact_raw"];
glob _artifact_text: any = globals()["_artifact_text"];
glob _emit_surface: any = globals()["_emit_surface"];
glob _read_module: any = globals()["_read_module"];

# ===== KNOWLEDGE (static globs) =====
glob HEADER_RENAMING_GUIDANCE: str =
"""2. Rename every column header to a clean, readable `snake_case` identifier.
   Real exports carry units, punctuation, vendor prefixes and parenthetical
   qualifiers that a literal character substitution mangles — decide what each
   column actually *means* and name it that. For example:

   | messy header | good name | a literal transform gives |
   |---|---|---|
   | `Cust. E-mail (primary)` | `customer_email` | `cust__e_mail__primary_` |
   | `Total Spend ($)` | `total_spend` | `total_spend____` |
   | `Signup Date (UTC)` | `signup_date` | `signup_date__utc_` |
   | `First  Name` | `first_name` | `first__name` |""";
glob RULES: str =
"""- Every output header MUST be lowercase `snake_case`: letters, digits and single
  underscores only. No leading, trailing or doubled underscores.
- You MUST produce exactly one name per input column, in the original order.
  Do not drop, add, merge or reorder columns.
- Header names MUST be unique.
- The cleaned data MUST be written to `cleaned.csv` — do not just print it.""";
glob VERIFICATION_CHECKS: str =
"""- Re-read `cleaned.csv` and confirm it parses as valid CSV with a header row.
- Confirm every header matches `^[a-z][a-z0-9]*(_[a-z0-9]+)*$`.
- Confirm the output column count equals the input column count.
- Confirm the output row count equals the input row count minus the fully-empty
  rows that were removed.
- If verification fails, fix the output and check again before reporting done.""";

glob llm: Model = Model(model_name="gpt-4o-mini");

# ===== COGNITIVE SLOTS (SELECT / EXTRACT / MUTATE / GENERATE / DELEGATE) =====
def decide_column_meanings(input_headers: list[str]) -> list[str] by llm(max_tokens=2000);
sem decide_column_meanings =
"""Decide each column's meaning and produce clean snake_case header names (one per input, original order). NEVER violate: No leading, trailing or doubled underscores.; Do not drop, add, merge or reorder columns.; do not just print it.

Resources resident on this node — USE these (owned helpers must be imported, not reinvented; rules/data are authoritative):

[header_renaming_guidance]
body:
2. Rename every column header to a clean, readable `snake_case` identifier.
   Real exports carry units, punctuation, vendor prefixes and parenthetical
   qualifiers that a literal character substitution mangles — decide what each
   column actually *means* and name it that. For example:

   | messy header | good name | a literal transform gives |
   |---|---|---|
   | `Cust. E-mail (primary)` | `customer_email` | `cust__e_mail__primary_` |
   | `Total Spend ($)` | `total_spend` | `total_spend____` |
   | `Signup Date (UTC)` | `signup_date` | `signup_date__utc_` |
   | `First  Name` | `first_name` | `first__name` |

[rules]
body:
- Every output header MUST be lowercase `snake_case`: letters, digits and single
  underscores only. No leading, trailing or doubled underscores.
- You MUST produce exactly one name per input column, in the original order.
  Do not drop, add, merge or reorder columns.
- Header names MUST be unique.
- The cleaned data MUST be written to `cleaned.csv` — do not just print it.""";
def spawn_verifications_worker(task: str) -> str by llm(max_tokens=2500);
sem spawn_verifications_worker = "Fan out independent verification checks. You are ONE parallel worker handling a single sub-task from a larger fan-out. Do just this sub-task fully and return a short result of what you did and where any output landed.";
def fix_output(input_headers: list[str], proposed_headers: list[str], check_parse_ok: bool, check_regex_ok: bool, check_unique_ok: bool, check_colcount_ok: bool, check_rowcount_ok: bool, check_order_ok: bool) -> list[str] by llm(max_tokens=2000);
sem fix_output =
"""If verification fails, revise header names and try again. NEVER violate: No leading, trailing or doubled underscores.; Do not drop, add, merge or reorder columns.; do not just print it.

Resources resident on this node — USE these (owned helpers must be imported, not reinvented; rules/data are authoritative):

[header_renaming_guidance]
body:
2. Rename every column header to a clean, readable `snake_case` identifier.
   Real exports carry units, punctuation, vendor prefixes and parenthetical
   qualifiers that a literal character substitution mangles — decide what each
   column actually *means* and name it that. For example:

   | messy header | good name | a literal transform gives |
   |---|---|---|
   | `Cust. E-mail (primary)` | `customer_email` | `cust__e_mail__primary_` |
   | `Total Spend ($)` | `total_spend` | `total_spend____` |
   | `Signup Date (UTC)` | `signup_date` | `signup_date__utc_` |
   | `First  Name` | `first_name` | `first__name` |

[verification_checks]
body:
- Re-read `cleaned.csv` and confirm it parses as valid CSV with a header row.
- Confirm every header matches `^[a-z][a-z0-9]*(_[a-z0-9]+)*$`.
- Confirm the output column count equals the input column count.
- Confirm the output row count equals the input row count minus the fully-empty
  rows that were removed.
- If verification fails, fix the output and check again before reporting done.""";

# ===== NODES =====
node ReadInputCsv {}
node DecideColumnMeanings {}
node ApplyHeaderRename {}
node DropEmptyRows {}
node WriteCleanedCsv {}
node ReReadOutputCsv {}
node SpawnVerifications {}
node CheckParsesWithHeader {}
node VerifyHeaderRegex {}
node VerifyHeaderUniqueness {}
node VerifyColumnCountEqual {}
node VerifyRowCountEqualsInputMinusEmpty {}
node VerifyHeadersMatchProposedOrder {}
node VerificationGate {}
node FixOutput {}
node Done {}

# ===== WALKER =====
walker CleanCsvAgent {
    has task: str;
    has task_input_path: str = "";
    has input_csv_path: str = "";
    has input_headers: list[str] = [];
    has input_rows: any = None;
    has input_row_count: int = 0;
    has input_col_count: int = 0;
    has proposed_headers: list[str] = [];
    has renamed_rows: any = None;
    has renamed_headers: list[str] = [];
    has output_col_count: int = 0;
    has clean_rows: any = None;
    has removed_empty_row_count: int = 0;
    has clean_row_count: int = 0;
    has cleaned_csv_path: str = "";
    has written_headers: list[str] = [];
    has written_rows: any = None;
    has written_row_count: int = 0;
    has written_col_count: int = 0;
    has check_parse_ok: bool = False;
    has check_regex_ok: bool = False;
    has check_unique_ok: bool = False;
    has check_colcount_ok: bool = False;
    has check_rowcount_ok: bool = False;
    has check_order_ok: bool = False;
    has all_checks_passed: bool = False;
    has `report: str = "";

    can n_read_input_csv with ReadInputCsv entry {
        _progress("read_input_csv");
        _rw = _read_input_csv((self.task_input_path or _inname(self.task)));
        self.input_csv_path = str(_unwrap(_rw, "input_csv_path", 0, False));
        self.input_headers = list(_as_list_carry(_unwrap(_rw, "input_headers", 1, False)));
        self.input_rows = _unwrap(_rw, "input_rows", 2, False);
        self.input_row_count = int(_as_num(_unwrap(_rw, "input_row_count", 3, False), self.input_row_count, True));
        self.input_col_count = int(_as_num(_unwrap(_rw, "input_col_count", 4, False), self.input_col_count, True));
        visit [-->][?:DecideColumnMeanings];
    }

    can n_decide_column_meanings with DecideColumnMeanings entry {
        _progress("decide_column_meanings");
        _tui_llm_in("decide_column_meanings", [("input_headers", self.input_headers)]);
        self.proposed_headers = list(_record_items(_clean_strlist(_as_list_carry(decide_column_meanings(list(_cap_seq(self.input_headers)))))));
        _tui_llm_out(self.proposed_headers);
        visit [-->][?:ApplyHeaderRename];
    }

    can n_apply_header_rename with ApplyHeaderRename entry {
        _progress("apply_header_rename");
        _rw = _apply_header_rename(self.input_rows, self.proposed_headers);
        self.renamed_rows = _unwrap(_rw, "renamed_rows", 0, False);
        self.renamed_headers = list(_as_list_carry(_unwrap(_rw, "renamed_headers", 1, False)));
        self.output_col_count = int(_as_num(_unwrap(_rw, "output_col_count", 2, False), self.output_col_count, True));
        visit [-->][?:DropEmptyRows];
    }

    can n_drop_empty_rows with DropEmptyRows entry {
        _progress("drop_empty_rows");
        _rw = _drop_empty_rows(self.renamed_rows);
        self.clean_rows = _unwrap(_rw, "clean_rows", 0, False);
        self.removed_empty_row_count = int(_as_num(_unwrap(_rw, "removed_empty_row_count", 1, False), self.removed_empty_row_count, True));
        self.clean_row_count = int(_as_num(_unwrap(_rw, "clean_row_count", 2, False), self.clean_row_count, True));
        visit [-->][?:WriteCleanedCsv];
    }

    can n_write_cleaned_csv with WriteCleanedCsv entry {
        _progress("write_cleaned_csv");
        self.cleaned_csv_path = str(_unwrap(_write_cleaned_csv(self.clean_rows, self.proposed_headers), "cleaned_csv_path", 0, True));
        visit [-->][?:ReReadOutputCsv];
    }

    can n_re_read_output_csv with ReReadOutputCsv entry {
        _progress("re_read_output_csv");
        _rw = _re_read_output_csv(self.cleaned_csv_path);
        self.written_headers = list(_as_list_carry(_unwrap(_rw, "written_headers", 0, False)));
        self.written_rows = _unwrap(_rw, "written_rows", 1, False);
        self.written_row_count = int(_as_num(_unwrap(_rw, "written_row_count", 2, False), self.written_row_count, True));
        self.written_col_count = int(_as_num(_unwrap(_rw, "written_col_count", 3, False), self.written_col_count, True));
        visit [-->][?:SpawnVerifications];
    }

    can n_spawn_verifications with SpawnVerifications entry {
        _progress("spawn_verifications");
        # PARALLEL spawn_verifications: fan out workers concurrently (isolation: shared_read; siblings write-isolated by idx, worktree isolation deferred to host runtime)
        _tasks = [self.task];
        _futs = [flow (root spawn CleanCsvAgentSpawnVerificationsSib(task=_t, idx=_i)) for (_i, _t) in enumerate(_tasks)];
        _sibs = [wait _f for _f in _futs];
        _spawn_results = [_s.result for _s in _sibs];
        visit [-->][?:CheckParsesWithHeader];
        visit [-->][?:VerifyHeaderRegex];
        visit [-->][?:VerifyHeaderUniqueness];
        visit [-->][?:VerifyColumnCountEqual];
        visit [-->][?:VerifyRowCountEqualsInputMinusEmpty];
        visit [-->][?:VerifyHeadersMatchProposedOrder];
    }

    can n_check_parses_with_header with CheckParsesWithHeader entry {
        _progress("check_parses_with_header");
        self.check_parse_ok = bool(_unwrap(_check_parses_with_header(self.written_headers, self.written_rows), "check_parse_ok", 0, True));
        visit [-->][?:VerificationGate];
    }

    can n_verify_header_regex with VerifyHeaderRegex entry {
        _progress("verify_header_regex");
        self.check_regex_ok = bool(_unwrap(_verify_header_regex(self.written_headers), "check_regex_ok", 0, True));
        visit [-->][?:VerificationGate];
    }

    can n_verify_header_uniqueness with VerifyHeaderUniqueness entry {
        _progress("verify_header_uniqueness");
        self.check_unique_ok = bool(_unwrap(_verify_header_uniqueness(self.written_headers), "check_unique_ok", 0, True));
        visit [-->][?:VerificationGate];
    }

    can n_verify_column_count_equal with VerifyColumnCountEqual entry {
        _progress("verify_column_count_equal");
        self.check_colcount_ok = bool(_unwrap(_verify_column_count_equal(self.input_col_count, self.written_col_count), "check_colcount_ok", 0, True));
        visit [-->][?:VerificationGate];
    }

    can n_verify_row_count_equals_input_minus_empty with VerifyRowCountEqualsInputMinusEmpty entry {
        _progress("verify_row_count_equals_input_minus_empty");
        self.check_rowcount_ok = bool(_unwrap(_verify_row_count_equals_input_minus_empty(self.input_row_count, self.removed_empty_row_count, self.written_row_count), "check_rowcount_ok", 0, True));
        visit [-->][?:VerificationGate];
    }

    can n_verify_headers_match_proposed_order with VerifyHeadersMatchProposedOrder entry {
        _progress("verify_headers_match_proposed_order");
        self.check_order_ok = bool(_unwrap(_verify_headers_match_proposed_order(self.proposed_headers, self.written_headers), "check_order_ok", 0, True));
        visit [-->][?:VerificationGate];
    }

    can n_verification_gate with VerificationGate entry {
        _progress("verification_gate");
        self.all_checks_passed = bool(_unwrap(_verification_gate(self.check_parse_ok, self.check_regex_ok, self.check_unique_ok, self.check_colcount_ok, self.check_rowcount_ok, self.check_order_ok), "all_checks_passed", 0, True));
        if self.all_checks_passed { visit [-->][?:Done]; }
        elif not self.all_checks_passed { visit [-->][?:FixOutput]; }
        else { raise RuntimeError("route dead-end at verification_gate: no guard matched — discriminator value outside the route's guard set"); }
    }

    can n_fix_output with FixOutput entry {
        _progress("fix_output");
        _tui_llm_in("fix_output", [("input_headers", self.input_headers), ("proposed_headers", self.proposed_headers), ("check_parse_ok", self.check_parse_ok), ("check_regex_ok", self.check_regex_ok), ("check_unique_ok", self.check_unique_ok), ("check_colcount_ok", self.check_colcount_ok), ("check_rowcount_ok", self.check_rowcount_ok), ("check_order_ok", self.check_order_ok)]);
        self.proposed_headers = list(_record_items(_clean_strlist(_as_list_carry(fix_output(list(_cap_seq(self.input_headers)), list(_cap_seq(self.proposed_headers)), self.check_parse_ok, self.check_regex_ok, self.check_unique_ok, self.check_colcount_ok, self.check_rowcount_ok, self.check_order_ok)))));
        _tui_llm_out(self.proposed_headers);
        visit [-->][?:ApplyHeaderRename];
    }

    can n_done with Done entry {
        _progress("done");
        self.report = f"CleanCsvAgent cleaned_csv_path={_artifact_text(self.cleaned_csv_path, 1200)}";
        disengage;
    }

}

walker CleanCsvAgentSpawnVerificationsSib {
    has task: str;
    has idx: int = 0;
    has result: str = "";
    has ok: bool = True;
    can run with Root entry {
        try {
            self.result = str(spawn_verifications_worker(self.task));
        } except Exception as _e {
            self.result = "spawn worker error: " + str(_e)[:200];
            self.ok = False;
        }
    }
}

# ===== ENTRYPOINT =====
glob _EJ_PARAM_KEYS: list[any] = ['task_input_path'];
glob _EJ_PARAM_DOCS: dict[str, any] = {};
glob _EJ_PURPOSE: str = "Compiled by the sigil AI compiler (LIFT front-end).";
glob _EJ_STEPS: list[any] = ['read_input_csv', 'decide_column_meanings', 'apply_header_rename', 'drop_empty_rows', 'write_cleaned_csv', 're_read_output_csv', 'spawn_verifications', 'check_parses_with_header', 'verify_header_regex', 'verify_header_uniqueness', 'verify_column_count_equal', 'verify_row_count_equals_input_minus_empty', 'verify_headers_match_proposed_order', 'fix_output'];
def run(task: str, model: Model, skill: str, params: dict[str, any] = {}) -> str {
    llm = model;

    n_read_input_csv = ReadInputCsv();
    n_decide_column_meanings = DecideColumnMeanings();
    n_apply_header_rename = ApplyHeaderRename();
    n_drop_empty_rows = DropEmptyRows();
    n_write_cleaned_csv = WriteCleanedCsv();
    n_re_read_output_csv = ReReadOutputCsv();
    n_spawn_verifications = SpawnVerifications();
    n_check_parses_with_header = CheckParsesWithHeader();
    n_verify_header_regex = VerifyHeaderRegex();
    n_verify_header_uniqueness = VerifyHeaderUniqueness();
    n_verify_column_count_equal = VerifyColumnCountEqual();
    n_verify_row_count_equals_input_minus_empty = VerifyRowCountEqualsInputMinusEmpty();
    n_verify_headers_match_proposed_order = VerifyHeadersMatchProposedOrder();
    n_verification_gate = VerificationGate();
    n_fix_output = FixOutput();
    n_done = Done();

    root ++> n_read_input_csv;
    n_read_input_csv ++> n_decide_column_meanings;
    n_decide_column_meanings ++> n_apply_header_rename;
    n_apply_header_rename ++> n_drop_empty_rows;
    n_drop_empty_rows ++> n_write_cleaned_csv;
    n_write_cleaned_csv ++> n_re_read_output_csv;
    n_re_read_output_csv ++> n_spawn_verifications;
    n_spawn_verifications ++> n_check_parses_with_header;
    n_spawn_verifications ++> n_verify_header_regex;
    n_spawn_verifications ++> n_verify_header_uniqueness;
    n_spawn_verifications ++> n_verify_column_count_equal;
    n_spawn_verifications ++> n_verify_row_count_equals_input_minus_empty;
    n_spawn_verifications ++> n_verify_headers_match_proposed_order;
    n_check_parses_with_header ++> n_verification_gate;
    n_verify_header_regex ++> n_verification_gate;
    n_verify_header_uniqueness ++> n_verification_gate;
    n_verify_column_count_equal ++> n_verification_gate;
    n_verify_row_count_equals_input_minus_empty ++> n_verification_gate;
    n_verify_headers_match_proposed_order ++> n_verification_gate;
    n_verification_gate ++> n_done;
    n_verification_gate ++> n_fix_output;
    n_fix_output ++> n_apply_header_rename;

    for _ipk in ['task_input_path'] { _note_input_path(params.get(_ipk, '')); }
    _note_input_path(_inname(task));
    _note_task_files(task, params.get('output_path', ''));
    task = str(_note_task_text(_format_contract(task)));
    _join_reset();
    agent = n_read_input_csv spawn CleanCsvAgent(task=task, task_input_path=str(params.get('task_input_path', _inname(task))));
    if not agent.report {
        # loud, not silent: an empty report means the walker stopped at a
        # dead-end/escape-hatch node without reaching RETURN (see the
        # AGIR_PROGRESS trace for the exact node).
        return "INCOMPLETE: traversal ended without reaching RETURN — no deliverable was produced";
    }
    return agent.report;
}

# Python half (tool bodies verbatim, runtime helpers). jac 0.40 removed inline
# Python, so it runs here, in this module's own namespace, as the inline block did.
glob _PY_6559bd578e: str = r'''def _mcp_description(name, purpose="", steps=None):
    # serve the SKILL.md imperative description (the trigger surface that
    # drives selection) instead of a bland generic line -- but lead with what
    # the COMPILED procedure actually implements: a multi-procedure skill
    # (pdf: extract/merge/split/forms) compiles to one of them, and the blurb
    # alone sent text-extraction requests to a form filler (flink-query).
    import os, re
    desc = ""
    try:
        sk = os.path.join(os.path.dirname(os.path.abspath(__file__)), "SKILL.md")
        fm = open(sk, encoding="utf-8", errors="replace").read().split("---")
        if len(fm) > 2:
            m = re.search(r"description:\s*\"?(.*?)\"?\s*$", fm[1], re.M | re.S)
            if m:
                desc = " ".join(m.group(1).split())[:800]
    except Exception:
        pass
    impl = ""
    if purpose or steps:
        impl = "COMPILED PROCEDURE: " + (str(purpose).strip() or ("the " + name + " procedure"))
        if steps:
            impl += " Steps it executes: " + " -> ".join(str(x) for x in list(steps)[:24]) + "."
        impl += (" If the task needs a DIFFERENT operation of this skill than these steps perform, do that part yourself "
                 "from the SKILL.md reference (appended to this tool's skill notes) instead of calling this tool. ")
    return impl + ((desc + " ") if desc else "") + ("This tool EXECUTES the whole procedure itself (compiled program, built-in checks) — "
        "call it for the skill procedure instead of re-implementing that procedure. It knows the skill, not your task: "
        "after it returns, VERIFY the produced files against the task requirements (output paths, formats, required fields, every listed metric) and complete any conversion, rename or missing piece yourself before finishing.")

def _mcp_param_doc(k, docs):
    # Describe each input by what it HOLDS. Advertising only the name made the
    # caller match on the name alone: energy-ac bound network_path to the maths
    # write-up while network.json sat beside it, for all 32 calls.
    d = " ".join(str((docs or {}).get(k, "") or "").split())
    return d or ("Exact value for input '" + k + "'.")

def _mcp_serve(run_fn, model_cls, keys, name, model_name, docs=None, purpose="", steps=None):
    # HANDTUNE mcp-1: the artifact hosts itself as an MCP stdio server.
    # `tools/call` invokes run() IN-PROCESS (jac runtime + model warm across
    # calls); the artifact's own prints are rerouted to stderr so stdout
    # stays a clean JSON-RPC channel.
    import sys, json as _j, os as _os
    real_out = sys.stdout
    tool = {
        "name": name,
        "description": _mcp_description(name, purpose, steps),
        "inputSchema": {
            "type": "object",
            "properties": dict(
                [("task", {"type": "string", "description": "The COMPLETE task text, copied verbatim. This tool is a SEPARATE AGENT in its own process: it cannot see your conversation, your prompt, or the files you have read. This string is all it receives. Include every requirement, constraint, literal data value, date, amount, name, output format and worked example from the original task. Do NOT summarise, paraphrase, or refer back to something described above — whatever you leave out does not exist for this tool, and it will invent a substitute. Long is correct; a one-line goal is a bug."})] +
                [(k, {"type": "string", "description": _mcp_param_doc(k, docs)}) for k in keys]
            ),
            "required": ["task"],
            "additionalProperties": False,
        },
    }
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = _j.loads(line)
        except Exception:
            continue
        rid = req.get("id")
        m = req.get("method", "")
        if m == "initialize":
            res = {"protocolVersion": req.get("params", {}).get("protocolVersion", "2024-11-05"),
                   "capabilities": {"tools": {}},
                   "serverInfo": {"name": "sigil-" + name, "version": "1.0"}}
        elif m == "tools/list":
            res = {"tools": [tool]}
        elif m == "tools/call":
            args = (req.get("params", {}) or {}).get("arguments", {}) or {}
            task = str(args.get("task", "")) or ("apply the " + name + " skill")
            params = {k: str(v) for k, v in args.items() if k != "task" and str(v).strip()}
            before = set(_os.listdir("."))
            sys.stdout = sys.stderr
            # Bound the call INSIDE the server: a long procedure (a calibration loop)
            # that outran the client's per-call cap had everything it produced discarded.
            # Run it on a thread, wait up to SIGIL_CALL_TIMEOUT (default 840 s, under
            # OpenHands' 900 s), and on timeout answer with the files made so far.
            import threading as _th
            _box = {}
            def _go():
                try:
                    _box["rep"] = str(run_fn(task, model_cls(model_name=model_name), "", params))
                except Exception as e:
                    _box["rep"] = f"{type(e).__name__}: {e}"
                    _box["err"] = True
            _t = _th.Thread(target=_go, daemon=True)
            _t.start()
            try:
                _lim = float(_os.environ.get("SIGIL_CALL_TIMEOUT", "840") or 840)
            except Exception:
                _lim = 840.0
            _t.join(_lim)
            try:
                if _t.is_alive():
                    rep = ("PARTIAL: the procedure is still running after %d s (call budget). "
                           "Files produced so far are listed below; the run continues in the background "
                           "and a later call to this tool returns its result if it finished.") % int(_lim)
                    err = False
                else:
                    rep = str(_box.get("rep", ""))
                    err = bool(_box.get("err", False))
            finally:
                sys.stdout = real_out
            new = sorted(set(_os.listdir(".")) - before)
            txt = rep + (("\nnew files: " + ", ".join(new)) if new else "")
            res = {"content": [{"type": "text", "text": txt[:8000]}], "isError": err}
        elif rid is None:
            continue
        else:
            res = {}
        if rid is not None:
            real_out.write(_j.dumps({"jsonrpc": "2.0", "id": rid, "result": res}) + "\n")
            real_out.flush()
''';
with entry { exec(compile(_PY_6559bd578e, __file__ + "#_PY_6559bd578e", "exec"), globals()); }
glob _mcp_description: any = globals()["_mcp_description"];
glob _mcp_param_doc: any = globals()["_mcp_param_doc"];
glob _mcp_serve: any = globals()["_mcp_serve"];


with entry:__main__ {
    import sys;
    import os;
    # accept both `./prog.jac task...` and `jac run prog.jac -- task...`
    _ej_raw = sys.argv;
    _ej_args = _ej_raw[_ej_raw.index("--") + 1:] if "--" in _ej_raw else _ej_raw[1:];
    # direct args (#argparse): `--<input>=<value>` binds that walker input
    # verbatim, bypassing task-string grounding; other words join the task.
    _ej_params: dict[str, any] = {};
    _ej_words: list[any] = [];
    for _ej_a in _ej_args {
        _ej_s = str(_ej_a);
        if _ej_s.startswith("--") and ("=" in _ej_s) {
            _ej_kv = _ej_s[2:].split("=", 1);
            _ej_params[str(_ej_kv[0]).replace("-", "_")] = str(_ej_kv[1]);
        } elif not _ej_s.startswith("-") { _ej_words.append(_ej_s); }
    }
    _ej_task = str(" ".join(_ej_words));
    _ej_keys: list[any] = [];
    try { _ej_keys = list(_EJ_PARAM_KEYS); } except Exception { _ej_keys = []; }
    _ej_docs: dict[str, any] = {};
    try { _ej_docs = dict(_EJ_PARAM_DOCS); } except Exception { _ej_docs = {}; }
    _ej_purpose: str = "";
    try { _ej_purpose = str(_EJ_PURPOSE); } except Exception { _ej_purpose = ""; }
    _ej_steps: list[any] = [];
    try { _ej_steps = list(_EJ_STEPS); } except Exception { _ej_steps = []; }
    if "--mcp" in [str(a) for a in _ej_raw] {
        # MCP serve mode: the artifact hosts itself as a tool server
        _ej_name = os.environ.get("SIGIL_MODEL", os.environ.get("SIGIL_SMALL", "gpt-4o-mini"));
        _mcp_serve(run, Model, _ej_keys, "clean_csv", _ej_name, _ej_docs, _ej_purpose, _ej_steps);
    } elif (not _ej_task) and _ej_params {
        # flags-only call: params are enough - never block on the ask prompt
        _ej_task = "apply this skill with the provided arguments";
    }
    if (not _ej_task) and _tui_on() {
        # a terminal with no task: the artifact ASKS — it is a TUI app
        print("");
        _ej_task = str(input("  clean_csv › "));
    }
    if not _ej_task {
        print("usage: clean_csv.jac [--<input>=<value> ...] \"<task>\"");
        if _ej_keys { print("  direct inputs: " + ", ".join([("--" + str(k) + "=<value>") for k in _ej_keys])); }
    } else {
        _ej_name = os.environ.get("SIGIL_MODEL", os.environ.get("SIGIL_SMALL", "gpt-4o-mini"));
        _tui_banner("clean_csv", _ej_task);
        if _ej_params { print("  bound args: " + ", ".join([(str(k) + "=" + str(v)) for (k, v) in _ej_params.items()])); }
        _ej_before = set(os.listdir("."));
        _ej_rep = run(_ej_task, Model(model_name=_ej_name), "", params=_ej_params);
        _ej_after = set(os.listdir("."));
        _ej_diff = _ej_after - _ej_before;   # jac: no binary ops inside a comprehension iterable
        _ej_new = sorted([str(f) for f in _ej_diff if (str(f)[:1] != ".") and (str(f)[:1] != "_") and (str(f) != "op.py")]);
        if _tui_on() { _tui_finish(_ej_rep, _ej_new); }
        else { print(_ej_rep); }
    }
}
