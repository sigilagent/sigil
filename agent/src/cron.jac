"""Cron / scheduled jobs — OpenClaw parity, but jobs live ON THE GRAPH (no jobs.json).

Schedule kinds match OpenClaw: `at` (one-shot ISO/epoch/relative), `every` (fixed
interval), `cron` (5/6-field expression + tz). Jobs persist as CronJob nodes off the
Soul; each fire records a CronRun (the "background task" record) and runs the job's
task through solve(). One-shot `at` jobs auto-delete after a successful run.

Firing is `cron_tick()`, and something has to call it. `cron_daemon()` is that
something: a blocking loop the CLI owns (`sigil-agent cron daemon`), running on the same
local root the rest of the CLI writes to. That detail is load-bearing — a `jac
start` server puts scheduled work on its own system-user root, a different graph
from the one `sigil-agent cron add` writes to, so a server-side scheduler would tick an
empty Soul forever. `api_cron_tick` exists for an external driver (launchd, an
outer cron) and ticks whichever graph its process owns.

The due-time arithmetic is compiled NATIVE (`na def compute_next`) — a pure integer
hot path over timestamps, the kind of thing the native codespace is for.
"""

import os;
import time;
import subprocess;
import from .sigil_core { awaken, Soul }
import from .agent { run_task }
import from .hooks { fire_hooks }
import from .channels { message_send }
import from .sigil_cron { now_ms, parse_at, cron_next, cron_valid, local_tz, describe_schedule }
import from .sigil_api { report_for }
import from .sigil_runtime {
    write_pidfile, clear_pidfile, process_running, _jac_bin, entry_script, project_root,
    graph_write
}

edge Schedules: any --> any {}   # Soul -> CronJob
edge Fired: any --> any {}       # CronJob -> CronRun

glob RUN_HISTORY: int = 50;   # CronRuns kept per job; older fires are pruned

node CronJob {
    has name: str;
    has kind: str = "at";          # at | every | cron
    has spec: str = "";            # at: epoch-ms ; every: seconds ; cron: expression
    has tz: str = "";           # "" = the host's local wall clock; "UTC" is explicit
    has task: str = "";            # the system-event / prompt run when the job fires
    has channel: str = "";         # optional delivery target: "<channel>" or "<channel>:<peer>"
    has wake: bool = True;
    has delete_after_run: bool = False;
    has enabled: bool = True;
    has next_run_ms: int = 0;
    has runs: int = 0;
    has errors: int = 0;
    has last_status: str = "pending";
}

node CronRun {
    has started_ms: int = 0;
    has ok: bool = False;
    has summary: str = "";
}

# ---------------------------------------------------------------------------
# Due-time arithmetic. The SAME routine is compiled to a native LLVM binary in
# cron_native.jac (built with `jac nacompile`) — pure int math over
# timestamps, the native pathway per the design ask. (Inline `na def` hits an
# ICE in this jaclang build, so the native artifact is the standalone binary
# and this in-process copy stays on the Python codespace.)
# ---------------------------------------------------------------------------
def compute_next(kind_code: int, interval_s: int, at_ms: int, now_ms: int) -> int {
    if kind_code == 1 {
        if interval_s <= 0 { return now_ms; }
        return now_ms + (interval_s * 1000);
    }
    return at_ms;
}

def _schedule_next(job: CronJob, from_ms: int) -> int {
    if job.kind == "every" {
        return compute_next(1, int(job.spec or "0"), 0, from_ms);
    }
    if job.kind == "cron" {
        return cron_next(job.spec, from_ms, job.tz);
    }
    return compute_next(0, 0, int(job.spec or "0"), from_ms);
}

# ---------------------------------------------------------------------------
# Job management (graph mutations).
# ---------------------------------------------------------------------------
def _jobs(soul: Soul) -> list[CronJob] {
    return [soul -->[?:CronJob]];
}

