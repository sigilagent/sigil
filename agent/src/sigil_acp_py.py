"""Python half of sigil_acp: a headless Agent Client Protocol client.

ACP (https://agentclientprotocol.com) is JSON-RPC 2.0, one message per line,
over the agent's stdio. Sigil is the *client*: it starts the agent, opens a
session in a scratch workspace, sends one prompt, and answers the agent's own
requests (file reads and writes, permission prompts) until the turn ends.

The workspace is the whole contract. The client only serves files under it,
grants a permission prompt only for reads and edits inside it or for the one
oracle command line, and the caller reads the artifact the agent left there. That is the same shape `sigil_claude_cc.agent_run`
has, so the authoring and repair loops do not care which agent ran.
"""

import json
import os
import queue
import shlex
import shutil
import signal
import subprocess
import threading
import time

PROTOCOL_VERSION = 1

# Well-known ACP agents, as each project documents its stdio entry point. Any
# other agent is `acp:<command line>`. Kept small and checked by `author_agents`
# at runtime; a preset whose binary is missing is listed, not hidden.
PRESETS = {
    "claude": ("Claude Code", ["npx", "-y", "@zed-industries/claude-code-acp"]),
    "codex": ("Codex", ["npx", "-y", "@zed-industries/codex-acp"]),
    "gemini": ("Gemini CLI", ["gemini", "--experimental-acp"]),
    "qwen": ("Qwen Code", ["qwen", "--experimental-acp"]),
    "goose": ("Goose", ["goose", "acp"]),
    "opencode": ("OpenCode", ["opencode", "acp"]),
}

DEFAULT_SPEC = "claude-cc"


class AcpError(Exception):
    pass


# ---------------------------------------------------------------------------
# Which agent authors.
#
#   claude-cc              Sigil's built-in Claude Code runner (the default)
#   <preset>               a PRESETS entry, e.g. `gemini`
#   acp:<preset>           the same, spelled explicitly
#   acp:<command line>     any other ACP agent, e.g. `acp:kiro-cli acp`

def author_spec() -> str:
    return (os.getenv("SIGIL_AUTHOR_AGENT") or "").strip() or DEFAULT_SPEC


def _bun() -> str:
    # jac ships a bun runtime for its client toolchain; it runs npx packages
    # on a machine with no Node install.
    import glob
    hits = sorted(glob.glob(os.path.expanduser("~/.cache/jac/rt/*/site/jaclang/client/_bun/bun")))
    return hits[-1] if hits else ""


def _launcher(argv: list) -> list:
    # `npx -y pkg` -> whatever can run an npm package here.
    if not argv or argv[0] != "npx" or shutil.which("npx"):
        return argv
    # --bun: npm bins start with `#!/usr/bin/env node`; without it bun hands
    # them to a node that is not installed.
    rest = [a for a in argv[1:] if a != "-y"]
    if shutil.which("bunx"):
        return ["bunx", "--bun"] + rest
    bun = _bun()
    return [bun, "--bun", "x"] + rest if bun else argv


def resolve_agent(spec: str) -> dict:
    """spec -> {"spec", "name", "label", "argv"}; argv is [] for claude-cc."""
    s = (spec or "").strip() or DEFAULT_SPEC
    if s in ("claude-cc", "claude_cc"):
        return {"spec": "claude-cc", "name": "claude-cc", "label": "Claude Code (built-in)", "argv": []}
    body = s[4:].strip() if s.startswith("acp:") else s
    if body in PRESETS:
        label, argv = PRESETS[body]
        return {"spec": "acp:" + body, "name": body, "label": label, "argv": _launcher(list(argv))}
    if not s.startswith("acp:"):
        raise AcpError(
            "unknown authoring agent '" + s + "': use claude-cc, one of "
            + ", ".join(sorted(PRESETS)) + ", or acp:<command line>"
        )
    argv = shlex.split(body)
    if not argv:
        raise AcpError("acp: needs a command line, e.g. acp:goose acp")
    return {"spec": s, "name": os.path.basename(argv[0]), "label": body, "argv": _launcher(argv)}


