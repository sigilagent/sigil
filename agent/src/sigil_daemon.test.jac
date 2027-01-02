# Tests for sigil_daemon — annex of sigil_daemon.jac (`jac test sigil_daemon.jac`).
# No daemon is started here: what is asserted is the paths it would use and the
# service units it would write, which is where a silent mistake would hide (a
# unit pointing at the wrong directory starts a DIFFERENT agent).

import os;

test "the daemon reports the same graph the CLI uses" {
    # This asserted `sigil.db` by name and so kept passing while it was false:
    # jac keys a SUBDIRECTORY entry's store to that script's filename, and
    # sigil enters through src/main.jac, so the CLI has been writing main.db
    # since main.jac moved out of the root. The invariant is that the daemon
    # names whatever the entry script actually resolves to — not a fixed name.
    g = graph_path();
    assert g == store_path(), g;
    assert g.endswith(os.path.basename(entry_script()).replace(".jac", ".db")), g;
    assert g.startswith(project_root()), "the graph must live under the project, not the caller's cwd";
}

test "state, logs and pidfiles live under SIGIL_HOME" {
    assert log_path().startswith(sigil_home());
    assert state_path().startswith(sigil_home());
    assert log_path().endswith("daemon.log");
}

test "status is honest when nothing is running" {
    s = daemon_status();
    assert "running" in s;
    assert "graph" in s and str(s["graph"]) == graph_path();
    assert int(s["armed"]) >= 0;
    assert str(s["service"]) in ["installed", "absent"];
}

test "stopping a daemon that is not running is refused, not pretended" {
    if not daemon_running() {
        r = daemon_stop();
        assert not r["ok"];
        assert "not running" in str(r["error"]);
    }
}

test "the launchd plist names the label, the project dir and the log" {
    body = _plist_body(45);
    assert SERVICE_LABEL in body;
    assert "<string>daemon</string>" in body;
    assert "<string>run</string>" in body;
    assert "<string>45</string>" in body;
    # the working directory is the whole ballgame: jac resolves the graph store
    # against it, so a unit that omits it would boot a second, empty agent
    assert project_root() in body;
    assert log_path() in body;
    assert "<key>KeepAlive</key><true/>" in body;
}

test "the systemd unit restarts, pins the directory, and appends to the log" {
    body = _unit_body(45);
    assert "ExecStart=" in body;
    assert "daemon run 45" in body;
    assert ("WorkingDirectory=" + project_root()) in body;
    assert "Restart=always" in body;
    assert log_path() in body;
    assert "WantedBy=default.target" in body;
}

test "the service unit runs the launcher, which pins cwd for itself" {
    launcher = _launcher();
    assert launcher, "a service with no program to run is not a service";
    assert os.path.isabs(launcher);
}

# --- autostart ------------------------------------------------------------
# The scheduler comes up because someone used the CLI. What has to hold is that
# it stays DOWN when it was put down on purpose, and that eight terminals
# reaching this at once produce one daemon rather than eight.

test "a deliberate stop sticks, and an explicit start lifts it" {
    # Run against a run dir of our own. ensure_daemon answers "already running"
    # before it ever looks at the marker, and since autostart every machine
    # anyone has used sigil on HAS a daemon running — read the real $SIGIL_HOME
    # and this asserts the state of the developer's box, not the decision.
    import os;
    import tempfile;
    prev = os.environ.get("SIGIL_HOME") or "";
    os.environ["SIGIL_HOME"] = tempfile.mkdtemp(prefix="sigil-daemon-test-");
    clear_stopped();
    assert daemon_optout() == False;
    mark_stopped();
    assert daemon_optout() == True;
    # ensure_daemon must decline while the marker is there, and say why
    r = ensure_daemon();
    assert r["started"] == False;
    assert r["reason"] == "stopped deliberately";
    clear_stopped();
    assert daemon_optout() == False;
    if prev { os.environ["SIGIL_HOME"] = prev; } else { del os.environ["SIGIL_HOME"]; }
}

test "SIGIL_NO_DAEMON declines before anything is spawned" {
    import os;
    clear_stopped();
    prev = os.environ.get("SIGIL_NO_DAEMON") or "";
    os.environ["SIGIL_NO_DAEMON"] = "1";
    r = ensure_daemon();
    assert r["started"] == False;
    assert r["reason"] == "SIGIL_NO_DAEMON";
    if prev { os.environ["SIGIL_NO_DAEMON"] = prev; } else { del os.environ["SIGIL_NO_DAEMON"]; }
}

