"""The Sigil daemon — the part that keeps working once you close the TUI.

Sigil's scheduler, and later its channel bridges, need a process that outlives a
command. This module is that process and the controls around it:

    sigil-agent daemon start | stop | restart | status | logs | run
    sigil-agent daemon install | uninstall        # launchd (macOS) / systemd (Linux)

`run` is the supervisor loop itself and blocks; `start` spawns it detached and
returns. Everything else inspects or signals it through the pidfile under
`$SIGIL_HOME/run`.

Two decisions worth stating, because both were forced by measurement rather than
taste:

**The daemon is a `jac run` process, not a `jac start` server.** A server puts
scheduled work on its own system-user root — a different graph from the one the
CLI writes to. `allroots()` from inside a server lists a zeros root it cannot
read, and `jobj()` on the CLI's root returns None. A server-hosted scheduler
would tick an empty Soul forever, which is indistinguishable from the bug this
exists to fix.

**Each unit of work runs in a fresh subprocess.** A long-lived jac process serves
the graph it loaded at startup, so a supervisor that did the work in-process
would never see anything added after it booted. The loop supervises; the
subprocesses do the work and see the current graph.
"""

import os;
import sys;
import json;
import time;
import signal;
import platform;
import subprocess;
import from pathlib { Path }
import from .sigil_runtime {
    sigil_home, run_dir, log_dir, pid_path, read_pid, pid_alive, write_pidfile,
    clear_pidfile, process_running, project_root, entry_script, _jac_bin, store_path,
    _lock_acquire, _lock_release, checkpoint
}
import from .cron { tick_isolated, next_due_ms, cron_list, cron_daemon_running }
import from .channels { channel_list as cron_channel_list }
import from .sigil_bridge { bridge_running, channel_config, running_bridges, stop_bridge }
import from .sigil_transports { supports_polling }
import from .sigil_cron { now_ms, fmt_when, human_secs }
import from .hooks { fire_hooks }

# How long `daemon start` waits for the child to write its pidfile.
glob DAEMON_READY_S: float = 90.0;
glob DAEMON_PID: str = "daemon";        # pidfile name under $SIGIL_HOME/run
glob SERVICE_LABEL: str = "com.sigilagent.sigil";
glob _STOP: dict[str, any] = {"now": False};
glob _WARNED: dict[str, bool] = {};   # channels already reported as unconfigured

# ---------------------------------------------------------------------------
# Where the daemon leaves its traces
# ---------------------------------------------------------------------------
def log_path() -> str {
    return os.path.join(log_dir(), "daemon.log");
}

def state_path() -> str {
    return os.path.join(run_dir(), "daemon.json");
}

def graph_path() -> str {
    # The store the CLI and the daemon share. jac resolves it relative to the
    # working directory, which is why every entry path pins cwd to the project —
    # and to the entry SCRIPT, which is why the name is resolved rather than
    # spelled out here (see sigil_runtime.store_path).
    return store_path();
}

def _write_state(interval_s: int) -> None {
    try {
        Path(state_path()).write_text(json.dumps({
            "pid": os.getpid(), "started_ms": now_ms(),
            "interval_s": interval_s, "graph": graph_path()
        }));
    } except Exception as e {
        return None;
    }
    return None;
}

def _read_state() -> dict[str, any] {
    p = Path(state_path());
    if not p.exists() { return {}; }
    try {
        return dict(json.loads(p.read_text() or "{}"));
    } except Exception as e {
        return {};
    }
}

def _clear_state() -> None {
    try {
        p = Path(state_path());
        if p.exists() { p.unlink(); }
    } except Exception as e {
        return None;
    }
    return None;
}

def _log(msg: str) -> None {
    # The daemon's stdout IS its log file (start redirects it). Timestamp every
    # line: a scheduler log without times cannot answer "did it run at 9am".
    stamp = time.strftime("%Y-%m-%d %H:%M:%S");
    print(stamp + "  " + str(msg), flush=True);
    return None;
}

# ---------------------------------------------------------------------------
# The supervisor loop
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
        return None;   # not the main thread; the caller owns shutdown
    }
    return None;
}