def _runnable(argv: list) -> bool:
    if not argv:
        return False
    exe = argv[0]
    return bool(shutil.which(exe) or (os.path.isabs(exe) and os.access(exe, os.X_OK)))


def author_agents() -> list:
    """Every agent the author can run on, and whether it can start here."""
    out = [{
        "spec": "claude-cc", "name": "claude-cc", "label": "Claude Code (built-in)",
        "command": "claude -p", "available": bool(shutil.which(os.getenv("SIGIL_CLAUDE_BIN", "claude"))),
    }]
    for name in PRESETS:
        r = resolve_agent("acp:" + name)
        out.append({
            "spec": r["spec"], "name": name, "label": r["label"],
            "command": " ".join(PRESETS[name][1]), "available": _runnable(r["argv"]),
        })
    return out


# ---------------------------------------------------------------------------
# The connection.

class _Conn:
    def __init__(self, argv: list, cwd: str, env: dict, on_update, log_path: str, allow_exec: list = None):
        self._log = log_path
        self._err = open(log_path, "ab") if log_path else subprocess.DEVNULL
        try:
            self.p = subprocess.Popen(
                argv, cwd=cwd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                stderr=self._err, start_new_session=True,
            )
        except OSError as e:
            raise AcpError("could not start " + argv[0] + ": " + str(e))
        self.cwd = os.path.realpath(cwd)
        self.on_update = on_update
        self.allow_exec = list(allow_exec or [])
        self.denied = []
        self._next = 0
        self._wait = {}
        self._wlock = threading.Lock()
        self._lock = threading.Lock()
        self.closed = False
        self._t = threading.Thread(target=self._read, daemon=True)
        self._t.start()

    # -- wire

    def _send(self, msg: dict) -> None:
        data = (json.dumps(msg) + "\n").encode()
        with self._wlock:
            try:
                self.p.stdin.write(data)
                self.p.stdin.flush()
            except (BrokenPipeError, OSError, ValueError):
                pass

    def request_async(self, method: str, params: dict) -> "queue.Queue":
        with self._lock:
            self._next += 1
            rid = self._next
            q = queue.Queue(maxsize=1)
            self._wait[rid] = q
        self._send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
        return q

    def request(self, method: str, params: dict, timeout: float = 120.0):
        return self.result(self.request_async(method, params), timeout, method)

    def result(self, q, timeout: float, method: str = ""):
        try:
            msg = q.get(timeout=timeout)
        except queue.Empty:
            raise AcpError(method + ": no reply in " + str(int(timeout)) + "s" + _tail(self._log))
        if "error" in msg:
            e = msg["error"] or {}
            raise AcpError(method + ": " + str(e.get("message", e)) + " (" + str(e.get("code", "")) + ")" + _tail(self._log))
        return msg.get("result")

    def notify(self, method: str, params: dict) -> None:
        self._send({"jsonrpc": "2.0", "method": method, "params": params})

    def _read(self) -> None:
        for raw in self.p.stdout:
            line = raw.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except ValueError:
                continue                      # an agent's stray log line on stdout
            if not isinstance(msg, dict):
                continue
            if "method" in msg and "id" in msg:
                self._answer(msg)
            elif "method" in msg:
                if msg["method"] == "session/update" and self.on_update:
                    try:
                        self.on_update((msg.get("params") or {}).get("update") or {})
                    except Exception:
                        pass
            elif "id" in msg:
                q = self._wait.pop(msg["id"], None)
                if q:
                    q.put(msg)
        self.closed = True
        for rid in list(self._wait):
            q = self._wait.pop(rid, None)
            if q:
                q.put({"error": {"code": -32099, "message": "the agent exited (see its log)"}})

    # -- the agent asks the client

    def _inside(self, path: str) -> str:
        real = os.path.realpath(path if os.path.isabs(path) else os.path.join(self.cwd, path))
        if real != self.cwd and not real.startswith(self.cwd + os.sep):
            raise PermissionError(path + " is outside the workspace")
        return real

    def _answer(self, msg: dict) -> None:
        method, params, rid = msg["method"], msg.get("params") or {}, msg["id"]
        try:
            result = self._handle(method, params)
            self._send({"jsonrpc": "2.0", "id": rid, "result": result})
        except NotImplementedError:
            self._send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "method not found: " + method}})
        except Exception as e:
            self._send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32603, "message": str(e)}})

    def _handle(self, method: str, params: dict):
        if method == "session/request_permission":
            ok, why = permits(params.get("toolCall") or {}, self.cwd, self.allow_exec)
            if not ok:
                self.denied.append(why)
            return {"outcome": pick_permission(params.get("options") or [], ok)}
        if method == "fs/read_text_file":
            with open(self._inside(params["path"]), encoding="utf-8", errors="replace") as f:
                lines = f.read().splitlines(keepends=True)
            start = max(int(params.get("line") or 1) - 1, 0)
            limit = params.get("limit")
            end = start + int(limit) if limit else len(lines)
            return {"content": "".join(lines[start:end])}
        if method == "fs/write_text_file":
            path = self._inside(params["path"])
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as f:
                f.write(params.get("content") or "")
            return {}
        raise NotImplementedError(method)

    def close(self) -> None:
        try:
            self.p.stdin.close()
        except Exception:
            pass
        try:
            self.p.wait(timeout=3)
        except Exception:
            try:
                os.killpg(self.p.pid, signal.SIGTERM)
                self.p.wait(timeout=5)
            except Exception:
                try:
                    os.killpg(self.p.pid, signal.SIGKILL)
                except Exception:
                    pass
        if self._err is not subprocess.DEVNULL:
            self._err.close()


