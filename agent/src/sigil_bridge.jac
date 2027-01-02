"""Channel bridges — the long-lived process that carries a conversation.

One bridge per channel: it waits for messages (long poll, or an HTTP listener for
providers that push), hands each to the agent, and sends the reply back. The
daemon supervises them, so a channel stays connected with nothing open on screen.

The awkward constraint shapes the whole design: **a bridge may not answer the
message itself.** A long-lived jac process serves the graph it loaded at startup,
so a bridge that called `inbound()` in-process would answer out of a snapshot —
memory taught an hour ago missing, a skill compiled since invisible. Every
message is handed to a fresh `sigil-agent channel inbound` subprocess instead, which
reads the current graph, and the bridge only moves bytes.

That costs one process start per message. It buys an agent that knows what it
learned five minutes ago, which is the entire point of a channel.
"""

import os;
import sys;
import json;
import time;
import signal;
import threading;
import subprocess;
import from pathlib { Path }
import from .sigil_core { awaken }
import from .channels { Channel, _channels }
import from .sigil_secrets { resolve_credential }
import from .sigil_runtime {
    run_dir, write_pidfile, clear_pidfile, process_running, read_pid, pid_alive,
    _jac_bin, entry_script, project_root
}
import from .sigil_channel_stream { PART_MARKER, INTERRUPTED_MARKER }
import from .sigil_interrupt { request_interrupt, clear_interrupt, channel_scope }
import from .sigil_channel_compile { channel_command }
import from .sigil_transports {
    deliver, normalize_inbound, poll_telegram, poll_whatsapp_agent, supports_polling, acknowledge
}

glob REPLY_MARKER: str = "<<<SIGIL_REPLY>>>";
glob _STOP: dict[str, any] = {"now": False};

def bridge_pid_name(channel: str) -> str {
    return "bridge-" + str(channel);
}

def bridge_running(channel: str) -> bool {
    return process_running(bridge_pid_name(channel));
}

def running_bridges() -> list[str] {
    # Read from the pidfiles, not from the channel list: a bridge for a channel
    # that has since been removed is exactly the orphan worth finding.
    out: list[str] = [];
    try {
        names = sorted(os.listdir(run_dir()));
    } except Exception as e {
        return out;
    }
    for f in names {
        if f.startswith("bridge-") and f.endswith(".pid") {
            chan = f[len("bridge-"):-len(".pid")];
            if process_running(bridge_pid_name(chan)) { out.append(chan); }
        }
    }
    return out;
}

def stop_bridge(channel: str, timeout_s: int = 15) -> bool {
    pid = int(read_pid(bridge_pid_name(channel)));
    if (pid <= 0) or (not pid_alive(pid)) {
        clear_pidfile(bridge_pid_name(channel));
        return False;
    }
    try {
        os.kill(pid, int(signal.SIGTERM));
    } except Exception as e {
        return False;
    }
    waited = 0.0;
    while waited < timeout_s {
        if not pid_alive(pid) {
            clear_pidfile(bridge_pid_name(channel));
            return True;
        }
        time.sleep(0.5);
        waited += 0.5;
    }
    return False;
}

def offset_path(channel: str) -> str {
    # Long-poll cursor. On disk rather than on the graph: the bridge cannot write
    # the graph safely (see the module note), and replaying handled updates after
    # a restart would answer the same message twice.
    return os.path.join(run_dir(), "bridge-" + str(channel) + ".offset");
}

def read_offset(channel: str) -> int {
    p = Path(offset_path(channel));
    if not p.exists() { return 0; }
    try {
        return int((p.read_text() or "0").strip() or "0");
    } except Exception as e {
        return 0;
    }
}

def write_offset(channel: str, value: int) -> None {
    try {
        Path(offset_path(channel)).write_text(str(int(value)));
    } except Exception as e {
        return None;
    }
    return None;
}