def _nap(seconds: int) -> None {
    # Sliced so a stop signal lands in about a second. PEP 475 resumes an
    # interrupted sleep, so slicing is what makes shutdown prompt.
    left = seconds;
    while (left > 0) and (not _STOP["now"]) {
        time.sleep(1 if left > 1 else left);
        left -= 1;
    }
    return None;
}

def wanted_bridges() -> list[dict[str, any]] {
    # Every enabled channel that has a transport worth holding open. A `cli`
    # channel has no wire; a channel whose token env is unset would spin on
    # startup failures, so it is reported rather than launched.
    out: list[dict[str, any]] = [];
    for c in cron_channel_list() {
        name = str(c["name"]);
        kind = str(c["kind"]);
        if not c["enabled"] { continue; }
        if kind in ["cli", ""] { continue; }
        cfg = channel_config(name);
        if supports_polling(kind, str(cfg["target"])) and (not cfg["token"]) {
            out.append({"name": name, "kind": kind, "ready": False,
                        "why": "its token env var is unset"});
            continue;
        }
        out.append({"name": name, "kind": kind, "ready": True, "why": ""});
    }
    return out;
}

def _spawn_bridge(name: str) -> bool {
    argv = [_jac_bin(), "run", "--no-serve", entry_script(), "--", "channel", "run", name];
    try {
        handle = open(log_path(), "a");
        subprocess.Popen(argv, cwd=project_root(), stdout=handle, stderr=handle,
                         stdin=subprocess.DEVNULL, start_new_session=True);
    } except Exception as e {
        _log("could not start bridge for '" + name + "': " + str(e)[:200]);
        return False;
    }
    return True;
}

def _supervise_children() -> None {
    # Keep a bridge running for every channel that wants one. A bridge that died
    # — provider outage, a crash, a kill — comes back on the next tick, which is
    # the difference between "connected" and "connected until something happened".
    for b in wanted_bridges() {
        name = str(b["name"]);
        if not b["ready"] {
            if not _WARNED.get(name) {
                _log("channel '" + name + "' has no bridge: " + str(b["why"]));
                _WARNED[name] = True;   # once, not every tick
            }
            continue;
        }
        _WARNED[name] = False;
        if bridge_running(name) { continue; }
        if _spawn_bridge(name) { _log("started bridge for channel '" + name + "'"); }
    }
    return None;
}

def _tick_error(err: str) -> str {
    # A failed tick's stderr is a jac traceback: the source excerpt and the
    # frames come first and the exception line is last, so a head cut kept the
    # frames and dropped the message ("tick failed: ... at _fire() ..."). Keep
    # the lines that name the error, then what fits of the rest.
    lines = [l for l in err.splitlines() if l.strip()];
    named = [l.strip() for l in lines if ("Error" in l) or ("error" in l) or ("raised" in l) or ("Exception" in l)];
    head = " | ".join(named[-3:]) if named else "";
    rest = " ".join(l.strip() for l in lines[-6:]);
    return ((head + " || ") if head else "") + rest[:600];
}

def scheduler_lock_path() -> str { return os.path.join(run_dir(), "scheduler.lock"); }

def _claim_scheduler(poll_s: float = 2.0) -> any {
    # One scheduler per Sigil home, however many were started. Two would each
    # fire every due job, and the second run of a job waits on rows the first
    # has written but not committed, until Postgres gives up ("canceling
    # statement due to lock timeout ... while inserting index tuple ... in
    # relation anchors"). They were easy to get: on macOS the login service
    # keeps the daemon alive, so `daemon restart` stopping it made launchd start
    # one while restart started its own.
    #
    # So the scheduler holds an exclusive lock for its whole life. A second one
    # waits (polling, so a stop signal still ends it) and takes over when the
    # first exits. Returns the held handle, or None when stopped while waiting,
    # or when locking is unavailable (then it runs unserialized, as before).
    try { import fcntl; } except Exception as e { return None; }
    try { fh = open(scheduler_lock_path(), "a+"); } except Exception as e2 { return None; }
    told = False;
    while not _STOP["now"] {
        try {
            fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB);
            return fh;
        } except Exception as e3 {
            if not told {
                _log("another scheduler is running (pid " + str(read_pid(DAEMON_PID))
                     + "); pid " + str(os.getpid()) + " waits and takes over if it stops");
                told = True;
            }
            time.sleep(poll_s);
        }
    }
    try { fh.close(); } except Exception as e4 { }
    return None;
}