def cron_add(name: str, kind: str, spec: str, task: str,
             tz: str = "", channel: str = "", delete_after_run: bool = False) -> dict[str, any] {
    soul = awaken();
    resolved = spec;
    if kind == "at" { resolved = str(parse_at(spec)); }   # normalize to epoch-ms
    # Refuse a schedule we cannot compute rather than accepting it and firing at
    # some hour nobody asked for. This is the whole reason cron_next returns 0
    # instead of guessing.
    if kind == "cron" and not cron_valid(spec) {
        return {"ok": False, "name": name, "kind": kind, "next_run_ms": 0,
                "delete_after_run": False,
                "error": "not a schedulable cron expression: '" + str(spec) + "'"};
    }
    if kind == "every" {
        try { secs = int(spec or "0"); } except Exception as e { secs = 0; }
        if secs <= 0 {
            return {"ok": False, "name": name, "kind": kind, "next_run_ms": 0,
                    "delete_after_run": False,
                    "error": "'every' needs a positive interval in seconds, got '" + str(spec) + "'"};
        }
    }
    job = CronJob(name=name, kind=kind, spec=resolved, task=task, tz=tz,
                  channel=channel, delete_after_run=(delete_after_run or (kind == "at")));
    soul +>:Schedules:+> job;
    job.next_run_ms = _schedule_next(job, now_ms());
    return {"ok": True, "name": job.name, "kind": job.kind, "next_run_ms": job.next_run_ms,
            "delete_after_run": job.delete_after_run};
}

def cron_list() -> list[any] {
    soul = awaken();
    out: list[any] = [];
    for j in _jobs(soul) {
        out.append({"name": j.name, "kind": j.kind, "spec": j.spec, "enabled": j.enabled,
                    "tz": j.tz, "zone": (j.tz or local_tz() or "local"),
                    "schedule": describe_schedule(j.kind, j.spec, j.tz),
                    "next_run_ms": j.next_run_ms, "runs": j.runs, "errors": j.errors,
                    "last_status": j.last_status, "task": j.task[:60]});
    }
    return out;
}

def cron_show(name: str) -> dict[str, any] {
    soul = awaken();
    for j in _jobs(soul) {
        if j.name == name {
            return {"name": j.name, "kind": j.kind, "spec": j.spec, "tz": j.tz,
                    "task": j.task, "channel": j.channel, "enabled": j.enabled,
                    "next_run_ms": j.next_run_ms, "runs": j.runs, "errors": j.errors,
                    "last_status": j.last_status, "delete_after_run": j.delete_after_run};
        }
    }
    return {};
}

def cron_runs(name: str) -> list[any] {
    soul = awaken();
    for j in _jobs(soul) {
        if j.name == name {
            return [{"started_ms": r.started_ms, "ok": r.ok, "summary": r.summary[:120]}
                    for r in [j -->[?:CronRun]]];
        }
    }
    return [];
}

def cron_remove(name: str) -> str {
    soul = awaken();
    for j in _jobs(soul) {
        if j.name == name { del j; return "removed cron job '" + name + "'"; }
    }
    return "no such cron job: " + name;
}

def cron_enable(name: str, on: bool) -> str {
    soul = awaken();
    for j in _jobs(soul) {
        if j.name == name {
            j.enabled = on;
            # Re-arm from now: a job disabled for a week has a next_run in the
            # past, and re-enabling it should mean "from here", not "immediately
            # and then catch up".
            if on and (j.kind != "at") { j.next_run_ms = _schedule_next(j, now_ms()); }
            return name + (" enabled" if on else " disabled");
        }
    }
    return "no such cron job: " + name;
}

# ---------------------------------------------------------------------------
# Firing.
# ---------------------------------------------------------------------------
def parse_target(spec: str) -> list[str] {
    # A job's delivery target is "<channel>" or "<channel>:<peer>" — the peer half
    # is how a Telegram chat id or a Slack channel id rides along without adding a
    # field to CronJob (and without the schema drift that would cost every
    # existing install). Returns ["", ""] for no target.
    #
    # No peer means "the person": message_send resolves an empty peer to whoever
    # last wrote on that channel. The old default peer "cron" was a recipient no
    # provider has: WhatsApp refuses anything but a user:<id>, Telegram has no
    # chat "cron", so a job set to deliver on a bare channel reached nobody.
    raw = str(spec or "").strip();
    if not raw { return ["", ""]; }
    if ":" in raw {
        bits = raw.split(":", 1);
        chan = bits[0].strip();
        peer = bits[1].strip();
        return [chan, peer] if chan else ["", ""];
    }
    return [raw, ""];
}

