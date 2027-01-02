"""Python half of lowering_fix_tests.jac.

This was an inline ::py:: block until jac 0.40 removed inline Python; it moved
here verbatim and the .jac module imports what it uses."""

import os as _os


def _runtime_ns():
    """Exec the injected runtime asset and hand back its namespace. The asset is the
    compiler's (compiler/ in the repository): the agent lowers through it.

    Same approach as report_fix_tests.jac: the asset is the thing that ships inside
    every compiled agent, so the helpers are tested as text, exactly as emitted.
    """
    import subprocess as _subprocess, sys, json as _json, tempfile, glob as _glob
    here = _os.path.dirname(_os.path.abspath(__file__))
    path = _os.path.join(here, "..", "..", "compiler", "src", "compiler", "mechanical", "assets", "osp_runtime.py.txt")
    src = open(path).read()
    ns = {"os": _os, "sys": sys, "_subprocess": _subprocess, "_json": _json,
          "tempfile": tempfile, "_glob": _glob}
    exec(src, ns)
    return ns


def _asset_text():
    here = _os.path.dirname(_os.path.abspath(__file__))
    return open(_os.path.join(here, "..", "..", "compiler", "src", "compiler", "mechanical", "assets", "osp_runtime.py.txt")).read()

def _popen_probe(ns):
    """Drive the runtime's Popen wrapper with a stand-in for the real __init__ and
    return the keyword arguments each call would have spawned with."""
    seen = []
    def fake(self, args, *a, **kw):
        seen.append(dict(kw))
    # Exec'ing the runtime installed its wrapper on the process's real Popen, and the
    # wrapper looks _orig_popen_init up in this namespace at call time: put the real
    # one back, or every later subprocess in the test process (the agent lowers
    # through the compiler binary) gets a Popen that never started.
    real = ns["_orig_popen_init"]
    ns["_orig_popen_init"] = fake
    try:
        pin = ns["_popen_init"]
        pin(None, ["python3", "-m", "pip", "install", "pandas"])
        pin(None, ["python3", "-m", "pip", "install", "pandas"], stdout=-1, stderr=-1)
        pin(None, ["python3", "script.py"])
    finally:
        ns["_orig_popen_init"] = real
    return seen

def _send_render(body, text):
    head = body.split("try:\n    _rows")[0]
    src = "def _f(text):\n" + "\n".join("    " + l for l in head.splitlines()) + "\n    return _text\n"
    ns = {}
    exec(src, ns)
    return ns["_f"](text)


def _budget_probe(ns, runs, per_run, reset):
    """Simulate `runs` consecutive tools/call runs in ONE warm runtime, each visiting
    `per_run` nodes; return the 1-based index of the first run whose step budget
    tripped (0 = none did). `reset` calls the runtime's per-run reset first, as the
    emitted run() does."""
    _os.environ["AGIR_TUI"] = "0"
    _os.environ.pop("AGIR_PROGRESS", None)
    _os.environ.pop("AGIR_STEP_BUDGET", None)
    ns["_NVISITS"] = 0
    for r in range(1, runs + 1):
        if reset:
            ns["_run_reset"]()
        try:
            for _ in range(per_run):
                ns["_progress"]("n")
        except RuntimeError:
            return r
    return 0


class _FakeModel:
    """A Model as the runtime sees one: something with call_params."""
    def __init__(self, call_params):
        self.call_params = dict(call_params)


def _stdin_escalate_probe(ns, timeout) -> list:
    """Ask an ESCALATE on a terminal nobody types into; return (status, seconds, done).
    `done` is False when the question was still waiting after 10 s."""
    import sys, threading, time
    saved = {k: _os.environ.get(k) for k in ("SIGIL_HUMAN", "SIGIL_HUMAN_ANSWERS", "HIL_QA_FILE")}
    _os.environ["SIGIL_HUMAN"] = "stdin"
    _os.environ.pop("SIGIL_HUMAN_ANSWERS", None)
    _os.environ.pop("HIL_QA_FILE", None)
    master, slave = _os.openpty()
    tty = _os.fdopen(slave, "r")
    real_in = sys.stdin
    sys.stdin = tty
    box = {}
    try:
        t0 = time.time()
        th = threading.Thread(target=lambda: box.update(
            r=ns["_sigil_escalate"]("ask", "Proceed?", [], ["yes", "no"], timeout, None)), daemon=True)
        th.start()
        th.join(10)
        return [box.get("r", {}).get("status"), time.time() - t0, not th.is_alive()]
    finally:
        sys.stdin = real_in
        _os.close(master)
        tty.close()
        for k, v in saved.items():
            if v is None:
                _os.environ.pop(k, None)
            else:
                _os.environ[k] = v


def _mcp_serial_probe(serve_src) -> list:
    """Drive _mcp_serve with four tools/call requests against a run that outlasts the
    call budget. Returns (started, most_at_once, replies): how many runs began, the
    most that ran at the same time, and each reply's text."""
    import io, sys, json, threading, time
    ns = {"__builtins__": __builtins__}
    exec(serve_src, ns)
    state = {"started": 0, "live": 0, "most": 0}
    lock = threading.Lock()

    def run_fn(task, model, skill, params):
        with lock:
            state["started"] += 1
            state["live"] += 1
            state["most"] = max(state["most"], state["live"])
        time.sleep(0.6)
        with lock:
            state["live"] -= 1
        return "done: " + task

    class _Model:
        def __init__(self, model_name=""):
            self.model_name = model_name

    calls = [json.dumps({"jsonrpc": "2.0", "id": i, "method": "tools/call",
                         "params": {"name": "t", "arguments": {"task": "job%d" % i}}}) for i in range(1, 5)]
    out = io.StringIO()
    saved = (sys.stdin, sys.stdout, _os.environ.get("SIGIL_CALL_TIMEOUT"))
    _os.environ["SIGIL_CALL_TIMEOUT"] = "0.25"
    sys.stdin, sys.stdout = io.StringIO("\n".join(calls) + "\n"), out
    try:
        ns["_mcp_serve"](run_fn, _Model, [], "t", "m")
    finally:
        sys.stdin, sys.stdout = saved[0], saved[1]
        if saved[2] is None:
            _os.environ.pop("SIGIL_CALL_TIMEOUT", None)
        else:
            _os.environ["SIGIL_CALL_TIMEOUT"] = saved[2]
    time.sleep(0.8)
    replies = [json.loads(l)["result"]["content"][0]["text"] for l in out.getvalue().splitlines() if l.strip()]
    return [state["started"], state["most"], replies]