# ---------------------------------------------------------------------------
# Channel config, resolved once at bridge start
# ---------------------------------------------------------------------------
def channel_config(name: str) -> dict[str, any] {
    # {kind, token, target, enabled, dm_scope}. `Channel.config` holds a
    # `secret:<name>` reference, never a value — resolve_refs pulls it from the
    # environment at run time so the token stays off the graph and out of logs.
    soul = awaken();
    for c in _channels(soul) {
        if c.name == name {
            raw = str(c.config or "");
            resolved = str(resolve_credential(raw)) if raw else "";
            # a config of "<credential>|<target>" carries the second coordinate
            # some providers need (a WhatsApp phone id, a webhook URL)
            token = resolved;
            target = "";
            if "|" in resolved {
                bits = resolved.split("|", 1);
                token = bits[0].strip();
                target = bits[1].strip();
            }
            return {"found": True, "kind": c.kind, "token": token, "target": target,
                    "enabled": c.enabled, "dm_scope": c.dm_scope,
                    "configured": bool(token) or (raw == "")};
        }
    }
    return {"found": False, "kind": "", "token": "", "target": "",
            "enabled": False, "dm_scope": "", "configured": False};
}

# ---------------------------------------------------------------------------
# Handing one message to the agent
# ---------------------------------------------------------------------------
def ask_agent(channel: str, peer: str, text: str, thread_id: str = "",
              timeout_s: int = 900, on_part: any = None, on_start: any = None) -> dict[str, any] {
    # A fresh process, the current graph, one reply. Returns {ok, reply, error,
    # parts}. With `on_part`, the process streams the reply in parts (see
    # sigil_channel_stream) and each one is handed over the moment it is printed,
    # so a long answer reaches the phone while it is still being written.
    import tempfile;
    import threading;
    argv = [_jac_bin(), "run", "--no-serve", entry_script(), "--", "channel", "inbound",
            channel, peer, text, thread_id];
    env = dict(os.environ);
    if on_part is not None { env["SIGIL_CHANNEL_STREAM"] = "1"; }
    errf = tempfile.TemporaryFile(mode="w+");
    try {
        p = subprocess.Popen(argv, cwd=project_root(), env=env, stdout=subprocess.PIPE,
                             stderr=errf, stdin=subprocess.DEVNULL, text=True, bufsize=1);
    } except Exception as ex {
        errf.close();
        return {"ok": False, "reply": "", "error": str(ex)[:300], "parts": 0, "interrupted": False};
    }
    if on_start is not None {
        try { on_start(int(p.pid)); } except Exception as e0 { _log("turn start hook raised: " + str(e0)[:200]); }
    }
    state: dict[str, any] = {"timed_out": False, "parts": 0, "interrupted": False};
    def _kill() -> None { state["timed_out"] = True; p.kill(); }
    timer = threading.Timer(float(timeout_s), _kill);
    timer.start();
    kept: list[str] = [];
    try {
        for line in p.stdout {
            if line.startswith(PART_MARKER) {
                piece = "";
                try { piece = str(json.loads(line[len(PART_MARKER):])); } except Exception as e { piece = ""; }
                if piece and (on_part is not None) {
                    try { on_part(piece); } except Exception as e2 { _log("part delivery raised: " + str(e2)[:200]); }
                    state["parts"] = int(state["parts"]) + 1;
                }
                continue;
            }
            if line.startswith(INTERRUPTED_MARKER) { state["interrupted"] = True; continue; }
            kept.append(line);
        }
        p.wait();
    } finally {
        timer.cancel();
        clear_interrupt(channel_scope(int(p.pid)));
    }
    errf.seek(0);
    err = str(errf.read());
    errf.close();
    out = "".join(kept);
    if state["timed_out"] {
        return {"ok": False, "reply": "", "error": "the agent took longer than " + str(timeout_s) + "s",
                "parts": state["parts"], "interrupted": False};
    }
    if REPLY_MARKER in out {
        return {"ok": True, "reply": out.split(REPLY_MARKER, 1)[1].strip(), "error": "",
                "parts": state["parts"], "interrupted": bool(state["interrupted"])};
    }
    return {"ok": False, "reply": "", "parts": state["parts"], "interrupted": bool(state["interrupted"]),
            "error": (str(err or out)[-2000:] or "the agent produced no reply")};
}