def daemon_run(interval_s: int = 30, max_ticks: int = 0) -> dict[str, any] {
    # The supervisor. Blocks. `sigil-agent daemon start` runs this detached.
    #
    # Every unit of work runs in a fresh `jac run main.jac -- <cmd>` child, and
    # those commands are ordinary ones (`cron tick`, a fired job) — so without
    # this they would take the CLI's autostart and each tick would spawn ANOTHER
    # Observatory. Measured before the flag: one `sigil-agent daemon start` left two
    # supervisors racing for port 8199, and `serve stop` knows only one pidfile,
    # so the surplus could not be cleaned up. Set it in the environment, once,
    # here: every child the daemon ever spawns inherits it.
    #
    # Started as the login service (`sigil-agent daemon install`), the daemon is how
    # Sigil comes back after a reboot, and Sigil is the scheduler AND the
    # Observatory: the unit sets SIGIL_SERVICE_SERVE=1, so bring the Observatory
    # up here, before SIGIL_CHILD is set (ensure_server declines for a child).
    # It honours a deliberate `serve stop` and SIGIL_NO_SERVE like every other
    # autostart. `sigil-agent daemon start` by hand does not set the variable, so it
    # still starts the scheduler alone.
    if str(os.environ.get("SIGIL_SERVICE_SERVE") or "") == "1" {
        try {
            import from .sigil_serve { ensure_server }
            sv = ensure_server();
            _log("observatory at login: " + ("started" if sv.get("started") else str(sv.get("reason") or "not started")));
        } except Exception as _sverr { _log("observatory at login failed: " + str(_sverr)[:160]); }
    }
    os.environ["SIGIL_CHILD"] = "1";
    _STOP["now"] = False;
    _install_stop_handlers();
    claim = _claim_scheduler();
    if _STOP["now"] {
        # Stopped while another scheduler held the lock: this one never ran.
        return {"ticks": 0};
    }
    write_pidfile(DAEMON_PID);
    _write_state(interval_s);
    _log("sigil-agent daemon up — pid " + str(os.getpid()) + ", tick " + str(interval_s)
         + "s, graph " + graph_path());
    # `gateway_start` has been a declared hook event with no call site since
    # hooks shipped. The daemon coming up IS the gateway starting.
    try { fire_hooks("gateway_start", "daemon pid " + str(os.getpid())); }
    except Exception as _hkerr { _log("gateway_start hooks failed: " + str(_hkerr)[:160]); }
    ticks = 0;
    try {
        while not _STOP["now"] {
            try {
                _supervise_children();
                # Reading the channels opened a transaction; a tick that fires a
                # job blocks here for minutes, and Postgres drops a connection
                # left idle inside one ("connection lost mid-transaction").
                checkpoint("daemon supervise");
                res = tick_isolated();
                if not res["ok"] {
                    _log("tick failed: " + _tick_error(str(res["err"])));
                } else {
                    for line in str(res["out"]).splitlines() {
                        s = line.strip();
                        if s.startswith("tick: ") or s.startswith("  ") { _log(s); }
                    }
                }
            } except Exception as e {
                _log("supervisor error: " + str(e)[:300]);
            }
            ticks += 1;
            if (max_ticks > 0) and (ticks >= max_ticks) { break; }
            _nap(interval_s if interval_s > 0 else 30);
        }
    } except KeyboardInterrupt as e {
        _STOP["now"] = True;
    } finally {
        # Take the bridges with it. A supervisor that exits and leaves its
        # children holding provider connections is how you get two bots
        # answering the same message after a restart.
        for chan in running_bridges() {
            if stop_bridge(chan) { _log("stopped bridge for channel '" + chan + "'"); }
        }
        clear_pidfile(DAEMON_PID);
        _clear_state();
        _log("sigil-agent daemon stopped");
        if claim is not None {
            try { claim.close(); } except Exception as _clerr { }
        }
    }
    return {"ticks": ticks};
}