def _deliver(job: CronJob, text: str) -> None {
    parts = parse_target(job.channel);
    target = str(parts[0]);
    if not target { return None; }
    try {
        r = message_send(target, str(parts[1]), text);
        # A refused transport is already in the daemon log (message_send); a
        # send that never got that far (no one has written on the channel yet)
        # is said here, or the job "delivers" its results to nobody.
        if not r.get("ok") {
            print("tick: " + job.name + " result not delivered on '" + target + "': " + str(r.get("error") or "")[:160], flush=True);
        }
    } except Exception as e {
        print("cron: delivery to '" + target + "' failed: " + str(e)[:160]);
    }
    return None;
}

def _prune_runs(job: CronJob) -> None {
    hist = [job -->[?:CronRun]];
    if len(hist) <= RUN_HISTORY { return; }
    for r in hist[:len(hist) - RUN_HISTORY] { del r; }
}

def _fire(job: CronJob, t: int) -> dict[str, any] {
    # Run one job. A job that raises must not take the tick down with it — the
    # next job in the loop is somebody else's schedule.
    fire_hooks("cron_fired", job.name);
    ok = False;
    summary = "";
    relearn_sig = "";
    try {
        # Deliver first, improve after: a low grade on a scheduled run recompiles
        # once the result is sent (_relearn_after), not in the middle of the run.
        os.environ["SIGIL_DEFER_RELEARN"] = "1";
        try { res = run_task(job.task, ""); }
        finally { os.environ.pop("SIGIL_DEFER_RELEARN", None); }
        ok = "DONE ok" in str(res["trace"]);
        if "relearn after delivery" in str(res["trace"]) { relearn_sig = str(res.get("signature") or ""); }
        summary = str(res["result"]);
        if not ok {
            # A failed run's result is usually empty, so the run record said
            # nothing (59 of hackernews_agentic_ai's 78 runs failed without a
            # word). Keep the trace lines that say why, ahead of any result.
            fail_lines: list[str] = [str(ln).strip() for ln in str(res["trace"]).splitlines()
                   if ("FAIL" in str(ln)) or ("not rewriting" in str(ln)) or ("transient failure" in str(ln))
                      or str(ln).strip().startswith("mutate failed") or str(ln).strip().startswith("same failure")];
            summary = ("\n".join(fail_lines) + ("\n" + summary if summary.strip() else "")) if fail_lines else summary;
        }
    } except Exception as e {
        ok = False;
        summary = "job raised: " + str(e)[:400];
    }
    # Recorded in a write of its own, committed on the spot: the run took
    # minutes, and the record must not wait for this process to exit holding
    # the job's rows (a sibling then times out on them).
    def _record() -> bool { return _record_run(job, t, ok, summary); }
    rec = graph_write(_record, "cron record " + job.name);
    if not rec["ok"] {
        # This process held the graph for the whole run while the channel
        # bridge, the console and the scheduler committed to it, so its view is
        # stale and the save is refused (WriteConflict: "changed concurrently").
        # That used to drop the record silently: the job ran, its side effects
        # landed, and runs/errors froze. A fresh process reads the current graph.
        why = str(rec["error"])[:160];
        res = _record_fresh(job.name, t, ok, summary);
        # "tick: " so the daemon relays it into its log (_report_tick).
        print("tick: run of " + job.name + " recorded from a fresh process ("
              + ("ok" if res["ok"] else ("FAILED: " + str(res["error"])[:160])) + "); in-process save failed: " + why, flush=True);
    }
    if ok { _deliver(job, summary); }
    if relearn_sig { _relearn_after(job.name, relearn_sig); }
    return {"name": job.name, "ok": ok, "summary": summary[:400]};
}