# ---------------------------------------------------------------------------
# The loop
# ---------------------------------------------------------------------------
def _stop_signal(signum: int, frame: any) -> None {
    _STOP["now"] = True;
    return None;
}

def _install_stop_handlers() -> None {
    try {
        signal.signal(int(signal.SIGTERM), _stop_signal);
        signal.signal(int(signal.SIGINT), _stop_signal);
    } except Exception as e {
        return None;
    }
    return None;
}

def _log(msg: str) -> None {
    print(time.strftime("%Y-%m-%d %H:%M:%S") + "  " + str(msg), flush=True);
    return None;
}

def _handle(channel: str, cfg: dict[str, any], m: dict[str, any],
            on_start: any = None, stopped: any = None) -> None {
    # One turn, start to finish. `on_start(pid)` learns the turn's process (so a
    # new message can interrupt it); `stopped()` says it was asked to stop, and
    # then its partial answer and any error are not sent: the next turn answers.
    peer = str(m.get("peer") or "anon");
    text = str(m.get("text") or "");
    thread = str(m.get("thread_id") or "");
    kind = str(cfg["kind"]);
    token = str(cfg["token"]);
    target = str(cfg["target"]);
    _log("in  " + channel + "/" + peer + ": " + text[:120]);
    acknowledge(kind, token, target, thread);
    sent: dict[str, any] = {"n": 0};
    def _part(piece: str) -> None {
        # Only the first part replies to the message; the rest follow it.
        r = deliver(kind, token, peer, piece, (thread if int(sent["n"]) == 0 else ""), target);
        sent["n"] = int(sent["n"]) + 1;
        if r["ok"] { _log("out " + channel + "/" + peer + " [part " + str(sent["n"]) + "]: " + piece[:120]); }
        else { _log("DELIVERY FAILED to " + channel + "/" + peer + ": " + str(r["error"])[:200]); }
        return None;
    }
    res = ask_agent(channel, peer, text, thread, 900, _part, on_start);
    was_stopped = bool(res.get("interrupted")) or ((stopped is not None) and bool(stopped()));
    if was_stopped {
        _log("turn for " + channel + "/" + peer + " stopped by a newer message");
        return None;
    }
    if not res["ok"] {
        _log("agent failed: " + str(res["error"])[-2000:]);
        # Say something. Silence on a chat channel is indistinguishable from the
        # bot being dead, and the person is still waiting.
        note = "I hit an error before I could finish that." if int(sent["n"]) else "I hit an error handling that and could not finish it.";
        deliver(kind, token, peer, note, ("" if int(sent["n"]) else thread), target);
        return None;
    }
    if int(res["parts"]) > 0 { return None; }   # streamed: every part has gone out
    reply = str(res["reply"]);
    if not reply { _log("out " + channel + "/" + peer + ": (empty reply, nothing sent)"); return None; }
    r = deliver(kind, token, peer, reply, thread, target);
    if r["ok"] { _log("out " + channel + "/" + peer + ": " + reply[:120]); }
    else { _log("DELIVERY FAILED to " + channel + "/" + peer + ": " + str(r["error"])[:200]); }
    return None;
}