# ---------------------------------------------------------------------------
# Controls
# ---------------------------------------------------------------------------
def daemon_running() -> bool {
    return process_running(DAEMON_PID);
}

def scheduler_running() -> bool {
    # Either way of ticking counts. The question every caller actually asks is
    # "will my job fire?", not "which process is holding the loop?".
    return daemon_running() or cron_daemon_running();
}

# ---------------------------------------------------------------------------
# Auto-start. A schedule someone set should run because they set it, not
# because they also remembered `sigil-agent daemon start` — so any ordinary CLI
# command brings the scheduler up if it is not up.
#
# Three things make that safe rather than annoying:
#
#   · a deliberate `daemon stop` STICKS. Otherwise the next command resurrects
#     it and there is no way to run the CLI with the scheduler off at all.
#   · the check-then-spawn is atomic. Eight parallel terminals reaching this at
#     once must produce ONE daemon, not eight — the same race the graph lock
#     exists for, one level up.
#   · a daemon that dies on import is retried once per backoff window, not once
#     per command, so a broken scheduler cannot make every command pay a spawn.
#
# Every path out is a no-op that never raises: a CLI command must not fail
# because the daemon would not start.
# ---------------------------------------------------------------------------
glob DAEMON_STOPPED: str = "daemon.stopped";     # deliberate-stop marker
glob DAEMON_ATTEMPT: str = "daemon.attempt";     # last autostart attempt (ms)
glob AUTOSTART_BACKOFF_S: int = 120;

def _stopped_path() -> str { return os.path.join(run_dir(), DAEMON_STOPPED); }
def _attempt_path() -> str { return os.path.join(run_dir(), DAEMON_ATTEMPT); }

def daemon_optout() -> bool {
    # True when the scheduler was stopped on purpose and must stay stopped.
    return os.path.exists(_stopped_path());
}

def mark_stopped() -> None {
    try { Path(_stopped_path()).write_text(str(now_ms())); } except Exception as e { }
    return None;
}

def clear_stopped() -> None {
    try { os.remove(_stopped_path()); } except Exception as e { }
    return None;
}

def _backoff_ok() -> bool {
    try {
        p = _attempt_path();
        if os.path.exists(p) {
            last = int(str(Path(p).read_text() or "0").strip() or "0");
            if (now_ms() - last) < (AUTOSTART_BACKOFF_S * 1000) { return False; }
        }
    } except Exception as e { }
    return True;
}

def _note_attempt() -> None {
    try { Path(_attempt_path()).write_text(str(now_ms())); } except Exception as e { }
    return None;
}

def ensure_daemon(interval_s: int = 30, wait_s: float = 3.0) -> dict[str, any] {
    # Returns {"started": bool, "reason": str} — the reason is why NOT, so a
    # `--verbose` surface (and the tests) can tell "already up" from "declined".
    if str(os.environ.get("SIGIL_NO_DAEMON") or "") == "1" {
        return {"started": False, "reason": "SIGIL_NO_DAEMON"};
    }
    # An api_call child is spawned once per HTTP request; each one starting a
    # scheduler would fork the daemon per request.
    if str(os.environ.get("SIGIL_API_CHILD") or "") == "1" {
        return {"started": False, "reason": "api child"};
    }
    # Work the daemon fired: internal re-entry, not somebody at a prompt.
    if str(os.environ.get("SIGIL_CHILD") or "") == "1" {
        return {"started": False, "reason": "internal child"};
    }
    if daemon_running() { return {"started": False, "reason": "already running"}; }
    if daemon_optout() { return {"started": False, "reason": "stopped deliberately"}; }
    if not _backoff_ok() { return {"started": False, "reason": "backoff"}; }
    fh = _lock_acquire(os.path.join(run_dir(), "daemon.lock"), 5.0);
    if fh is None { return {"started": False, "reason": "another process is starting it"}; }
    if daemon_running() {
        _lock_release(fh);
        return {"started": False, "reason": "already running"};
    }
    _note_attempt();
    try {
        handle = open(log_path(), "a");
        proc = subprocess.Popen(
            [_jac_bin(), "run", "--no-serve", entry_script(), "--", "daemon", "run", str(interval_s)],
            cwd=project_root(), stdout=handle, stderr=handle,
            stdin=subprocess.DEVNULL, start_new_session=True);
    } except Exception as ex {
        _lock_release(fh);
        return {"started": False, "reason": "spawn failed: " + str(ex)[:120]};
    }
    # Hold the claim only until the child takes the pidfile: long enough that a
    # sibling command sees a running daemon instead of starting a second one,
    # short enough not to read as a stall.
    waited = 0.0;
    while waited < float(wait_s) {
        if daemon_running() {
            _lock_release(fh);
            return {"started": True, "reason": ""};
        }
        if proc.poll() is not None {
            _lock_release(fh);
            return {"started": False, "reason": "exited rc=" + str(proc.returncode)};
        }
        time.sleep(0.1);
        waited += 0.1;
    }
    _lock_release(fh);
    return {"started": True, "reason": "still coming up"};
}