def _relearn_after(name: str, sig: str) -> None {
    # The deferred half of the grounded-eval valve. A fresh process: this one
    # has held its graph view for the whole run, and a 20-minute compile on a
    # stale view ends in a WriteConflict that discards the new version. It runs
    # in the tick's process group, so the tick deadline still bounds it.
    argv = [_jac_bin(), "run", "--no-serve", entry_script(), "--", "relearn", sig];
    try {
        r = subprocess.run(argv, cwd=project_root(), capture_output=True, text=True);
        last = [ln for ln in str(r.stdout or "").splitlines() if ln.strip()];
        print("tick: " + name + " graded low; " + (str(last[-1])[:200] if last else ("relearn exited " + str(r.returncode))), flush=True);
    } except Exception as e {
        print("tick: " + name + " graded low; relearn failed: " + str(e)[:160], flush=True);
    }
    return None;
}

def _record_run(job: CronJob, t: int, ok: bool, summary: str) -> bool {
    run = CronRun(started_ms=t, ok=ok, summary=str(summary)[:400]);
    job +>:Fired:+> run;
    job.runs += 1;
    if not ok { job.errors += 1; }
    job.last_status = "ok" if ok else "error";
    _prune_runs(job);
    return True;
}

def cron_record(name: str, started_ms: int, ok: bool, summary: str) -> dict[str, any] {
    # Record a run that happened elsewhere: the fresh-process half of _fire's
    # fallback, reached as the `cron_record` API op.
    def _do() -> bool {
        soul = awaken();
        for j in _jobs(soul) {
            if j.name == name { return _record_run(j, started_ms, ok, summary); }
        }
        return False;
    }
    r = graph_write(_do, "cron record (fresh) " + name);
    if r["ok"] and (not r["data"]) { return {"ok": False, "error": "no such cron job: " + name}; }
    return {"ok": bool(r["ok"]), "error": str(r["error"])};
}

def _record_fresh(name: str, started_ms: int, ok: bool, summary: str) -> dict[str, any] {
    import from .sigil_api { api_call, in_child }
    if in_child() {
        return {"ok": False, "error": "already in an API child process; nothing fresher to ask"};
    }
    r = api_call("cron_record", {"name": name, "started_ms": int(started_ms), "ok": bool(ok),
                                 "summary": str(summary)[:400]}, 300);
    if not r["ok"] { return {"ok": False, "error": str(r["error"])}; }
    d: any = r["data"];
    if isinstance(d, dict) and (not d.get("ok")) { return {"ok": False, "error": str(d.get("error") or "")}; }
    return {"ok": True, "error": ""};
}

def _claim_state(job: CronJob, t: int) -> bool {
    # Take a due job for this firer: move it off "due" BEFORE it runs. True when
    # taken; False when it is not due (any longer) and someone else has it.
    if (not job.enabled) or (job.next_run_ms <= 0) or (job.next_run_ms > t) { return False; }
    if job.kind == "at" {
        # a one-shot is spent the moment it is taken; _rearm retires it after
        job.enabled = False;
        job.next_run_ms = 0;
    } else {
        job.next_run_ms = _schedule_next(job, t);
        if job.next_run_ms <= 0 { job.enabled = False; }
    }
    job.last_status = "running";
    return True;
}

def _claim(job: CronJob, t: int) -> bool {
    # The claim, committed before the job runs. The job used to move to its next
    # due time only AFTER the run, and only when the tick process exited, so for
    # the whole multi-minute run every other firer (a second scheduler, `sigil-agent
    # cron run`, an API tick) still saw it due, fired it again, and they all
    # piled onto the same rows: "canceling statement due to lock timeout ...
    # while inserting index tuple ... in relation anchors". graph_write
    # serializes the check-and-move across processes and commits it at once.
    def _do() -> bool { return _claim_state(job, t); }
    r = graph_write(_do, "cron claim " + job.name);
    return bool(r["ok"]) and bool(r["data"]);
}

