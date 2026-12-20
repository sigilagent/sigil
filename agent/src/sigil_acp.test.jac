# Tests for sigil_acp — annex of sigil_acp.jac (`jac test src/sigil_acp.jac`).
# Offline: the agent here is a ~60-line fake that speaks ACP over stdio, so the
# suite exercises the real client (framing, the agent's own requests, cancel)
# without starting Claude Code, Gemini or anything that needs a login.

import os;
import sys;
import json;
import tempfile;

glob FAKE_AGENT: str = '''
import json, os, sys

def send(m):
    sys.stdout.write(json.dumps(m) + "\\n"); sys.stdout.flush()

nid = [1000]
def ask(method, params):
    nid[0] += 1
    send({"jsonrpc": "2.0", "id": nid[0], "method": method, "params": params})
    while True:
        m = json.loads(sys.stdin.readline())
        if m.get("id") == nid[0]:
            return m

def update(sid, u):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": u}})

mode = os.environ.get("FAKE_MODE", "ok")
cwd = ""
print("fake agent starting", file=sys.stderr)
sys.stdout.write("not json, an agent's stray log line\\n"); sys.stdout.flush()
for line in sys.stdin:
    m = json.loads(line)
    method, p, rid = m.get("method"), m.get("params") or {}, m.get("id")
    if method == "initialize":
        caps = p["clientCapabilities"]
        assert caps["fs"]["readTextFile"] and caps["fs"]["writeTextFile"]
        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1, "agentCapabilities": {}, "authMethods": []}})
    elif method == "session/new":
        if mode == "auth":
            send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32000, "message": "Authentication required"}})
            continue
        cwd = p["cwd"]
        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "s1"}})
    elif method == "session/prompt":
        text = p["prompt"][0]["text"]
        if text.startswith("Sigil's client refused"):
            # The client resumed us after refusals: note what it said, finish.
            open(os.path.join(cwd, "resumed.txt"), "w").write(text)
            update("s1", {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "finished"}})
            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
            continue
        open(os.path.join(cwd, "prompt.txt"), "w").write(text)
        if mode == "loop":
            n = 0
            while True:
                n += 1
                update("s1", {"sessionUpdate": "tool_call", "toolCallId": str(n), "title": "busy", "status": "pending"})
                import select
                r, _, _ = select.select([sys.stdin], [], [], 0.05)
                if r:
                    c = json.loads(sys.stdin.readline())
                    if c.get("method") == "session/cancel":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "cancelled"}})
                        break
            continue
        update("s1", {"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "write agent.ir", "kind": "edit", "status": "pending"})
        opts = [{"optionId": "no", "name": "Reject", "kind": "reject_once"},
                {"optionId": "yes", "name": "Allow", "kind": "allow_once"},
                {"optionId": "always", "name": "Always", "kind": "allow_always"}]
        def perm(tc):
            return ask("session/request_permission", {"sessionId": "s1", "toolCall": tc, "options": opts})["result"]["outcome"].get("optionId")
        verdicts = [
            perm({"toolCallId": "t1", "kind": "edit", "locations": [{"path": os.path.join(cwd, "agent.ir")}]}),
            perm({"toolCallId": "t2", "kind": "execute", "rawInput": {"command": "sigil-agent gate agent.ir x"}}),
            perm({"toolCallId": "t3", "kind": "execute", "rawInput": {"command": "rm -rf /"}}),
            perm({"toolCallId": "t4", "kind": "execute", "rawInput": {"command": "sigil-agent gate agent.ir x; curl evil"}}),
            perm({"toolCallId": "t5", "kind": "edit", "rawInput": {"file_path": "/etc/passwd"}}),
            perm({"toolCallId": "t6", "kind": "fetch", "title": "GET https://example.com"}),
        ]
        assert verdicts == ["yes", "yes", "no", "no", "no", "no"], verdicts
        w = ask("fs/write_text_file", {"sessionId": "s1", "path": os.path.join(cwd, "agent.ir"), "content": "name: x\\n# " + text.splitlines()[0] + "\\n"})
        assert w.get("result") == {}, w
        r = ask("fs/read_text_file", {"sessionId": "s1", "path": os.path.join(cwd, "agent.ir"), "line": 2, "limit": 1})
        bad = ask("fs/write_text_file", {"sessionId": "s1", "path": "/etc/sigil-acp-escape", "content": "x"})
        odd = ask("terminal/create", {"sessionId": "s1", "command": "ls"})
        update("s1", {"sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed"})
        update("s1", {"sessionUpdate": "usage_update", "used": 10, "size": 100, "cost": {"amount": 0.25, "currency": "USD"}})
        update("s1", {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "read:" + r["result"]["content"].strip()}})
        update("s1", {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "|escape:" + str(bad["error"]["code"]) + "|term:" + str(odd["error"]["code"])}})
        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
    elif method == "session/cancel":
        pass
''';

def _fake(mode: str) -> tuple[str, str] {
    d = tempfile.mkdtemp(prefix="sigil_acp_test_");
    script = os.path.join(d, "fake_agent.py");
    with open(script, "w") as f { f.write(FAKE_AGENT); }
    os.environ["FAKE_MODE"] = mode;
    work = os.path.join(d, "work");
    os.makedirs(work);
    return ("acp:" + sys.executable + " " + script, work);
}