def daemon_start(interval_s: int = 30) -> dict[str, any] {
    if daemon_running() {
        return {"ok": False, "error": "already running (pid " + str(read_pid(DAEMON_PID)) + ")"};
    }
    # An explicit start is consent: it lifts a previous deliberate stop, and
    # clears the autostart backoff so a fixed daemon comes back immediately.
    clear_stopped();
    try { os.remove(_attempt_path()); } except Exception as _e { }
    argv = [_jac_bin(), "run", "--no-serve", entry_script(), "--", "daemon", "run", str(interval_s)];
    try {
        handle = open(log_path(), "a");
    } except Exception as e {
        return {"ok": False, "error": "cannot open log " + log_path() + ": " + str(e)[:120]};
    }
    try {
        # start_new_session detaches it from this terminal's process group, so
        # closing the shell (or the TUI) does not take the scheduler with it —
        # which is the entire point.
        proc = subprocess.Popen(argv, cwd=project_root(), stdout=handle, stderr=handle,
                                stdin=subprocess.DEVNULL, start_new_session=True);
    } except Exception as ex {
        return {"ok": False, "error": "could not spawn: " + str(ex)[:200]};
    }
    # The child writes the pidfile; confirm it actually came up rather than
    # reporting success at a process that died on import. A crash returns early
    # through proc.poll() below, so a generous window costs nothing on failure;
    # it only stops a slow-but-healthy start from being reported as dead. A cold
    # CI runner spends ~35s restoring the compiled app before the daemon's first
    # line, which a 30s window missed by a fraction of a second.
    waited = 0.0;
    while waited < DAEMON_READY_S {
        if daemon_running() {
            return {"ok": True, "pid": read_pid(DAEMON_PID), "log": log_path(),
                    "graph": graph_path(), "interval_s": interval_s};
        }
        if proc.poll() is not None {
            return {"ok": False, "error": "daemon exited immediately (rc="
                    + str(proc.returncode) + ") — see " + log_path()};
        }
        time.sleep(0.5);
        waited += 0.5;
    }
    return {"ok": False, "error": "daemon did not report ready in " + str(int(DAEMON_READY_S)) + "s — see " + log_path()};
}

def daemon_stop(timeout_s: int = 30) -> dict[str, any] {
    # Marked FIRST, and marked even when nothing was running: `sigil-agent daemon stop`
    # means "stay stopped", and without the marker the very next CLI command
    # would start it straight back up.
    mark_stopped();
    pid = read_pid(DAEMON_PID);
    if (pid <= 0) or (not pid_alive(pid)) {
        clear_pidfile(DAEMON_PID);
        _clear_state();
        return {"ok": False, "error": "not running"};
    }
    try {
        os.kill(pid, int(signal.SIGTERM));
    } except Exception as e {
        return {"ok": False, "error": "could not signal pid " + str(pid) + ": " + str(e)[:120]};
    }
    waited = 0.0;
    while waited < timeout_s {
        if not pid_alive(pid) {
            clear_pidfile(DAEMON_PID);
            _clear_state();
            return {"ok": True, "pid": pid};
        }
        time.sleep(0.5);
        waited += 0.5;
    }
    # A tick that is mid-solve can legitimately outlast the grace period. Say so
    # instead of escalating to SIGKILL behind the operator's back.
    return {"ok": False, "error": "pid " + str(pid) + " still running after "
            + str(timeout_s) + "s (a job may be mid-run) — `kill -9 " + str(pid) + "` to force"};
}