def _rearm(job: CronJob, t: int) -> bool {
    # Returns True if the job was consumed (deleted). A one-shot that FAILED used
    # to keep its due time in the past and re-fire on every single tick forever;
    # it retires instead, with its error on the record.
    if job.kind == "at" {
        if job.delete_after_run and job.last_status == "ok" {
            del job;
            return True;
        }
        job.enabled = False;
        job.next_run_ms = 0;
        return False;
    }
    job.next_run_ms = _schedule_next(job, t);
    if job.next_run_ms <= 0 {
        # Only reachable if a cron expression stopped being schedulable; park the
        # job rather than spin on it.
        job.enabled = False;
    }
    return False;
}

def cron_tick() -> dict[str, any] {
    # Fire every due job. Driven by `cron_daemon` (the CLI loop), `sigil-agent cron
    # tick`, or an external driver through `api_cron_tick`.
    soul = awaken();
    t = now_ms();
    fired: list[any] = [];
    armed = 0;
    for j in _jobs(soul) {
        if (not j.enabled) or (j.next_run_ms <= 0) { continue; }
        armed += 1;
        if j.next_run_ms > t { continue; }
        if not _claim(j, t) { continue; }   # another firer has it
        out = _fire(j, t);
        fired.append({"name": out["name"], "ok": out["ok"]});
        if j.kind == "at" {
            # recurring jobs were re-armed by the claim; a one-shot retires now
            def _retire() -> bool { return _rearm(j, t); }
            graph_write(_retire, "cron retire " + j.name);
        }
    }
    return {"now_ms": t, "fired": fired, "count": len(fired), "armed": armed};
}

def cron_run_now(name: str) -> dict[str, any] {
    # Fire one job immediately, on demand, without disturbing its schedule — the
    # "don't make me wait five minutes to find out if it works" button.
    soul = awaken();
    for j in _jobs(soul) {
        if j.name == name {
            out = _fire(j, now_ms());
            if j.kind == "at" { _rearm(j, now_ms()); }
            return {"ok": True, "ran": out};
        }
    }
    return {"ok": False, "error": "no such cron job: " + name};
}

def next_due_ms() -> int {
    # Earliest next_run_ms across enabled jobs, or 0 when nothing is scheduled.
    soul = awaken();
    best = 0;
    for j in _jobs(soul) {
        if (not j.enabled) or (j.next_run_ms <= 0) { continue; }
        if (best == 0) or (j.next_run_ms < best) { best = j.next_run_ms; }
    }
    return best;
}

glob CRON_PID: str = "cron";           # pidfile name under $SIGIL_HOME/run
glob _STOP: dict[str, any] = {"now": False};     # set by SIGTERM/SIGINT, read by the loop

def cron_daemon_running() -> bool {
    return process_running(CRON_PID);
}

def _stop_signal(signum: int, frame: any) -> None {
    _STOP["now"] = True;
    return None;
}

def _install_stop_handlers() -> None {
    # A service manager stops things with SIGTERM. Without a handler the process
    # dies where it stands and leaves its pidfile behind, and the next `status`
    # reports a daemon that isn't there.
    import signal;
    try {
        signal.signal(int(signal.SIGTERM), _stop_signal);
        signal.signal(int(signal.SIGINT), _stop_signal);
    } except Exception as e {
        return None;   # not the main thread — the caller owns shutdown
    }
    return None;
}

def _nap(seconds: int) -> None {
    # Sleep in slices so a stop signal is honored in about a second rather than
    # after a full interval. PEP 475 resumes an interrupted sleep, so the slicing
    # is what makes shutdown prompt.
    left = seconds;
    while (left > 0) and (not _STOP["now"]) {
        time.sleep(1 if left > 1 else left);
        left -= 1;
    }
    return None;
}

def _kill_group(p: any) -> None {
    # The tick and everything it started (skill runs, their helpers).
    try { os.killpg(os.getpgid(p.pid), 9); }   # 9 = SIGKILL
    except Exception as e { try { p.kill(); } except Exception as e2 { } }
    return None;
}

