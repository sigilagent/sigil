"""Exec-approvals — OpenClaw parity: the security gate around risky (exec) tools.

OpenClaw's model: effective policy is the STRICTER of `tools.exec.security`
(deny | allowlist | full) and `tools.exec.ask` (off | on-miss | always), plus a
per-agent allowlist and a pending-approval flow (allow-once/allow-always/deny).
Sigil models the policy + allowlist + pending approvals on the graph; any
exec-capable tool consults `check_exec(cmd)` before running.
"""

import from .sigil_core { awaken, Soul }
import from .sigil_cron { now_ms }

edge Governs: any --> any {}    # Soul -> ExecPolicy
edge Allows: any --> any {}     # ExecPolicy -> AllowRule
edge Pending: any --> any {}    # ExecPolicy -> Approval
edge Audited: any --> any {}    # ExecPolicy -> Approval (elevated break-glass allows, for audit)

node ExecPolicy {
    has security: str = "allowlist";   # deny | allowlist | full
    has ask: str = "on-miss";          # off | on-miss | always
    has elevated_until_ms: int = 0;    # break-glass: while now < this, the gate allows everything (audited)
}

node AllowRule { has pattern: str; }

node Approval {
    has cmd: str;
    has status: str = "pending";       # pending | allow-once | allow-always | deny | used (a spent allow-once)
    has ts: float = 0.0;
}

def _ts() -> float { import time; return time.time(); }

def _policy() -> ExecPolicy {
    soul = awaken();
    found = [soul -->[?:ExecPolicy]];
    if found { return found[0]; }
    p = ExecPolicy();
    soul +>:Governs:+> p;
    return p;
}

def approvals_get() -> dict[str, any] {
    p = _policy();
    rules = [r.pattern for r in [p -->[?:AllowRule]]];
    pend = [{"cmd": a.cmd, "status": a.status} for a in [p -->[?:Approval]] if a.status == "pending"];
    remaining = p.elevated_until_ms - now_ms();
    return {
        "security": p.security, "ask": p.ask, "allowlist": rules, "pending": pend,
        "elevated": remaining > 0, "elevated_ms_left": (remaining if remaining > 0 else 0)
    };
}

def approvals_elevate(minutes: int) -> str {
    # break-glass: bypass the gate for a bounded window (every allow is audited)
    p = _policy();
    mins = minutes if minutes > 0 else 15;
    p.elevated_until_ms = now_ms() + (mins * 60000);
    return "elevated (break-glass) for " + str(mins) + " min — every exec is now allowed and audited";
}

def approvals_deescalate() -> str {
    p = _policy();
    p.elevated_until_ms = 0;
    return "de-escalated — the exec gate is active again";
}

def _audit_elevated(p: ExecPolicy, cmd: str) {
    p +>:Audited:+> Approval(cmd=cmd, status="elevated-allow", ts=_ts());
}

def elevated_audit() -> list[any] {
    p = _policy();
    return [{"cmd": a.cmd, "ts": a.ts} for a in [p -->[?:Approval]] if a.status == "elevated-allow"];
}

def approvals_set(security: str, ask: str) -> str {
    p = _policy();
    if security { p.security = security; }
    if ask { p.ask = ask; }
    return "exec policy: security=" + p.security + " ask=" + p.ask;
}

def allowlist_add(pattern: str) -> str {
    p = _policy();
    for r in [p -->[?:AllowRule]] { if r.pattern == pattern { return "already allowed: " + pattern; } }
    p +>:Allows:+> AllowRule(pattern=pattern);
    return "allowlisted: " + pattern;
}

def allowlist_remove(pattern: str) -> str {
    p = _policy();
    for r in [p -->[?:AllowRule]] { if r.pattern == pattern { del r; return "removed: " + pattern; } }
    return "not in allowlist: " + pattern;
}

def _matches(cmd: str, patterns: list[any]) -> bool {
    # bare-name match (first token) or prefix/glob-prefix
    import fnmatch;
    tok = cmd.strip().split(" ")[0] if cmd.strip() else "";
    for pat in patterns {
        p2 = str(pat);
        if fnmatch.fnmatch(cmd, p2) or fnmatch.fnmatch(tok, p2) or cmd.startswith(p2) { return True; }
    }
    return False;
}

glob PENDING_CAP: int = 100;   # most pending approvals kept before the oldest are dropped

def _pend(p: ExecPolicy, cmd: str) -> dict[str, any] {
    # Deduplicate. Headless — a daemon-fired job, an agent retrying — nobody is
    # at a prompt to answer, so the same blocked command comes back around every
    # run and used to mint a fresh Approval node each time. The queue grew until
    # `sigil-agent approvals` was unreadable and the graph carried thousands of copies
    # of one question. One question, asked once, with the time it was last asked.
    pending = [a for a in [p -->[?:Approval]] if a.status == "pending"];
    for a in pending {
        if a.cmd == cmd {
            a.ts = _ts();
            return {"decision": "approval-pending", "cmd": cmd,
                    "reason": "awaiting operator approval (asked before)"};
        }
    }
    if len(pending) >= PENDING_CAP {
        ranked = sorted(pending, key=_by_ts);
        for old in ranked[:(len(pending) - PENDING_CAP) + 1] { del old; }
    }
    p +>:Pending:+> Approval(cmd=cmd, status="pending", ts=_ts());
    return {"decision": "approval-pending", "cmd": cmd, "reason": "awaiting operator approval"};
}