def daemon_status() -> dict[str, any] {
    running = daemon_running();
    st = _read_state();
    jobs = cron_list();
    armed = len([j for j in jobs if j["enabled"] and (int(j["next_run_ms"]) > 0)]);
    out = {
        "running": running,
        "pid": read_pid(DAEMON_PID) if running else 0,
        "graph": graph_path(),
        "log": log_path(),
        "jobs": len(jobs),
        "armed": armed,
        "next_due_ms": next_due_ms(),
        "interval_s": int(st.get("interval_s", 0)) if st else 0,
        "uptime_s": 0,
        "service": service_status(),
        "bridges": running_bridges(),
        "channels": [b["name"] for b in wanted_bridges() if b["ready"]]
    };
    if running and st.get("started_ms") {
        out["uptime_s"] = int((now_ms() - int(st["started_ms"])) / 1000);
    }
    return out;
}

def daemon_logs(n: int = 40) -> str {
    p = Path(log_path());
    if not p.exists() { return "(no daemon log yet at " + log_path() + ")"; }
    try {
        lines = p.read_text(errors="replace").splitlines();
    } except Exception as e {
        return "(could not read " + log_path() + ": " + str(e)[:120] + ")";
    }
    return "\n".join(lines[-n:]) if lines else "(daemon log is empty)";
}

# ---------------------------------------------------------------------------
# OS service integration — start at login, restart on crash
# ---------------------------------------------------------------------------
def _launcher() -> str {
    # Prefer the `sigil` launcher next to the project (the file behind `sigil-agent`); it pins cwd and PATH the
    # same way an interactive run does. Fall back to the jac binary directly.
    cand = os.path.join(project_root(), "sigil");
    if os.path.exists(cand) { return cand; }
    return _jac_bin();
}

def _is_mac() -> bool {
    return platform.system() == "Darwin";
}

def plist_path() -> str {
    return os.path.expanduser("~/Library/LaunchAgents/" + SERVICE_LABEL + ".plist");
}

def unit_path() -> str {
    return os.path.expanduser("~/.config/systemd/user/sigil.service");
}

def service_path() -> str {
    return plist_path() if _is_mac() else unit_path();
}

def service_status() -> str {
    # installed | absent — whether the OS will start the daemon at login.
    return "installed" if os.path.exists(service_path()) else "absent";
}

def _service_env() -> list[any] {
    # [name, value] the login service runs with. launchd and systemd start it
    # with a bare PATH, which finds neither jac in ~/.local/bin nor the CLIs a
    # tier or a job may drive (claude, ollama under nvm or Homebrew). Record the
    # PATH of the shell that installed the service, the jac this Sigil runs on,
    # and SIGIL_SERVICE_SERVE so the service brings the Observatory up too.
    out: list[any] = [["SIGIL_SERVICE_SERVE", "1"], ["SIGIL_JAC", _jac_bin()]];
    pth = str(os.environ.get("PATH") or "");
    if pth { out.append(["PATH", pth]); }
    home = str(os.environ.get("SIGIL_HOME") or "");
    if home { out.append(["SIGIL_HOME", home]); }
    return out;
}

def _xml(s: str) -> str {
    return str(s).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
}