# ---------------------------------------------------------------------------
# What the agent may do.
#
# The built-in Claude Code runner confines its session with an allowlist of
# tools. An ACP agent brings its own tools, so the confinement is here, at the
# permission prompt: reads and edits inside the workspace, and one command line
# (the compile oracle the brief names). Everything else is rejected, and each
# grant is "allow once", so the next call is checked again.

_SAFE_KINDS = ("read", "search", "think", "edit", "delete", "move", "switch_mode", "other")
_PATH_KEYS = ("path", "file_path", "filePath", "abs_path", "absolute_path", "notebook_path", "dir_path", "directory")
_SHELL_META = (";", "&", "|", "`", "$", ">", "<", "\n")


def _within(root: str, path: str) -> bool:
    real = os.path.realpath(path if os.path.isabs(path) else os.path.join(root, path))
    return real == root or real.startswith(root + os.sep)


def _paths(tc: dict) -> list:
    out = [loc.get("path") for loc in (tc.get("locations") or []) if isinstance(loc, dict) and loc.get("path")]
    raw = tc.get("rawInput")
    if isinstance(raw, dict):
        out += [raw[k] for k in _PATH_KEYS if isinstance(raw.get(k), str) and raw.get(k)]
    return out


def _command(tc: dict) -> str:
    raw = tc.get("rawInput")
    if isinstance(raw, dict):
        c = raw.get("command") or raw.get("cmd")
        if isinstance(c, list):
            c = " ".join(str(x) for x in c)
        if isinstance(c, str):
            return c.strip()
    return str(tc.get("title") or "").strip().strip("`")