def _by_ts(a: Approval) -> float {
    return float(a.ts);
}

def approvals_pending() -> list[any] {
    # The queue an operator actually has to work through. Headless runs answer
    # nothing themselves, so this is where a blocked daemon job shows up.
    p = _policy();
    rows = [a for a in [p -->[?:Approval]] if a.status == "pending"];
    return [{"cmd": a.cmd, "ts": a.ts, "age_s": int(_ts() - a.ts)}
            for a in sorted(rows, key=_by_ts, reverse=True)];
}

def approvals_clear() -> str {
    p = _policy();
    n = 0;
    for a in [p -->[?:Approval]] {
        if a.status == "pending" { del a; n += 1; }
    }
    return "cleared " + str(n) + " pending approval(s)";
}

def peek_exec(cmd: str) -> str {
    # What the gate WOULD say — "allow" | "deny" | "ask" — without saying it.
    # `check_exec` is not a predicate: a miss queues an Approval and an elevated
    # allow writes an audit record, so asking it just to render a table would fill
    # the operator's pending queue with questions nobody asked. Read-only views
    # (`/skills`, `sigil-agent tools`) ask here instead.
    p = _policy();
    if p.elevated_until_ms > now_ms() { return "allow"; }
    if p.security == "deny" { return "deny"; }
    rules = [r.pattern for r in [p -->[?:AllowRule]]];
    if p.security == "full" { return "ask" if p.ask == "always" else "allow"; }
    if _matches(cmd, rules) { return "ask" if p.ask == "always" else "allow"; }
    if (p.ask == "on-miss") or (p.ask == "always") { return "ask"; }
    return "deny";
}

def check_exec(cmd: str) -> dict[str, any] {
    # The gate an exec tool consults. Returns decision: allow | deny | approval-pending.
    p = _policy();
    # break-glass overrides the policy while the elevated window is open (every allow audited)
    if p.elevated_until_ms > now_ms() {
        _audit_elevated(p, cmd);
        return {"decision": "allow", "reason": "elevated (break-glass) until " + str(p.elevated_until_ms)};
    }
    if p.security == "deny" {
        return {"decision": "deny", "reason": "exec.security=deny"};
    }
    # A one-time grant ("allow once") is spent by the next run of exactly that
    # command. Until this, `approve(..., "allow-once")` recorded the decision
    # and nothing ever read it back, so the command just queued again.
    for a in [p -->[?:Approval]] {
        if (a.status == "allow-once") and (a.cmd == cmd) {
            a.status = "used";
            return {"decision": "allow", "reason": "approved once by the operator"};
        }
    }
    rules = [r.pattern for r in [p -->[?:AllowRule]]];
    if p.security == "full" {
        if p.ask == "always" { return _pend(p, cmd); }
        return {"decision": "allow", "reason": "exec.security=full"};
    }
    # allowlist mode
    if _matches(cmd, rules) {
        if p.ask == "always" { return _pend(p, cmd); }
        return {"decision": "allow", "reason": "allowlisted"};
    }
    if (p.ask == "on-miss") or (p.ask == "always") { return _pend(p, cmd); }
    return {"decision": "deny", "reason": "not allowlisted, ask=off"};
}

def approve(cmd_prefix: str, decision: str) -> str {
    p = _policy();
    for a in [p -->[?:Approval]] {
        if (a.status == "pending") and a.cmd.startswith(cmd_prefix) {
            a.status = decision;
            if decision == "allow-always" { p +>:Allows:+> AllowRule(pattern=a.cmd.split(" ")[0]); }
            return "resolved '" + a.cmd[:40] + "' -> " + decision;
        }
    }
    return "no pending approval matching: " + cmd_prefix;
}

glob DECISIONS: list[str] = ["allow-once", "allow-always", "deny"];

def approve_exact(cmd: str, decision: str, pattern: str = "") -> dict[str, any] {
    # The console's answer to one pending approval. It matches the WHOLE command:
    # `approve` matches a prefix, which suits a typed CLI and not a button next
    # to one specific command. "allow-always" allowlists `pattern`, or the
    # command's first word when none is given (what `approve` has always done).
    if decision not in DECISIONS {
        return {"ok": False, "error": "decision must be one of: " + ", ".join(DECISIONS)};
    }
    p = _policy();
    for a in [p -->[?:Approval]] {
        if (a.status == "pending") and (a.cmd == cmd) {
            a.status = decision;
            a.ts = _ts();
            rule = "";
            if decision == "allow-always" {
                rule = pattern.strip() if pattern.strip() else (cmd.strip().split(" ")[0] if cmd.strip() else "");
                if rule { allowlist_add(rule); }
            }
            return {"ok": True, "cmd": cmd, "decision": decision, "rule": rule};
        }
    }
    return {"ok": False, "error": "no pending approval for: " + cmd[:80]};
}

def approvals_history(n: int = 40) -> list[any] {
    # Decided approvals, newest first: what the operator (or a spent one-time
    # grant) said about each command that asked.
    p = _policy();
    rows = [a for a in [p -->[?:Approval]] if a.status != "pending"];
    ranked = sorted(rows, key=_by_ts, reverse=True);
    return [{"cmd": a.cmd, "status": a.status, "ts": a.ts} for a in ranked[:n]];
}
