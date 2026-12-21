# Tests for sigil_builder — the Studio editor's backend (`jac test src/sigil_builder.jac`).
# Offline: the gate is the real compiler; the agent that edits is a fake that speaks
# ACP over stdio and rewrites agent.ir, so an edit job runs end to end without a
# model or a login.

import os;
import sys;
import json;
import tempfile;

glob GOOD: str = '''---
name: greet_user
description: Greet a user by name.
---
agir_version: 0.1
types: {}
walker:
  name: GreetUserAgent
  carries:
    task:     { type: str, role: input, doc: "the task, with the person's name" }
    name:     { type: str, produced_by: read_name, doc: "the person's name" }
    greeting: { type: str, produced_by: write_greeting, doc: "a one-sentence greeting" }
nodes:
  - id: read_name
    type: EXTRACT
    output: str
    reads: [task]
    writes: [name]
    doc: "Read the name from the task."
  - id: write_greeting
    type: GENERATE
    output: str
    reads: [name]
    writes: [greeting]
    doc: "Write a one-sentence greeting that includes the name."
  - id: finish
    type: RETURN
    reads: [greeting]
    doc: "Return the greeting."
edges:
  - { from: read_name, to: write_greeting }
  - { from: write_greeting, to: finish }
studio:
  layout:
    read_name: { x: 0, y: 0 }
''';

# A fake ACP agent: reads agent.ir through the client, renames a step's doc,
# writes it back, reports one tool call and a reply.
glob FAKE_EDITOR: str = '''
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
cwd = ""
for line in sys.stdin:
    msg = json.loads(line); method = msg.get("method"); rid = msg.get("id"); p = msg.get("params") or {}
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new":
        cwd = p["cwd"]
        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "s1"}})
    elif method == "session/prompt":
        text = p["prompt"][0]["text"]
        open(os.path.join(os.path.dirname(cwd), "prompt.txt"), "w").write(text)
        send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update":
              {"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Edit agent.ir", "kind": "edit", "status": "pending"}}})
        ir = ask("fs/read_text_file", {"sessionId": "s1", "path": os.path.join(cwd, "agent.ir")})["result"]["content"]
        ir = ir.replace("Write a one-sentence greeting", "Write a warm one-sentence greeting")
        ask("fs/write_text_file", {"sessionId": "s1", "path": os.path.join(cwd, "agent.ir"), "content": ir})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update":
              {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Made the greeting warmer."}}}})
        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
''';

def _home() -> str {
    h = tempfile.mkdtemp(prefix="sigil_builder_test_");
    os.environ["SIGIL_HOME"] = h;
    return h;
}

test "agir_name slugs the frontmatter name" {
    assert agir_name(GOOD) == "greet_user";
    assert agir_name("---\nname: My Agent!\n---\n") == "my_agent";
    assert agir_name("nodes: []") == "untitled_agent";
}

test "gate_report passes a sound IR and names what breaks a broken one" {
    ok = gate_report(GOOD);
    assert ok["ok"], ok["report"];
    assert ok["report"].startswith("gate: ok");
    bad = gate_report(GOOD.replace("to: finish", "to: nowhere"));
    assert not bad["ok"];
    assert "FAILED" in bad["report"];
    junk = gate_report("nodes: [");
    assert not junk["ok"];
}

test "job ids are ours: a request cannot name a path" {
    _home();
    assert _dir("../../etc") == "";
    assert _dir("1700000000000-abcdef") != "";
    assert not run_status("nope")["ok"];
    assert not edit_status("../x")["ok"];
}

test "edit_start refuses an agent the server does not list" {
    _home();
    r = edit_start(GOOD, "make it warmer", [], "acp:/bin/sh -c 'rm -rf /'", "");
    assert not r["ok"];
    assert "unknown" in r["error"];
    assert not edit_start(GOOD, "  ", [], "claude-cc", "")["ok"];
}

test "an edit job: the agent rewrites agent.ir, the result carries the new text and its gate" {
    _home();
    d0 = tempfile.mkdtemp();
    script = os.path.join(d0, "fake_editor.py");
    with open(script, "w") as f { f.write(FAKE_EDITOR); }
    (job, d) = _new_job("edit", {"engine": "acp:" + sys.executable + " " + script, "name": "greet_user"});
    _write(os.path.join(d, "request.json"), json.dumps({
        "agir": GOOD, "message": "make the greeting warmer", "selected": "write_greeting",
        "transcript": [{"role": "user", "text": "hi"}, {"role": "assistant", "text": "hello"}]
    }));
    _write(os.path.join(d, "events.jsonl"), "");
    r = edit_run(job);
    assert r["ok"], r["error"];
    assert r["changed"];
    assert "warm one-sentence greeting" in r["agir"];
    assert r["gate"]["ok"], r["gate"]["report"];
    assert r["reply"] == "Made the greeting warmer.";
    # The brief: the request, the selection, the conversation, and the gate command.
    brief = open(os.path.join(d, "prompt.txt")).read();
    assert "make the greeting warmer" in brief;
    assert "selected the step `write_greeting`" in brief;
    assert "Person: hi" in brief and "You: hello" in brief;
    assert "gate agent.ir greet_user" in brief;
    # Status replays the live tool calls, then the result once the job has exited.
    _write(os.path.join(d, "exit"), "0");
    s = edit_status(job, 0);
    assert s["done"];
    assert [e["title"] for e in s["events"]] == ["Edit agent.ir"];
    assert s["result"]["changed"];
    assert edit_status(job, 1)["events"] == [];
    assert not os.path.exists(os.path.join(d, "work"));   # the scratch workspace is gone
}