def permits(tool_call: dict, root: str, allow_exec: list) -> tuple:
    """(allowed, why) for one permission prompt."""
    tc = tool_call or {}
    root = os.path.realpath(root)
    for p in _paths(tc):
        if not _within(root, p):
            return (False, p + " is outside the workspace")
    kind = tc.get("kind") or "other"
    if kind == "execute":
        cmd = _command(tc)
        if any(m in cmd for m in _SHELL_META):
            return (False, "compound command: " + cmd[:80])
        if any(cmd == a or cmd.startswith(a + " ") for a in allow_exec or []):
            return (True, cmd[:80])
        return (False, "command not allowed: " + cmd[:80])
    if kind in _SAFE_KINDS:
        return (True, kind)
    return (False, kind + " is not allowed while authoring")


def pick_permission(options: list, allowed: bool = True) -> dict:
    # Answer with the agent's own option ids: allow_once when the call is
    # permitted, reject_once when it is not; cancelled if it offered neither.
    want = "allow_once" if allowed else "reject_once"
    for o in options:
        if o.get("kind") == want:
            return {"outcome": "selected", "optionId": o.get("optionId")}
    if not allowed:
        for o in options:
            if o.get("kind") == "reject_always":
                return {"outcome": "selected", "optionId": o.get("optionId")}
    return {"outcome": "cancelled"}


# ---------------------------------------------------------------------------
# One prompt turn.

def acp_run(
    spec: str,
    prompt: str,
    cwd: str,
    persona: str = "",
    max_turns: int = 80,
    timeout: float = 0.0,
    on_event=None,
    allow_exec: list = None,
) -> dict:
    """Run one prompt turn on an ACP agent in `cwd`. Returns a result dict shaped
    like `agent_run`'s: num_turns, total_cost_usd, result, plus stop_reason and
    the permission prompts that were refused. `allow_exec` lists the command
    prefixes the agent may run (nothing else executes with our consent)."""
    agent = resolve_agent(spec)
    if not agent["argv"]:
        raise AcpError("claude-cc is not an ACP agent; call agent_run")
    if not _runnable(agent["argv"]):
        raise AcpError(agent["label"] + " is not installed (" + agent["argv"][0] + " not on PATH)")
    timeout = timeout or float(os.getenv("SIGIL_AUTHOR_TIMEOUT", "1800"))
    cwd = os.path.abspath(cwd)
    stats = {"tools": 0, "text": [], "cost": 0.0, "last": time.time()}

    def on_update(u: dict) -> None:
        kind = u.get("sessionUpdate")
        stats["last"] = time.time()
        if kind == "tool_call":
            stats["tools"] += 1
        elif kind == "agent_message_chunk":
            c = u.get("content") or {}
            if c.get("type") == "text":
                stats["text"].append(c.get("text") or "")
        elif kind == "usage_update":
            cost = (u.get("cost") or {}).get("amount")
            if cost is not None:
                stats["cost"] = float(cost)
        if on_event:
            try:
                on_event(u)
            except Exception:
                pass

    import tempfile
    fd, log = tempfile.mkstemp(prefix="sigil_acp_", suffix=".log")
    os.close(fd)
    conn = _Conn(agent["argv"], cwd, _env(), on_update, log, allow_exec)
    stop = ""
    resumes = 0
    try:
        init = conn.request("initialize", {
            "protocolVersion": PROTOCOL_VERSION,
            "clientCapabilities": {"fs": {"readTextFile": True, "writeTextFile": True}, "terminal": False},
            "clientInfo": {"name": "sigil", "title": "Sigil", "version": "1"},
        }, timeout=180)
        if int((init or {}).get("protocolVersion") or 0) != PROTOCOL_VERSION:
            raise AcpError(agent["label"] + " speaks ACP v" + str((init or {}).get("protocolVersion")) + ", Sigil speaks v1")
        try:
            sess = conn.request("session/new", {"cwd": cwd, "mcpServers": []}, timeout=180)
        except AcpError as e:
            if "-32000" in str(e) or "auth" in str(e).lower():
                raise AcpError(agent["label"] + " needs you to sign in first: run it once on its own and log in (" + str(e) + ")")
            raise
        sid = sess["sessionId"]
        text = rules(cwd, allow_exec) + "\n\n" + prompt
        if persona and persona.strip():
            text = persona.strip() + "\n\n" + text
        deadline = time.time() + timeout
        seen = 0
        resumes = 0
        while True:
            stats["text"] = []
            stop = _turn(conn, sid, text, agent["label"], log, stats, max_turns, deadline)
            fresh = conn.denied[seen:]
            seen = len(conn.denied)
            # Some agents (Claude Code among them) end the whole turn when a
            # permission is refused, as if the user hit stop. Tell the agent
            # what was refused and why, and let it finish within the rules.
            if stop != "end_turn" or not fresh or resumes >= MAX_RESUMES:
                break
            if stats["tools"] > max_turns > 0 or time.time() > deadline:
                break
            resumes += 1
            text = resume_prompt(fresh, cwd, allow_exec)
    finally:
        conn.close()
        if not os.getenv("SIGIL_ACP_KEEP_LOG"):
            try:
                os.unlink(log)
            except OSError:
                pass
    return {
        "agent": agent["spec"],
        "stop_reason": stop,
        "resumes": resumes,
        "num_turns": stats["tools"],
        "total_cost_usd": stats["cost"],
        "result": "".join(stats["text"]),
        "denied": list(conn.denied),
    }