# ---------------------------------------------------------------------------
# One conversation per person, and messages that arrive mid-turn.
#
# A turn runs in a worker thread, so the bridge keeps receiving while it works.
# A message from someone whose turn is still running does not wait its turn as a
# separate question. SIGIL_CHANNEL_INTERRUPT picks what happens:
#   interrupt (default)  the running turn stops at its next safe point (a token,
#                        or a tool call's start or end), and the new message is
#                        answered with the interrupted request in view: what was
#                        asked, what was already done (sigil_interrupt)
#   queue                the turn finishes; the messages that came in meanwhile
#                        are then answered together
# A turn that does not reach a safe point within SIGIL_CHANNEL_INTERRUPT_GRACE
# seconds (default 120: a long skill run) is stopped with SIGINT.
# /stop stops the running turn and starts nothing; /status and /help are
# answered at once, beside it.
# ---------------------------------------------------------------------------
glob _PEERS: dict[str, any] = {};
glob _PEERS_LOCK: any = threading.Lock();
glob _WORKERS: list[any] = [];

def interrupt_mode() -> str {
    v = str(os.environ.get("SIGIL_CHANNEL_INTERRUPT") or "").strip().lower();
    return "queue" if v == "queue" else "interrupt";
}

def interrupt_grace_s() -> int {
    try { return max(5, int(str(os.environ.get("SIGIL_CHANNEL_INTERRUPT_GRACE") or "120"))); }
    except Exception as e { return 120; }
}

def merge_messages(ms: list[any]) -> list[any] {
    # The messages waiting for one person, as the turns to run: plain messages
    # in a row become one turn (they were written as one thought, in pieces); a
    # slash command stays on its own.
    out: list[any] = [];
    buf: list[any] = [];
    for m in ms {
        d = dict(m);
        if channel_command(str(d.get("text") or ""))["cmd"] {
            if buf { out.append(_joined(buf)); buf = []; }
            out.append(d);
        } else { buf.append(d); }
    }
    if buf { out.append(_joined(buf)); }
    return out;
}

def _joined(ms: list[any]) -> dict[str, any] {
    if len(ms) == 1 { return dict(ms[0]); }
    first = dict(ms[0]);
    first["text"] = "\n".join([str(dict(x).get("text") or "") for x in ms]);
    return first;
}

def _signal_stop(peer_key: str) -> None {
    # Ask the running turn to stop; caller holds _PEERS_LOCK.
    st = _PEERS.get(peer_key);
    if st is None { return None; }
    st["stop_asked"] = True;
    pid = int(st.get("pid") or 0);
    if pid <= 0 { return None; }   # not started yet: on_start signals it
    request_interrupt(channel_scope(pid));
    grace = interrupt_grace_s();
    def _hard() -> None {
        with _PEERS_LOCK {
            cur = _PEERS.get(peer_key);
            still = (cur is not None) and (int(cur.get("pid") or 0) == pid);
        }
        if still and pid_alive(pid) {
            _log("turn " + str(pid) + " reached no safe point in " + str(grace) + "s; interrupting it");
            try { os.kill(pid, signal.SIGINT); } except Exception as e { }
        }
        return None;
    }
    t = threading.Timer(float(grace), _hard);
    t.daemon = True;
    t.start();
    return None;
}

def _dispatch(channel: str, cfg: dict[str, any], m: dict[str, any]) -> None {
    # Every inbound message comes through here, from the poll loop and the
    # webhook listener alike. Never blocks on a turn.
    peer = str(m.get("peer") or "anon");
    text = str(m.get("text") or "");
    cmd = str(channel_command(text)["cmd"]);
    kind = str(cfg["kind"]);
    token = str(cfg["token"]);
    target = str(cfg["target"]);
    say = "";
    side = False;
    start = False;
    with _PEERS_LOCK {
        st = _PEERS.get(peer);
        if st is None {
            if cmd == "stop" { say = "Nothing is running right now."; }
            else {
                _PEERS[peer] = {"pid": 0, "pending": [], "stop_only": False, "stop_asked": False, "noted": False};
                start = True;
            }
        } elif cmd in ["status", "help"] {
            side = True;
        } elif cmd == "stop" {
            st["pending"] = [];
            st["stop_only"] = True;
            _signal_stop(peer);
        } else {
            st["pending"].append(dict(m));
            if (interrupt_mode() == "interrupt") or (cmd == "new") { _signal_stop(peer); }
            if not st["noted"] {
                st["noted"] = True;
                say = ("Got it, taking that into account." if ((interrupt_mode() == "interrupt") or (cmd == "new"))
                       else "Got it. I'll get to that when I've finished the current request.");
            }
        }
    }
    if say or (not start and not side) {
        _log("in  " + channel + "/" + peer + " (mid-turn): " + text[:120]);
        acknowledge(kind, token, target, str(m.get("thread_id") or ""));
    }
    if say { deliver(kind, token, peer, say, "", target); }
    if side {
        t = threading.Thread(target=_handle, args=(channel, cfg, dict(m)), daemon=True);
        t.start();
        _WORKERS.append(t);
    }
    if start {
        t2 = threading.Thread(target=_peer_worker, args=(channel, cfg, peer, [dict(m)]), daemon=True);
        t2.start();
        _WORKERS.append(t2);
    }
    return None;
}

