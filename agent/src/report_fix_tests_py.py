"""Python half of report_fix_tests.jac.

This was an inline ::py:: block until jac 0.40 removed inline Python; it moved
here verbatim and the .jac module imports what it uses."""

import os, sys, subprocess as _subprocess, tempfile

def _asset_checks():
    here = os.path.dirname(os.path.abspath(__file__))
    src = open(os.path.join(here, "..", "..", "compiler", "src", "compiler", "mechanical", "assets", "osp_runtime.py.txt")).read()
    ns = {"os": os, "sys": sys, "_subprocess": _subprocess}
    exec(src, ns)
    exec_script = ns["_exec_script"]
    artifact_text = ns["_artifact_text"]
    cwd = os.getcwd()
    d = tempfile.mkdtemp()
    os.chdir(d)
    try:
        # a print-based script (the case that used to be dropped)
        path = exec_script("print('alice@acme.io, bob@globex.com, team@initech.co')")
        stdout_text = artifact_text(path)
        # a plain string is passed through untouched
        passthrough = artifact_text("plain string, not a path")
        # a binary artifact is summarised, never dumped as bytes
        with open("chart.png", "wb") as f:
            f.write(b"\x89PNG\r\n" + b"\x00" * 40)
        binref = artifact_text("chart.png")
    finally:
        os.chdir(cwd)
    return {"stdout_text": stdout_text, "passthrough": passthrough, "binref": binref}

def _tui_checks():
    import io, os, sys
    here = os.path.dirname(os.path.abspath(__file__))
    src = open(os.path.join(here, "..", "..", "compiler", "src", "compiler", "mechanical", "assets", "osp_runtime.py.txt")).read()
    ns = {"os": os, "sys": sys, "_subprocess": _subprocess}
    exec(src, ns)
    out = {}
    os.environ["AGIR_TUI"] = "1"
    os.environ.pop("AGIR_PROGRESS", None)
    buf = io.StringIO()
    old_stdout = sys.stdout
    sys.stdout = buf
    try:
        ns["_tui_banner"]("csv-extractor", "extract the tables")
        ns["_progress"]("parse")
        ns["_progress"]("emit")
        ns["_tui_finish"]("csv-extractor done | artifact=out.csv", ["out.csv"])
    finally:
        sys.stdout = old_stdout
    out["on"] = buf.getvalue()
    os.environ["AGIR_TUI"] = "0"
    ns["_TUI"]["last"] = None
    buf2 = io.StringIO()
    sys.stdout = buf2
    try:
        ns["_progress"]("parse")
        ns["_tui_finish"]("x", [])
    finally:
        sys.stdout = old_stdout
    out["off"] = buf2.getvalue()
    os.environ["AGIR_TUI"] = "1"
    ns["__builtins__"]["input"] = lambda *_: "blue, please"
    buf3 = io.StringIO()
    sys.stdout = buf3
    try:
        out["hil_answer"] = ns["_ask_user"]("Which color?")
    finally:
        sys.stdout = old_stdout
    out["hil_prompt"] = buf3.getvalue()
    os.environ["AGIR_TUI"] = "0"
    return out