test "an api_call child never starts a scheduler of its own" {
    # api_call spawns one child per HTTP request; a daemon per request is not a
    # daemon. The guard is the env var the proxy already sets.
    import os;
    clear_stopped();
    prev = os.environ.get("SIGIL_API_CHILD") or "";
    os.environ["SIGIL_API_CHILD"] = "1";
    r = ensure_daemon();
    assert r["started"] == False;
    assert r["reason"] == "api child";
    if prev { os.environ["SIGIL_API_CHILD"] = prev; } else { del os.environ["SIGIL_API_CHILD"]; }
}

test "the autostart backoff stops a broken daemon costing every command a spawn" {
    _note_attempt();
    assert _backoff_ok() == False;
    import os;
    try { os.remove(_attempt_path()); } except Exception as e { }
    assert _backoff_ok() == True;
}


test "work the daemon fired never starts services of its own" {
    # Regression: the daemon runs each tick as `jac run main.jac -- cron ...`,
    # an ORDINARY command, so it took the CLI autostart and every tick spawned
    # another Observatory. One `sigil-agent daemon start` left two supervisors racing
    # for port 8199 — and `serve stop` knows a single pidfile, so the surplus
    # could not be cleaned up. daemon_run exports SIGIL_CHILD for every child.
    import os;
    clear_stopped();
    prev = os.environ.get("SIGIL_CHILD") or "";
    os.environ["SIGIL_CHILD"] = "1";
    r = ensure_daemon();
    assert r["started"] == False;
    assert r["reason"] == "internal child";
    if prev { os.environ["SIGIL_CHILD"] = prev; } else { del os.environ["SIGIL_CHILD"]; }
}

test "the login service brings the Observatory up and carries PATH and jac" {
    # A login service starts with a bare PATH: without these the jac in
    # ~/.local/bin and the CLIs a tier drives (claude, ollama) are not found.
    old = os.environ.get("PATH");
    os.environ["PATH"] = "/opt/tools/bin:/usr/bin:/bin";
    plist = _plist_body(30);
    unit = _unit_body(30);
    if old is None { del os.environ["PATH"]; } else { os.environ["PATH"] = str(old); }
    assert "<key>EnvironmentVariables</key>" in plist;
    assert "<key>SIGIL_SERVICE_SERVE</key><string>1</string>" in plist;
    assert "<key>PATH</key><string>/opt/tools/bin:/usr/bin:/bin</string>" in plist;
    assert ("<key>SIGIL_JAC</key><string>" + _jac_bin() + "</string>") in plist;
    assert "Environment=\"SIGIL_SERVICE_SERVE=1\"" in unit;
    assert "Environment=\"PATH=/opt/tools/bin:/usr/bin:/bin\"" in unit;
}

test "plist values are escaped" {
    assert _xml("a&b<c>") == "a&amp;b&lt;c&gt;";
}

test "a second scheduler waits for the first instead of ticking beside it" {
    # Two schedulers fire every due job twice, and the second run times out on
    # the first one's uncommitted rows. A held claim makes the next one wait.
    import fcntl;
    import threading;
    os.makedirs(run_dir(), exist_ok=True);
    first = open(scheduler_lock_path(), "a+");
    fcntl.flock(first.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB);
    _STOP["now"] = False;
    t = threading.Timer(0.3, lambda { _STOP["now"] = True; });
    t.start();
    assert _claim_scheduler(0.05) is None, "it must not run while another scheduler holds the claim";
    t.join();
    _STOP["now"] = False;
    first.close();                       # the first scheduler exits
    second = _claim_scheduler(0.05);
    assert second is not None, "once the first is gone, the waiting one takes over";
    second.close();
}

test "a failed tick's log line keeps the error, not just the traceback frames" {
    err = "  233 |     job +>:Fired:+> run;\n  at _fire() src/cron.jac:232\n  at cron_tick() src/cron.jac:274\nSerializationError: could not serialize access due to concurrent update";
    line = _tick_error(err);
    assert "could not serialize access" in line;
    assert "_fire" in line;
}