def tick_isolated(timeout_s: int = 1800) -> dict[str, any] {
    # Run one tick in a FRESH process, and not as an optimization.
    #
    # A long-lived jac process serves the graph it loaded at startup: a daemon
    # that called cron_tick() in-process would never see a job added afterwards
    # by `sigil-agent cron add`. That is the same "runs=0 forever" this module exists
    # to end, one level up — the daemon would be running, and still nothing would
    # fire. A subprocess opens the store fresh, so every tick sees every job.
    #
    # The tick blocks until the fired job finishes: one job runs at a time, and a
    # long solve delays the next tick rather than stacking runs on top of it.
    argv = [_jac_bin(), "run", "--no-serve", entry_script(), "--", "cron", "tick"];
    # The deadline is WALL-CLOCK time. subprocess.run's timeout counts on the
    # monotonic clock, which on macOS stops while the machine sleeps: a tick
    # hung on a dead connection across a sleep outlived its 1800s limit by hours
    # (Nov 9), holding every later job. Poll in short slices and compare against
    # time.time(), which does advance across a sleep.
    try {
        # Its own process group, so the deadline can stop the whole run: the
        # tick starts the skill's subprocess, and killing only the tick left
        # that run going on its own for minutes after (Nov 10, 10:30).
        p = subprocess.Popen(argv, cwd=project_root(), stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True, start_new_session=True);
    } except Exception as ex {
        return {"ok": False, "out": "", "err": str(ex)[:300]};
    }
    deadline = time.time() + timeout_s;
    out = "";
    err = "";
    while True {
        try {
            (out, err) = p.communicate(timeout=15);
            break;
        } except subprocess.TimeoutExpired as te {
            if time.time() >= deadline {
                _kill_group(p);
                try { p.communicate(timeout=30); } except Exception as e2 { }
                return {"ok": False, "out": "", "err": "tick exceeded " + str(timeout_s) + "s (killed)"};
            }
        } except Exception as ex2 {
            return {"ok": False, "out": "", "err": str(ex2)[:300]};
        }
    }
    return {"ok": p.returncode == 0, "out": str(out or ""),
            "err": str(err or "")[-600:]};
}

def _report_tick(res: dict[str, any], quiet: bool) -> None {
    if quiet { return None; }
    if not res["ok"] {
        print("cron daemon: tick failed: " + str(res["err"])[:300], flush=True);
        return None;
    }
    for line in str(res["out"]).splitlines() {
        s = line.strip();
        # relay the tick's own report, not jac's startup chatter. The quiet
        # "fired 0, N armed" line stays: it is the heartbeat that says the
        # scheduler is alive AND can see the schedule.
        if s.startswith("tick: ") or s.startswith("  ") { print(s, flush=True); }
    }
    return None;
}

def cron_daemon(interval_s: int = 30, max_ticks: int = 0, quiet: bool = False,
                job_timeout_s: int = 1800) -> dict[str, any] {
    # The blocking scheduler loop. `max_ticks` bounds it for tests; 0 runs until
    # stopped. Every tick is wrapped: a scheduler that dies on one bad job is the
    # failure this whole change exists to end.
    ticks = 0;
    _STOP["now"] = False;
    _install_stop_handlers();
    write_pidfile(CRON_PID);
    if not quiet {
        print("cron daemon: ticking every " + str(interval_s) + "s (ctrl-c to stop)", flush=True);
    }
    try {
        while not _STOP["now"] {
            try {
                _report_tick(tick_isolated(job_timeout_s), quiet);
            } except Exception as e {
                print("cron daemon: tick failed: " + str(e)[:200], flush=True);
            }
            ticks += 1;
            if (max_ticks > 0) and (ticks >= max_ticks) { break; }
            _nap(interval_s if interval_s > 0 else 30);
        }
    } except KeyboardInterrupt as e {
        _STOP["now"] = True;
    } finally {
        clear_pidfile(CRON_PID);
        if not quiet { print("cron daemon: stopped", flush=True); }
    }
    return {"ticks": ticks};
}

# ---------------------------------------------------------------------------
# HTTP driver — for an external scheduler (launchd, systemd timer, an outer
# cron) that would rather POST than hold a process open.
#   POST /walker/api_cron_tick   {}
# ---------------------------------------------------------------------------
walker:pub api_cron_tick {
    can run with Root entry {
        report report_for("cron_tick", {});
    }
}