def _plist_body(interval_s: int) -> str {
    launcher = _launcher();
    envxml = "";
    for kv in _service_env() {
        envxml += "    <key>" + _xml(str(kv[0])) + "</key><string>" + _xml(str(kv[1])) + "</string>" + chr(10);
    }
    return ('<?xml version="1.0" encoding="UTF-8"?>' + chr(10)
        + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
        + '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">' + chr(10)
        + '<plist version="1.0"><dict>' + chr(10)
        + '  <key>Label</key><string>' + SERVICE_LABEL + '</string>' + chr(10)
        + '  <key>ProgramArguments</key><array>' + chr(10)
        + '    <string>' + launcher + '</string>' + chr(10)
        + '    <string>daemon</string>' + chr(10)
        + '    <string>run</string>' + chr(10)
        + '    <string>' + str(interval_s) + '</string>' + chr(10)
        + '  </array>' + chr(10)
        + '  <key>WorkingDirectory</key><string>' + project_root() + '</string>' + chr(10)
        + '  <key>EnvironmentVariables</key><dict>' + chr(10) + envxml + '  </dict>' + chr(10)
        + '  <key>RunAtLoad</key><true/>' + chr(10)
        + '  <key>KeepAlive</key><true/>' + chr(10)
        + '  <key>StandardOutPath</key><string>' + log_path() + '</string>' + chr(10)
        + '  <key>StandardErrorPath</key><string>' + log_path() + '</string>' + chr(10)
        + '</dict></plist>' + chr(10));
}

def _unit_body(interval_s: int) -> str {
    launcher = _launcher();
    envlines = "";
    for kv in _service_env() {
        # Quoted whole: systemd splits an unquoted Environment= value on spaces.
        envlines += "Environment=\"" + str(kv[0]) + "=" + str(kv[1]).replace("\"", "\\\"") + "\"" + chr(10);
    }
    return ("[Unit]" + chr(10)
        + "Description=Sigil agent daemon (scheduler, channels and the Observatory)" + chr(10)
        + "After=network-online.target" + chr(10) + chr(10)
        + "[Service]" + chr(10)
        + "Type=simple" + chr(10)
        + "WorkingDirectory=" + project_root() + chr(10)
        + envlines
        + "ExecStart=" + launcher + " daemon run " + str(interval_s) + chr(10)
        + "Restart=always" + chr(10)
        + "RestartSec=10" + chr(10)
        + "StandardOutput=append:" + log_path() + chr(10)
        + "StandardError=append:" + log_path() + chr(10) + chr(10)
        + "[Install]" + chr(10)
        + "WantedBy=default.target" + chr(10));
}

def _run(argv: list[any]) -> str {
    try {
        p = subprocess.run(argv, capture_output=True, text=True, timeout=60);
    } except Exception as e {
        return str(e)[:200];
    }
    return "" if p.returncode == 0 else (str(p.stderr or p.stdout or "")[:300]);
}

def service_install(interval_s: int = 30) -> dict[str, any] {
    path = service_path();
    body = _plist_body(interval_s) if _is_mac() else _unit_body(interval_s);
    try {
        Path(path).parent.mkdir(parents=True, exist_ok=True);
        Path(path).write_text(body);
    } except Exception as e {
        return {"ok": False, "error": "could not write " + path + ": " + str(e)[:160]};
    }
    if _is_mac() {
        _run(["launchctl", "unload", path]);          # idempotent re-install
        err = _run(["launchctl", "load", "-w", path]);
    } else {
        _run(["systemctl", "--user", "daemon-reload"]);
        err = _run(["systemctl", "--user", "enable", "--now", "sigil.service"]);
    }
    return {"ok": not err, "path": path, "error": err,
            "manager": "launchd" if _is_mac() else "systemd"};
}

def service_uninstall() -> dict[str, any] {
    path = service_path();
    if not os.path.exists(path) {
        return {"ok": False, "error": "no service installed at " + path};
    }
    if _is_mac() {
        _run(["launchctl", "unload", "-w", path]);
    } else {
        _run(["systemctl", "--user", "disable", "--now", "sigil.service"]);
    }
    try {
        Path(path).unlink();
    } except Exception as e {
        return {"ok": False, "error": "could not remove " + path + ": " + str(e)[:160]};
    }
    if not _is_mac() { _run(["systemctl", "--user", "daemon-reload"]); }
    return {"ok": True, "path": path};
}