def _peer_worker(channel: str, cfg: dict[str, any], peer: str, first: list[any]) -> None {
    # This person's turns, one at a time, until nothing is waiting.
    queue: list[any] = merge_messages(first);
    while queue {
        m = queue.pop(0);
        def _started(pid: int) -> None {
            with _PEERS_LOCK {
                st = _PEERS.get(peer);
                if st is not None {
                    st["pid"] = pid;
                    if st["stop_asked"] { _signal_stop(peer); }
                }
            }
            return None;
        }
        def _stopped() -> bool {
            with _PEERS_LOCK {
                st = _PEERS.get(peer);
                return bool(st is not None and st["stop_asked"]);
            }
        }
        try { _handle(channel, cfg, m, _started, _stopped); }
        except Exception as e { _log("turn for " + channel + "/" + peer + " raised: " + str(e)[:300]); }
        stop_only = False;
        with _PEERS_LOCK {
            st = _PEERS.get(peer);
            if st is None { return None; }
            waiting = list(st["pending"]);
            stop_only = bool(st["stop_only"]) and (not waiting);
            st["pending"] = [];
            st["pid"] = 0;
            st["stop_asked"] = False;
            st["stop_only"] = False;
            st["noted"] = False;
            if waiting { queue = queue + merge_messages(waiting); }
            if not queue { del _PEERS[peer]; }
        }
        if stop_only {
            deliver(str(cfg["kind"]), str(cfg["token"]), peer, "Stopped.", "", str(cfg["target"]));
        }
    }
    return None;
}

def _join_workers(timeout_s: float = 5.0) -> None {
    end = time.time() + timeout_s;
    for t in list(_WORKERS) {
        left = end - time.time();
        if left <= 0 { break; }
        try { t.join(left); } except Exception as e { }
    }
    return None;
}

def bridge_poll(channel: str, cfg: dict[str, any], max_rounds: int = 0) -> dict[str, any] {
    rounds = 0;
    offset = read_offset(channel);
    backoff = 1;
    kind = str(cfg["kind"]);
    # A first-ever WhatsApp poll reads from the start of a 30-day backlog. Answer
    # only what was sent in the few minutes before the bridge came up (someone
    # who said hi right after connecting), never last month.
    since = (int(time.time()) - 300) if offset <= 0 else 0;
    while not _STOP["now"] {
        r = poll_whatsapp_agent(str(cfg["token"]), offset, 25, since) if (kind == "whatsapp") else poll_telegram(str(cfg["token"]), offset, 25);
        if not r["ok"] {
            # A provider outage must not become a hot loop against their API.
            _log("poll error: " + str(r["error"])[:200] + " (retrying in " + str(backoff) + "s)");
            _nap(backoff);
            backoff = backoff * 2 if backoff < 60 else 60;
        } else {
            backoff = 1;
            if int(r["offset"]) != offset {
                offset = int(r["offset"]);
                write_offset(channel, offset);   # ack BEFORE answering: a crash
                                                 # mid-reply must not re-answer
            }
            for m in list(r["messages"]) {
                if _STOP["now"] { break; }
                _dispatch(channel, cfg, dict(m));
            }
        }
        rounds += 1;
        if (max_rounds > 0) and (rounds >= max_rounds) { break; }
    }
    _join_workers();
    return {"rounds": rounds};
}