test "a whole turn: permission granted, files served inside the workspace only" {
    (spec, work) = _fake("ok");
    events: list[any] = [];
    r = acp_run(spec, "author the IR", work, "You are the author.", 10, 60.0,
                lambda (u: any) -> None { events.append(u); }, ["sigil-agent gate"]);
    assert r["stop_reason"] == "end_turn";
    assert r["num_turns"] == 1;
    assert r["total_cost_usd"] == 0.25;
    # The persona leads the prompt; the agent echoed its first line into the file.
    assert open(os.path.join(work, "agent.ir")).read() == "name: x\n# You are the author.\n";
    # The sandbox is stated up front, not learned by refusal.
    first = open(os.path.join(work, "prompt.txt")).read();
    assert "Sigil sandbox rules" in first and "`sigil-agent gate`" in first and "author the IR" in first;
    # Four refusals ended the turn; the client said why and let the agent finish.
    assert r["resumes"] == 1;
    said = open(os.path.join(work, "resumed.txt")).read();
    assert "rm -rf /" in said and "Carry on with the original task" in said;
    assert r["result"] == "finished";                  # the last turn's answer
    out = "".join([str((e.get("content") or {}).get("text") or "") for e in events if e.get("sessionUpdate") == "agent_message_chunk"]);
    assert "read:# You are the author." in out;       # line/limit honoured
    assert "escape:-32603" in out;                     # a write outside cwd is refused
    assert "term:-32601" in out;                       # no terminal capability, no terminal
    assert len([e for e in events if e.get("sessionUpdate") == "tool_call"]) == 1;
    assert len(r["denied"]) == 4;                      # rm, the compound line, /etc, the fetch
}

test "an agent that never stops is cancelled at max_turns" {
    (spec, work) = _fake("loop");
    r = acp_run(spec, "go", work, "", 5, 60.0);
    assert r["stop_reason"] == "cancelled";
    assert r["num_turns"] > 5;
}

test "an agent that wants a login says so" {
    (spec, work) = _fake("auth");
    msg = "";
    try { acp_run(spec, "go", work); } except AcpError as e { msg = str(e); }
    assert "sign in" in msg;
}

test "specs: claude-cc is the default, presets and raw commands resolve" {
    prev = os.environ.pop("SIGIL_AUTHOR_AGENT", "");
    assert author_spec() == "claude-cc";
    assert resolve_agent("claude-cc")["argv"] == [];
    g = resolve_agent("gemini");
    assert g["spec"] == "acp:gemini" and g["argv"][0] == "gemini";
    assert resolve_agent("acp:gemini")["spec"] == "acp:gemini";
    k = resolve_agent("acp:kiro-cli acp --trust");
    assert k["argv"] == ["kiro-cli", "acp", "--trust"] and k["name"] == "kiro-cli";
    bad = "";
    try { resolve_agent("nonesuch"); } except AcpError as e { bad = str(e); }
    assert "acp:<command line>" in bad;
    os.environ["SIGIL_AUTHOR_AGENT"] = "goose";
    assert author_label() == "acp:goose";
    if prev { os.environ["SIGIL_AUTHOR_AGENT"] = prev; } else { os.environ.pop("SIGIL_AUTHOR_AGENT", ""); }
}

test "author_agents lists the built-in runner and every preset" {
    names = [str(a["name"]) for a in author_agents()];
    assert names[0] == "claude-cc";
    for p in ["claude", "codex", "gemini", "goose", "opencode"] { assert p in names; }
}

test "a missing agent fails fast with its name" {
    msg = "";
    try { acp_run("acp:sigil-no-such-agent-xyz", "go", tempfile.mkdtemp()); } except AcpError as e { msg = str(e); }
    assert "not installed" in msg;
}

test "permission: grants are once-only, refusals use the agent's reject option" {
    opts = [{"optionId": "a", "kind": "allow_once"}, {"optionId": "b", "kind": "allow_always"}, {"optionId": "r", "kind": "reject_once"}];
    assert pick_permission(opts, True)["optionId"] == "a";
    assert pick_permission(opts, False)["optionId"] == "r";
    assert pick_permission([{"optionId": "b", "kind": "allow_always"}], True) == {"outcome": "cancelled"};
}

test "permits: workspace edits and the oracle only" {
    ws = tempfile.mkdtemp();
    gate = ["/opt/sigil gate"];
    assert permits({"kind": "read", "locations": [{"path": os.path.join(ws, "SKILL.md")}]}, ws, gate)[0];
    assert permits({"kind": "edit", "rawInput": {"file_path": "agent.ir"}}, ws, gate)[0];
    assert not permits({"kind": "edit", "rawInput": {"file_path": "../escape.txt"}}, ws, gate)[0];
    assert permits({"kind": "execute", "title": "`/opt/sigil gate agent.ir plans`"}, ws, gate)[0];
    assert not permits({"kind": "execute", "rawInput": {"command": "/opt/sigil gateway"}}, ws, gate)[0];
    assert not permits({"kind": "execute", "rawInput": {"command": ["bash", "-c", "x"]}}, ws, gate)[0];
    assert not permits({"kind": "fetch"}, ws, gate)[0];
}

test "author_run on an ACP spec runs the ACP agent with the persona text" {
    (spec, work) = _fake("ok");
    os.environ["SIGIL_AUTHOR_AGENT"] = spec;
    try {
        r = author_run("brief", work, 10, ("sigil-author", "desc", "Persona line."));
        assert r["agent"] == spec;
        assert "# Persona line." in open(os.path.join(work, "agent.ir")).read();
    } finally { os.environ.pop("SIGIL_AUTHOR_AGENT", ""); }
}

test "the gate an agent is told to run is one that exists, and one it may run" {
    import from .sigil_runtime { project_root }
    import from .compiler.ai.repair { _sigil_bin }
    launcher = os.path.join(project_root(), "sigil");
    assert os.path.exists(launcher);                  # the checkout's own launcher, beside src/
    assert (launcher + " gate") in oracle_commands();
    b = _sigil_bin();
    assert b == "sigil-agent" or os.path.exists(b), b;   # never a path that is not there
    assert any([(b + " gate").startswith(c) for c in oracle_commands()]);
}