MAX_RESUMES = 3


def rules(cwd: str, allow_exec: list = None) -> str:
    """The sandbox, stated up front so the agent does not learn it by refusal."""
    cmds = [c for c in (allow_exec or []) if c]
    run = ("The only shell commands you may run start with: " + ", ".join("`" + c + "`" for c in cmds) + "."
           if cmds else "You may not run shell commands.")
    return ("Sigil sandbox rules: read and edit files only inside " + cwd + ". " + run
            + " No web access. Anything else is refused.")


def resume_prompt(denied: list, cwd: str, allow_exec: list = None) -> str:
    return ("Sigil's client refused: " + "; ".join(str(d) for d in denied) + ". "
            + rules(cwd, allow_exec) + " Carry on with the original task within those rules"
            " and finish it; do not retry what was refused.")


def _turn(conn, sid: str, text: str, label: str, log: str, stats: dict, max_turns: int, deadline: float) -> str:
    """One session/prompt round trip; cancels on the tool budget or the deadline."""
    q = conn.request_async("session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": text}]})
    cancelled_at = 0.0
    while True:
        try:
            msg = q.get(timeout=1.0)
            break
        except queue.Empty:
            pass
        now = time.time()
        over = stats["tools"] > max_turns > 0
        if (over or now > deadline) and not cancelled_at:
            conn.notify("session/cancel", {"sessionId": sid})
            cancelled_at = now
        if cancelled_at and now - cancelled_at > 30:
            raise AcpError(label + " did not stop after a cancel")
        if conn.closed and q.empty():
            raise AcpError(label + " exited mid-turn" + _tail(log))
    if "error" in msg:
        e = msg["error"] or {}
        raise AcpError("session/prompt: " + str(e.get("message", e)) + _tail(log))
    return str((msg.get("result") or {}).get("stopReason") or "")


def _env() -> dict:
    # Same rule as the built-in claude-cc path: an agent runs on its own login,
    # never on an ANTHROPIC_API_KEY that happens to be in Sigil's environment,
    # unless SIGIL_CLAUDE_ALLOW_API_KEY says so. The caller's env is untouched.
    env = dict(os.environ)
    if not os.environ.get("SIGIL_CLAUDE_ALLOW_API_KEY"):
        env.pop("ANTHROPIC_API_KEY", None)
        env.pop("ANTHROPIC_AUTH_TOKEN", None)
    return env


def _tail(log: str) -> str:
    try:
        with open(log, encoding="utf-8", errors="replace") as f:
            t = f.read().strip().splitlines()[-6:]
        return (": " + " | ".join(t)) if t else ""
    except Exception:
        return ""