def _nap(seconds: int) -> None {
    left = seconds;
    while (left > 0) and (not _STOP["now"]) {
        time.sleep(1 if left > 1 else left);
        left -= 1;
    }
    return None;
}

def bridge_webhook(channel: str, cfg: dict[str, any], port: int) -> dict[str, any] {
    # For providers that push. Binds loopback by default: put a tunnel or a
    # reverse proxy in front rather than exposing the agent to the internet.
    import from http.server { BaseHTTPRequestHandler, ThreadingHTTPServer }
    host = os.environ.get("SIGIL_BRIDGE_HOST", "127.0.0.1");
    kind = str(cfg["kind"]);

    class Handler(BaseHTTPRequestHandler) {
        def do_POST(self: Handler) -> None {
            length = int(self.headers.get("Content-Length") or "0");
            raw = self.rfile.read(length).decode("utf-8", errors="replace") if length else "{}";
            body: dict[str, any] = {};
            try { body = dict(json.loads(raw or "{}")); } except Exception as e { body = {}; }
            m = normalize_inbound(kind, body);
            if m.get("challenge") {
                # Slack's endpoint-ownership handshake — echo it verbatim
                self._reply(200, {"challenge": str(m["challenge"])});
                return None;
            }
            # Acknowledge FIRST. Slack retries anything it does not hear back
            # from in 3 seconds, and the agent takes longer than that to think.
            self._reply(200, {"ok": True});
            if m.get("text") { _dispatch(channel, cfg, m); }
            return None;
        }
        def _reply(self: Handler, code: int, payload: dict[str, any]) -> None {
            data = json.dumps(payload).encode("utf-8");
            self.send_response(code);
            self.send_header("Content-Type", "application/json");
            self.send_header("Content-Length", str(len(data)));
            self.end_headers();
            self.wfile.write(data);
            return None;
        }
        def log_message(self: Handler, fmt: str, *args: any) -> None {
            return None;   # the bridge's own log is the record, not access lines
        }
    }

    srv = ThreadingHTTPServer((host, port), Handler);
    srv.timeout = 1;
    _log("listening on http://" + host + ":" + str(port) + "/  (POST provider events here)");
    while not _STOP["now"] {
        srv.handle_request();
    }
    srv.server_close();
    return {"served": True};
}

def bridge_run(name: str, port: int = 0, max_rounds: int = 0) -> dict[str, any] {
    # One channel's transport, in the foreground. `sigil-agent channel run <name>`.
    cfg = channel_config(name);
    if not cfg["found"] {
        return {"ok": False, "error": "no such channel '" + name + "' — sigil-agent channel connect <name> <kind>"};
    }
    if not cfg["enabled"] {
        return {"ok": False, "error": "channel '" + name + "' is disabled"};
    }
    kind = str(cfg["kind"]);
    polls = supports_polling(kind, str(cfg["target"]));
    if (not cfg["token"]) and polls {
        return {"ok": False, "error": "channel '" + name + "' has no credential — its token env var is unset"};
    }
    _STOP["now"] = False;
    _install_stop_handlers();
    write_pidfile(bridge_pid_name(name));
    _log("bridge up — channel '" + name + "' [" + kind + "]");
    try {
        if polls {
            bridge_poll(name, cfg, max_rounds);
        } else {
            bridge_webhook(name, cfg, port if port > 0 else 8390);
        }
    } except KeyboardInterrupt as e {
        _STOP["now"] = True;
    } finally {
        clear_pidfile(bridge_pid_name(name));
        _log("bridge stopped — channel '" + name + "'");
    }
    return {"ok": True};
}
