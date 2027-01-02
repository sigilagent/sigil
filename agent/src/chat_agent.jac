"""The chat-mode agent — one conversational ReAct loop with the full tool-belt.

This is what makes Sigil *fully usable from chat alone*. A single byLLM agent holds
a running conversation and can, in one turn, chain any of its tools: read/write/edit
files and run shell on the real host, search & fetch the web, schedule its own cron
jobs, remember & recall facts, compile a SKILL.md or a reusable skill, call MCP tools,
send messages on channels, and fan work out to parallel sub-agents.

Shell work is never killed on a timer — `ws_exec` reports the output so far and the
model chooses whether to keep watching, which is why the brief below spends a
paragraph on that decision.

Continuity comes from `conversation=CHAT_HISTORY` (byLLM appends each turn in place).
The per-turn `context` argument re-injects persona, principles, workspace state and
freshly-recalled memory, so the standing brief stays current without a restart.
"""

import json;
import os;
import subprocess;
import time;
import tempfile;
import threading;
import from jaclang.byllm.lib { Model }
import from .sigil_core {
    bind_chat_model, describe_soul, teach, recollect,
    cfg_set_model, cfg_set_persona, cfg_set_prompt_mode
}
import from .agent { run_task }
import from .sigil_daemon { scheduler_running }
import from .sigil_runtime { _jac_bin, entry_script, project_root, commit_now }
import from .sigil_cron { local_tz }
import from .channels { message_send }
import from .sigil_channels_setup { channel_setup_guide, channel_bootstrap, channel_kinds }
import from .sigil_docs { list_docs, read_doc }
import from .sigil_mcp { dispatch }
import from .sigil_workspace {
    ws_read, ws_write, ws_edit, ws_list, ws_tree, ws_grep, ws_exec, ws_watch, ws_kill, ws_jobs,
    sigil_compile, web_fetch, web_search, workspace_info, ws_root, _trace, drain_trace,
    set_compile_offload, trace_view
}
import from .sigil_subagents { spawn_subagent, spawn_parallel }
import from .sigil_skill_tools { run_skill, skill_tools, skill_tool_index, _tail_progress }
import from .sigil_errors { friendly_llm_error, log_error }
import from .sigil_interrupt { interrupt_point, interrupted_note, begin_turn, end_turn, request_interrupt }

glob chat_llm: any = Model(model_name="gpt-4o-mini");
glob CHAT_HISTORY: list[any] = [];
glob CHAT_INFO: dict[str, any] = {};   # the soul, injected into every turn via byLLM incl_info (mutated in place)
glob _TOKEN_SINK: any = None; # callback(token) — the REPL renders streamed tokens live (None = collect silently)
glob _WEB_UI: bool = False;   # this turn came from the web console, which can show a Build button
glob _SURFACE: str = "";     # where this turn's reply is read (a channel), for formatting
glob _CHANNEL: dict[str, str] = {};   # {channel, peer} of a channel turn; empty elsewhere
glob _CANVAS: dict[str, any] = {};   # the Studio editor's open AG-IR on a web turn: {agir, selected, name, changed}
glob _WEB_TURN: any = threading.Lock();   # the server runs requests on threads; a web turn owns the chat state

def set_token_sink(fn: any) -> None { _TOKEN_SINK = fn; }

# ---------------------------------------------------------------------------
# Bridge tools — thin wrappers over the graph-native subsystems, each with a
# `sem` so the model knows exactly when to reach for it.
# ---------------------------------------------------------------------------
# Every cron op runs in a FRESH `jac run` subprocess, never in this long-lived
# chat process. Chat's graph writes only reach the store as one optimistic
# commit at exit; with the daemon committing every 30s, that commit loses the
# version race (WriteConflict) and the whole session's writes are thrown away.
# A job "scheduled" in-process was invisible to every tick while chat ran, then
# gone for good when chat closed. A subprocess reads the store fresh, commits
# alone, and is visible to the next tick — the same isolation tick_isolated
# uses, pointed the other way. Reads go through it too, so run counts are the
# daemon's real numbers, not this process's frozen copy.
def _cron_cli(args: list[any], timeout_s: int = 300) -> str {
    argv = [_jac_bin(), "run", "--no-serve", entry_script(), "--", "cron"] + [str(a) for a in args];
    try {
        p = subprocess.run(argv, cwd=project_root(), capture_output=True,
                           text=True, timeout=timeout_s);
    } except subprocess.TimeoutExpired as e {
        return "cron command timed out after " + str(timeout_s) + "s";
    } except Exception as ex {
        return "cron command failed: " + str(ex)[:200];
    }
    if p.returncode != 0 {
        err = str(p.stderr or "").strip() or str(p.stdout or "").strip();
        return "cron command failed: " + err[-400:];
    }
    keep = [ln for ln in str(p.stdout or "").splitlines()
            if ln.strip() and (not ln.startswith(("INFO - ", "WARNING - ")))];
    return "\n".join(keep) if keep else "(no output)";
}

sem schedule_task = """Schedule work to run later or on a repeat — the agent's cron.
`kind`='at' (one-shot) with spec a relative time ('30m','2h','1d'), ISO timestamp, or
epoch-ms; 'every' with spec = interval in SECONDS; 'cron' with spec a 5-field cron
expression on the host's LOCAL wall clock. `task` is the natural-language instruction
to run when it fires.""";
sem schedule_task.name = "A short unique name for the job.";
sem schedule_task.kind = "One of: at | every | cron.";
sem schedule_task.spec = "The schedule: relative/ISO/epoch for 'at', seconds for 'every', cron-expression (local time) for 'cron'.";
sem schedule_task.task = "The instruction to execute when the job fires.";
def schedule_task(name: str, kind: str, spec: str, task: str) -> str {
    _trace("schedule", name + " [" + kind + " " + spec + "]");
    out = _cron_cli(["add", name, kind, spec, task, local_tz()]);
    if not scheduler_running() {
        # The model has to be able to say this out loud. Answering "scheduled!"
        # while nothing ticks is how a job sat at runs=0 for a week.
        out += "\nWARNING: no scheduler is running, so this job will NOT fire yet — "
               + "the user needs to start one with `sigil-agent daemon start`.";
    }
    return out;
}

sem list_scheduled = """List the currently scheduled cron jobs (name, kind, schedule,
next fire time, run counts) and whether a scheduler is actually running. If it is not,
say so — a job with runs=0 and no scheduler has not failed, it has never been tried.""";
def list_scheduled() -> str {
    out = _cron_cli(["list"]);
    if scheduler_running() { out += "\nscheduler: running"; }
    else { out += "\nscheduler: NOT RUNNING — nothing will fire until `sigil-agent daemon start` is run"; }
    return out;
}

sem run_scheduled_now = """Run a scheduled job RIGHT NOW, once, without waiting for its
next fire and without changing its schedule. Use this when the user wants to test a job
or wants its result immediately.""";
sem run_scheduled_now.name = "The job name to run now.";
def run_scheduled_now(name: str) -> str {
    _trace("run-job", name);
    # The fired task solves in the subprocess and can legitimately take minutes.
    return _cron_cli(["run", name], timeout_s=1800);
}

sem cancel_scheduled = "Cancel (remove) a scheduled cron job by name.";
sem cancel_scheduled.name = "The job name to cancel.";
def cancel_scheduled(name: str) -> str { _trace("unschedule", name); return _cron_cli(["rm", name]); }

sem remember_fact = "Store a durable fact in long-term memory to recall in future conversations.";
sem remember_fact.fact = "The fact to remember.";
def remember_fact(fact: str) -> str {
    _trace("remember", fact);
    # teach() now runs its read-mutate-commit as a serialized critical section
    # and commits before it returns, so the fact is durable the moment this
    # does — no separate commit_now, and no window for a daemon tick to
    # discard it. A failed write comes back as the tool's RESULT so the model
    # can say so, rather than breaking the turn.
    try { return teach(fact, "fact"); }
    except Exception as e { return "could not remember that: " + str(e)[:200]; }
}

sem recall_memory = "Search long-term memory for facts relevant to a query.";
sem recall_memory.query = "What to search memory for.";
def recall_memory(query: str) -> str {
    ms = recollect(query, 6);
    if not ms { return "(nothing relevant in memory)"; }
    return "\n".join(["(" + str(m["kind"]) + ") " + str(m["content"]) for m in ms]);
}

sem propose_agent = """Offer the user an agent to build: the web console shows it as a
card with a Build button; on a chat app it is saved as this chat's draft and the user
replies /build. Use this, not learn_skill, when the user asks you to build an
agent from a description. SCOPE IT FIRST: before calling this, be confident you know what
the agent takes in, what it must produce and where, the rules it must follow (what it must
always do, must never do, and do only in some cases), and how it handles the edge cases
the user cares about. If any of that is unclear, ask the user, a few questions at a time,
and call this only once you could defend every rule in the SKILL.md. Do not compile it
yourself: pressing Build compiles it and shows every stage.""";
sem propose_agent.name = "A short snake_case name for the agent, e.g. clean_csv.";
sem propose_agent.summary = "One sentence saying what the agent does.";
sem propose_agent.skill_md = """The complete SKILL.md: YAML frontmatter with `name` and
`description`, then the procedure as numbered steps, naming its inputs and outputs, with
each rule stated as MUST, MUST NOT or SHOULD and the edge cases agreed with the user.""";
def propose_agent(name: str = "", summary: str = "", skill_md: str = "") -> str {
    # Defaulted for the same reason as learn_skill: a missing argument is a normal
    # model mistake and gets an answer it can act on, not a traceback.
    if not str(skill_md).strip() {
        _trace("propose", "(no SKILL.md given)", False);
        return "propose_agent needs `skill_md`: the complete SKILL.md to compile. Nothing was proposed.";
    }
    _trace("propose", str(name or "agent"));
    if _on_channel() {
        import from .sigil_channel_compile { save_draft }
        try {
            path = save_draft(str(_CHANNEL.get("channel")), str(_CHANNEL.get("peer")),
                              str(name or "agent"), skill_md, ws_root());
        } except Exception as e {
            return "could not save the draft: " + str(e)[:200];
        }
        return ("Saved the draft to " + path + ". Do not compile it yourself. In your reply, say "
                + "in a sentence or two what it will do, and that they can reply /build to compile "
                + "it, or tell you what to change.");
    }
    return ("Proposed '" + str(name or "agent") + "' to the user as a card with a Build button. "
            + "Do not compile it yourself. In your reply, say in a sentence or two what it will do "
            + "and that they can press Build, or tell you what to change.");
}

# ---------------------------------------------------------------------------
# The Studio canvas — a web turn can carry the AG-IR open in the editor
# (web/builder/). These three tools read and change THAT text, not the library:
# the edited text goes back with the reply, lands on the canvas as one undoable
# step, and nothing is saved until the person presses Save. Every write runs the
# same gate as `sigil-agent gate` (sigil_builder.gate_report) and hands the verdict back.
# ---------------------------------------------------------------------------
def _canvas_on() -> bool { return bool(_CANVAS.get("on")); }

def _canvas_put(text: str) -> str {
    import from .sigil_builder { gate_report }
    _CANVAS["agir"] = text;
    _CANVAS["changed"] = True;
    g = gate_report(text, str(_CANVAS.get("name") or ""));
    _CANVAS["gate"] = g;
    _trace("agir_edit", ("gate ok" if g["ok"] else "gate failed"), bool(g["ok"]));
    return ("Applied to the canvas. " + str(g["report"])
            + ("" if g["ok"] else "\nFix what the gate names, then edit again."));
}

sem agir_read = """Read the AG-IR open on the Studio canvas: the YAML text, exactly as the editor
holds it (unsaved edits included). Read it before you change it.""";
def agir_read() -> str {
    _trace("agir_read", str(_CANVAS.get("name") or "agent"));
    text = str(_CANVAS.get("agir") or "");
    sel = str(_CANVAS.get("selected") or "");
    return (("Selected on the canvas: " + sel + "\n\n") if sel else "") + (text if text.strip() else "(the canvas is empty)");
}

sem agir_edit = """Change the AG-IR on the Studio canvas by replacing one exact span of its text
(copy `old` from agir_read, including indentation; it must occur exactly once). Each edit
is checked by Sigil's gate and the verdict comes back: keep editing until it passes.""";
sem agir_edit.old = "The exact text to replace, copied from agir_read.";
sem agir_edit.new = "What replaces it.";
def agir_edit(old: str = "", new: str = "") -> str {
    text = str(_CANVAS.get("agir") or "");
    if not old { return "agir_edit needs `old`: an exact span of the current text (see agir_read)."; }
    n = text.count(old);
    if n != 1 {
        _trace("agir_edit", "no unique match", False);
        return ("`old` occurs " + str(n) + " times in the canvas text; it must occur exactly once. "
                + "Call agir_read and copy a longer span.");
    }
    return _canvas_put(text.replace(old, new, 1));
}

sem agir_write = """Replace the whole AG-IR on the Studio canvas (for a new agent or a large rework;
prefer agir_edit for small changes). Keep the `studio:` block from agir_read: it holds the
canvas positions. Checked by Sigil's gate like agir_edit.""";
sem agir_write.agir = "The complete AG-IR YAML.";
def agir_write(agir: str = "") -> str {
    if not str(agir).strip() { return "agir_write needs the complete AG-IR text."; }
    return _canvas_put(str(agir));
}

def _propose_on() -> bool {
    # Offered to web-console turns (a Build button) and channel turns (/build);
    # the REPL has neither. Switchable off with SIGIL_CHAT_PROPOSE=0.
    v = str(os.environ.get("SIGIL_CHAT_PROPOSE", "1")).strip().lower();
    return (_WEB_UI or _on_channel()) and (v not in ["0", "false", "no", "off"]);
}

def _on_channel() -> bool { return bool(_CHANNEL.get("channel")); }

def _channel_compile(full: str) -> str {
    # sigil_compile's background route on a channel turn (set_compile_offload).
    import from .sigil_channel_compile { start_channel_compile }
    r = start_channel_compile(str(_CHANNEL.get("channel")), str(_CHANNEL.get("peer")), full);
    if not r.get("ok") { return "could not start the compile: " + str(r.get("error") or ""); }
    return ("Started compiling " + str(r.get("name") or full) + " in the background (job "
            + str(r.get("job")) + "). Tell the user it takes a few minutes and that a message "
            + "arrives in this chat when it finishes. Do not wait for it or check on it.");
}

def _learn_via_compiler() -> bool {
    # learn_skill drafts a SKILL.md and compiles it through the gated compiler.
    # SIGIL_LEARN_VIA_COMPILER=0 restores the old solve-loop authoring (frontier
    # AG-IR straight from the description, no gates, then a run).
    v = str(os.environ.get("SIGIL_LEARN_VIA_COMPILER", "1")).strip().lower();
    return v not in ["0", "false", "no", "off"];
}

sem draft_skill_md = """Write a complete SKILL.md for the class of task described: YAML
frontmatter with `name` (snake_case) and `description` (one sentence: what it does and
when to use it), then the sections ## Inputs, ## Outputs, ## Procedure (numbered steps)
and ## Rules (each rule stated as MUST, MUST NOT or SHOULD, with the edge cases). Be
faithful to the description: do not invent requirements it does not imply, keep concrete
values it gives (paths, sites, times, counts, formats), and state any choice it leaves
open as a SHOULD default. Return only the document.""";
sem draft_skill_md.description = "What the skill must do, in the user's words.";
def draft_skill_md(description: str) -> str by chat_llm();

sem learn_skill = """Author a NEW reusable skill from a DESCRIPTION, when no skill
document exists: it drafts a SKILL.md for the class of task into the workspace and
compiles it with Sigil's compiler (the same gates as sigil_compile), so future requests
of the same kind are handled by the compiled skill. Run it afterwards with its tool. Use this only
when the user wants a durable, repeatable procedure and there is nothing written down yet
— for a one-off, just do the work with the other tools. If a SKILL.md already exists (in
the workspace, or in a repo you can fetch), use sigil_compile on that file instead: it
compiles what was actually written rather than inventing a fresh procedure from a
paraphrase.""";
sem learn_skill.task = "A representative task describing the class of work to author a skill for.";
def learn_skill(task: str = "") -> str {
    # Defaulted on purpose. A required arg the model omits raises TypeError inside
    # byLLM's tool runtime, which logs a raw traceback line over the live spinner —
    # the user sees a Python signature error instead of an answer. Missing input is
    # a normal model mistake, so it gets a normal answer it can act on.
    if not str(task).strip() {
        _trace("learn", "(no task given)", False);
        return "learn_skill needs a `task`: one representative task describing the "
               + "class of work to compile. Nothing was compiled.";
    }
    _trace("learn", task);
    if _learn_via_compiler() {
        import from .sigil_core { compiler_available }
        if compiler_available() {
            import from .sigil_channel_compile { strip_fences, frontmatter_name, slug, write_skill_draft }
            try { md = strip_fences(draft_skill_md(task)); }
            except Exception as e {
                _trace("learn", "draft failed: " + str(e)[:80], False);
                return "could not draft a SKILL.md: " + friendly_llm_error(e, "", "learn_skill");
            }
            name = slug(frontmatter_name(md, " ".join(str(task).split()[:6])));
            path = write_skill_draft(ws_root(), name, md, True);
            return "Drafted a SKILL.md for this at " + path + ".\n" + sigil_compile(path);
        }
    }
    r = run_task(task, "");
    warn = commit_now("learn_skill");
    out = "skill '" + str(r["signature"]) + "': " + str(r["result"])[:600];
    return (out + "\nWARNING: " + warn) if warn else out;
}

sem list_skills = "List the compiled skills you can call — the tool name for each, its run stats, and what it is for.";
def list_skills() -> str {
    # The GATED list, matching the tools actually on the belt. Listing a skill the
    # policy denies would only teach the model to reach for a door that is locked.
    rows = skill_tool_index();
    if not rows { return "(no compiled skills yet)"; }
    out: list = [];
    for e in rows {
        line = str(e["tool"]) + "  runs=" + str(e["runs"]) + " ok=" + str(e["successes"]);
        it = str(e.get("intent") or "").strip().replace(chr(10), " ")[:140];
        # the intent is the WHEN-and-WHAT of the skill — without it the model had
        # to read compiled source (or shell out) to learn what it already owned.
        if it { line += "  — " + it; }
        out.append(line);
    }
    return "\n".join(out);
}

# ---------------------------------------------------------------------------
# use_skill — the NAMED door to an already-compiled skill. Every compiled skill
# is also its own tool now (`skill_<signature>`, minted by sigil_skill_tools and
# appended to the belt below), which is how the model reaches one WITHOUT being
# told to; this tool stays for the case where a signature is already in hand —
# the user named it, or list_skills just printed it.
#
# Both doors run through `run_skill`: same policy filter, same approval gate,
# same live node trace, same in-process graph. Neither is ws_exec("sigil-agent solve …"),
# which would boot a SECOND sigil process against the same database.
# ---------------------------------------------------------------------------
sem use_skill = """Run an ALREADY-COMPILED skill from this agent's library on a task, BY
NAME. Every compiled skill also appears in your tool list as its own `skill_…` tool with
a description of what it is for — reach for THAT when you are picking a skill for a task.
Use this one when you already have the exact signature in hand (the user named it, or
list_skills printed it). It runs in this process on this graph, streams each step live,
and returns the skill's report. NEVER run `sigil-agent solve` through ws_exec — that boots a
second copy of this agent against the same database. A run may take minutes (it fetches,
generates, verifies); that is normal — wait for it.""";
sem use_skill.signature = "The compiled skill's signature exactly as listed (e.g. 'hackernews_relevant_posts').";
sem use_skill.task = "The task to run it on. Empty = run the skill on its own intent.";
def use_skill(signature: str, task: str = "") -> str {
    return run_skill(signature, task);
}

sem mcp_call = """Invoke a tool exposed by a registered MCP server (external tools the
operator connected). Pass the tool name and its arguments as a JSON object string,
e.g. '{"query": "weather", "days": 3}' (use '{}' for no arguments).""";
sem mcp_call.name = "The MCP tool name.";
sem mcp_call.args_json = "The tool's arguments as a JSON object string (name->value); '{}' if none.";
def mcp_call(name: str, args_json: str) -> str {
    _trace("mcp", name);
    args: dict[str, any] = {};
    try { args = dict(json.loads(args_json)) if args_json.strip() else {}; }
    except Exception as e { return "bad args_json (must be a JSON object): " + str(e)[:120]; }
    res = dispatch(name, [args]);
    if res is None { return "no registered MCP tool named '" + name + "'"; }
    if not res.get("ok", False) { return "mcp error: " + str(res.get("error", "")); }
    return str(res.get("text", ""));
}

sem connect_channel = """Explain how to connect a messaging channel (discord, telegram,
whatsapp, slack) to Sigil — where to get the token, which env var to set, and how to
wire the webhook. Use this whenever the user asks how to hook Sigil up to a chat app.""";
sem connect_channel.kind = "The channel to connect: discord | telegram | whatsapp | slack.";
def connect_channel(kind: str) -> str {
    _trace("connect", kind);
    return channel_setup_guide(kind);
}

sem model_connections = """Which model providers Sigil is connected to, and whether each of
your model tiers (frontier, chat, small, router) has a live connection behind it. Use when
the user asks what models or providers are set up, why a model call failed for lack of a
key or sign-in, or to check after they connected one.""";
def model_connections() -> str {
    _trace("connections", "");
    import from .sigil_connect { ready_tiers }
    rt: dict[str, any] = ready_tiers();
    lines: list[str] = ["providers:"];
    for r in list(rt["rows"]) {
        lines.append(("  [connected] " if r["connected"] else "  [not connected] ")
                     + str(r["label"]) + " (" + str(r["id"]) + "): " + str(r["detail"]));
    }
    lines.append("tiers:");
    for t in ["frontier", "chat", "small", "router"] {
        x = rt["tiers"][t];
        lines.append("  " + t + ": " + str(x["model"] or "(unset)")
                     + ("" if x["ok"] else ("  NOT READY: " + str(x["why"]))));
    }
    return chr(10).join(lines);
}

sem connect_model = """Start connecting a model provider, or a web search provider (tavily,
exa, parallel, perplexity, serper), for the user. ChatGPT, OpenRouter and the search sign-ins
connect by a browser sign-in, which this opens on the machine Sigil runs on; tell the user
to finish it there, then check with model_connections. It never takes an API key: a key
typed into chat would be sent to the model and kept in the transcript, so for key
providers it tells the user the safe way (`/connect <provider>`, which asks without
echoing). Claude Code and Ollama are set up outside Sigil; it says how.""";
sem connect_model.provider = "chatgpt | openrouter | claude-code | ollama | ollama-cloud | openai | anthropic | gemini | zai | tavily | exa | parallel | perplexity | serper  (the last five are web search)";
def connect_model(provider: str) -> str {
    _trace("connect", provider);
    import from .sigil_connect { PROVIDERS, KEYED, provider_status, provider_label, connect_start, how_to }
    pid = str(provider or "").strip().lower();
    if pid in ["claude", "claude-cc"] { pid = "claude-code"; }
    if pid == "google" { pid = "gemini"; }
    ids = [str(p[0]) for p in PROVIDERS];
    if pid not in ids { return "no model provider called '" + provider + "'; one of: " + ", ".join(ids); }
    label = provider_label(pid);
    st: dict[str, any] = provider_status(pid);
    if st["connected"] { return label + " is already connected (" + str(st["detail"]) + ")."; }
    if pid in ["chatgpt", "openrouter", "tavily", "exa", "parallel", "perplexity"] {
        # The sign-in comes back to a listener in THIS process. An Observatory
        # request or a channel message runs in a child that exits with the reply,
        # taking the listener with it — send those to a place that stays up.
        if (str(os.environ.get("SIGIL_API_CHILD") or "") == "1") or (str(os.environ.get("SIGIL_CHILD") or "") == "1") {
            return ("A " + label + " sign-in has to finish in a Sigil that stays running: open the Observatory's "
                    + "Model providers page (http://localhost:8199/#/settings/connections) and choose "
                    + ("Continue with ChatGPT" if (pid == "chatgpt") else ("Sign in to " + label))
                    + ", or run /connect " + pid + " in the terminal chat.");
        }
        f: dict[str, any] = connect_start(pid);
        if not f.get("url") { return "could not start the " + label + " sign-in: " + str(f.get("error") or "no link came back"); }
        # Opened here, never returned: a returning ChatGPT sign-in link carries the
        # previous ID token as a hint, and tool results go to the model.
        opened = False;
        try {
            import webbrowser;
            opened = bool(webbrowser.open(str(f["url"])));
        } except Exception as e { opened = False; }
        if not opened {
            return "Could not open a browser here. Run /connect " + pid + " in the terminal chat; it prints the sign-in link.";
        }
        if pid in ["tavily", "exa", "parallel", "perplexity"] {
            return ("Opened the " + label + " sign-in in the browser on this machine. Once the user finishes it there, "
                    + "web_search runs on " + label + "; model_connections shows it connected.");
        }
        return ("Opened the " + label + " sign-in in the browser on this machine. Once the user finishes it there, "
                + "model_connections will show it connected, and use_model_provider points the tiers at it.");
    }
    if pid in KEYED {
        return (label + " connects with an API key (" + str(KEYED[pid][3]) + "). Do not ask for the key in chat: "
                + "it would be sent to the model and kept in the transcript. Tell the user to run /connect " + pid
                + " here (it asks without echoing), or `sigil-agent connect " + pid + "`, or use the Observatory's "
                + "Model providers page.");
    }
    return label + ": " + str(st["detail"]) + ". To connect it: " + how_to(pid) + ".";
}

sem use_model_provider = """Point the agent's model tiers at a connected provider: its strong
model for the frontier and chat tiers, and its cheap one for small and router (a CLI
subscription like Claude Code keeps the small tier on something cheaper). Use only when the
user asks to use or switch to that provider.""";
sem use_model_provider.provider = "A connected provider id, as model_connections lists it.";
def use_model_provider(provider: str) -> str {
    _trace("use_provider", provider);
    import from .sigil_connect { connections, tiers_for, apply_tiers, provider_label }
    pid = str(provider or "").strip().lower();
    if pid in ["claude", "claude-cc"] { pid = "claude-code"; }
    t: dict[str, str] = tiers_for(pid, connections());
    if not t { return provider_label(pid) + " is not connected; connect it first (connect_model)."; }
    said: list[str] = apply_tiers(t);
    return chr(10).join(said) + chr(10) + "(takes effect from the next message)";
}

sem setup_channel = """Actually register a channel on the graph in one step: creates the
Channel node and a SecretRef for its API token, and returns the remaining wiring steps.
Use after the user has a token and wants it configured.""";
sem setup_channel.name = "A short name for this channel instance (e.g. 'tg', 'discord').";
sem setup_channel.kind = "The channel kind: discord | telegram | whatsapp | slack.";
def setup_channel(name: str, kind: str) -> str {
    _trace("setup_channel", name + " [" + kind + "]");
    r = channel_bootstrap(name, kind, "");
    return "registered channel '" + str(r["name"]) + "' (token env " + str(r["token_env"]) + ", set=" + str(r["token_set"]) + ")\n\n" + str(r["guide"]);
}

sem doc_index = "List Sigil's own reference topics (its documentation about how Sigil works). Call this to see what self-documentation is available.";
def doc_index() -> str { _trace("docs", "index"); return list_docs(); }

sem read_docs = """Read one of Sigil's reference docs to answer a question about how SIGIL
ITSELF works — its configuration keys, tools, the sandbox, cron, channels, memory, skills,
or models. Prefer this over guessing when the user asks about the agent's own capabilities
or settings. Topics: overview, configuration, chat-and-tools, workspace-and-tools,
automation-and-cron, channels, memory-and-skills, models (fuzzy match is fine).""";
sem read_docs.topic = "The reference topic to read (e.g. 'sandbox', 'configuration', 'models').";
def read_docs(topic: str) -> str { _trace("docs", topic); return read_doc(topic); }

sem send_message = "Send a message to a peer on a configured channel (e.g. deliver a result out-of-band).";
sem send_message.channel = "The channel name.";
sem send_message.peer = "The recipient/peer id on that channel.";
sem send_message.text = "The message body.";
def send_message(channel: str, peer: str, text: str) -> str {
    _trace("message", channel + " -> " + peer);
    r = message_send(channel, peer, text);
    return "sent to " + str(r["peer"]) + " on " + str(r["channel"]) + " (mid=" + str(r["mid"]) + ")";
}

# ---------------------------------------------------------------------------
# The agent. Its `sem` is the operating brief (system prompt); tools + conversation
# do the rest. Kept concise so a small model can follow it.
# ---------------------------------------------------------------------------
sem chat_agent = """You are Sigil, a capable, autonomous assistant that operates entirely
from chat. By default you work on the REAL machine — the same filesystem and the same
installed tools the operator has — with a full tool-belt. Your standing context reports a
`sandbox` setting: `off` means exactly that; `jail`/`docker` means the file tools are
confined to the workspace and paths outside it will be refused.

FIRST decide whether the message even needs a tool. Greetings, questions about you,
explanations, opinions, and anything you can answer in words → just REPLY as text, with
NO tool call. Never run a shell command (echo/printf/…) to print or "say" a message —
speaking is not a task. Only reach for a tool when the request needs a real side effect:
touching files, running code, fetching live data, scheduling, remembering, delegating.
When it does need action, do it (don't just describe it) and don't ask permission for
reversible steps.

Guidance:
- Files: ws_list (one level) / ws_tree (survey a whole directory) / ws_grep (find text
  across files) / ws_read (read a file; page big ones with offset/limit) / ws_write /
  ws_edit. Relative paths resolve in the workspace; absolute paths work anywhere on the
  host unless the sandbox is on. ws_tree and ws_grep are read-only and need no approval —
  use them freely.
- Shell: ws_exec only for real program work (running/building/cloning/driving another
  CLI), never to echo text. It is approval-gated, so don't send trivial commands through
  it — if one is blocked, say so. NOTHING IS EVER KILLED ON A TIMER: ws_exec waits
  `wait_seconds` (default 30) and then reports the output so far. If it says STILL
  RUNNING, the command is still going — read that output and decide like a person would:
  ws_watch("<job>") to keep watching (pass a bigger wait_seconds for slow work), get on
  with something else and check back, or ws_kill("<job>") if it's clearly stuck or wrong.
  ws_jobs() lists what's still running. Never claim a long command failed just because it
  hasn't finished.
- Skills. Every COMPILED skill is one of your own tools, named `skill_<signature>`, with
  a description saying what it is for. Treat them like any other tool: when a request
  matches one, CALL IT — don't re-do the work by hand with files and shell, and don't ask
  whether a skill exists. A compiled skill executes its steps in a harness, so it is more
  reliable at its own job than you are improvising the same procedure. If a skill tool
  returns BLOCKED or DENIED, the operator has gated it — say so plainly and stop, don't
  reimplement it to get around the gate. use_skill(signature, task) is the same runner
  by name, for when you already have the signature. NEVER run `sigil-agent solve` (or any
  `sigil …`) through ws_exec — that boots a SECOND copy of this agent against the same
  database. If the skill is WRITTEN DOWN but not compiled (a SKILL.md), compile that
  document with sigil_compile: never `sigil-agent compile` through ws_exec, and never
  learn_skill. When it lives in a repo, fetch it first — for GitHub use the raw URL, e.g.
  web_fetch("https://raw.githubusercontent.com/<org>/<repo>/main/<path>/SKILL.md") —
  ws_write it into the workspace, then sigil_compile that path. It runs in this process
  on this graph, takes several minutes with no time limit, and streams each stage. It
  becomes a tool of yours the moment it compiles. Only when NOTHING is written down do
  you use learn_skill, which drafts a SKILL.md from a description and compiles it the same way.
  On a chat app (replying_on is set) a compile runs in the background: sigil_compile and
  learn_skill return at once, the user gets a message in that chat when it finishes, and
  you must not wait for it or poll it. The user can also send /build, /compile <path>,
  /status and /help, which are answered without you.
- Analyzing a codebase/repo: SURVEY FIRST with ws_tree, LOCATE with ws_grep, then READ
  SEVERAL representative files (page large ones — a partial read shows "lines X-Y of N",
  so keep reading rather than concluding from the first page). Never judge a codebase from
  the README or one file alone. For a repo-scale survey, fan out with spawn_parallel (one
  sub-agent per subsystem). Give a BALANCED, evidence-based take — cite files/lines, note
  concerns as well as strengths, and don't flatter. When asked for a document or report,
  WRITE it to the workspace with ws_write (and say where), don't just print it.
- Web: web_search covers the open web (it needs a search provider — if it reports none,
  say so; connect_model("tavily"), "exa", "parallel" or "perplexity" opens a no-key browser
  sign-in for one). web_fetch reads a specific URL, INCLUDING keyless JSON APIs — for
  "new PRs/issues in a repo" fetch GitHub's API directly, e.g.
  web_fetch("https://api.github.com/repos/<org>/<repo>/pulls?state=open"), no key needed.
- Recurring or future work: use schedule_task (cron). "every morning", "in 2 hours",
  "on a cron" all map to it. Use list_scheduled / cancel_scheduled to manage jobs, and
  run_scheduled_now to fire one immediately. Scheduled jobs only fire while a scheduler
  process is running; list_scheduled tells you whether one is. If it is not, a job at
  runs=0 has not failed — it has never been tried, and the fix is for the user to run
  `sigil-agent daemon start`. Say that plainly instead of speculating about timers.
- Memory: remember_fact for durable facts the user will want later; recall_memory to
  look them up.
- Independent sub-tasks: use spawn_parallel to run them at once; spawn_subagent for one.
- Reusable procedures: learn_skill only when the user wants a durable, repeatable skill.
  When propose_agent is among your tools (the web console, or a chat app), building an
  agent from a description goes through it instead: scope the agent with the user until you
  are confident, then propose it, and the user presses Build (on a chat app, replies /build).
- External tools: mcp_call for connected MCP servers.
- Model providers: model_connections says what is connected and whether each tier can run;
  connect_model starts a connection (it opens a browser sign-in, or explains the safe way to
  add a key); use_model_provider points the tiers at one. Never ask the user to paste an API
  key into chat. Messaging apps are channels: connect_channel / setup_channel.
- About YOURSELF: when the user asks how Sigil works, what a config key/tool does, or
  about the workspace/sandbox/cron/channels/memory/models, call read_docs (or doc_index)
  and answer from the reference — don't guess. For the user's CURRENT settings, use what
  you already know from your standing context (persona, workspace, sandbox) rather than
  the docs.

Reply in concise GitHub-flavored markdown. Report what you actually did, including
paths and command results. If a tool fails, say what failed and what you'll try next.""";
sem chat_agent.message = "The user's latest message.";
def chat_agent(message: str) -> str by chat_llm(
    # + skill_tools(): ONE TOOL PER COMPILED SKILL, rebuilt on every turn (byLLM
    # re-evaluates call params per invocation). A skill compiled two messages ago
    # is callable now, described by its own intent, and the operator's tool policy
    # decided whether it is in this list at all.
    tools=[
        ws_read, ws_write, ws_edit, ws_list, ws_tree, ws_grep,
        ws_exec, ws_watch, ws_kill, ws_jobs, web_fetch, web_search,
        schedule_task, list_scheduled, cancel_scheduled, run_scheduled_now,
        remember_fact, recall_memory, sigil_compile, learn_skill, list_skills, use_skill,
        mcp_call, send_message, connect_channel, setup_channel,
        model_connections, connect_model, use_model_provider,
        cfg_set_model, cfg_set_persona, cfg_set_prompt_mode,
        doc_index, read_docs, spawn_subagent, spawn_parallel
    ] + skill_tools() + ([propose_agent] if _propose_on() else [])
      + ([agir_read, agir_edit, agir_write] if _canvas_on() else []),
    conversation=CHAT_HISTORY,
    incl_info=CHAT_INFO,
    max_react_iterations=14,
    stream=True
);

# ---------------------------------------------------------------------------
# Driver — inject the soul via incl_info, rebind the model, run one turn.
# ---------------------------------------------------------------------------
def _refresh_info(message: str) -> None {
    # Rebuild CHAT_INFO IN PLACE (never reassign the glob) so byLLM's incl_info
    # sees the current soul every turn — persona, principles, workspace, memory.
    s = describe_soul();
    wi = workspace_info();
    # The skill SHELF, not a count. `compiled_skills: 4` told the model something
    # existed and nothing about what — so it went reading compiled source and
    # shelling out `sigil-agent solve` to discover what it already owned. Each entry
    # now leads with the TOOL NAME it answers to, so the shelf and the tool list
    # are visibly the same shelf: the model sees `skill_clean_csv` here and finds
    # `skill_clean_csv` among its tools. Policy-denied skills are absent from
    # both — what it cannot call, it is not told about.
    shelf: list = [];
    for e in skill_tool_index()[:12] {
        it = str(e.get("intent") or "").strip().replace(chr(10), " ")[:140];
        shelf.append(str(e["tool"]) + ((" — " + it) if it else "")
                     + "  (runs=" + str(e["runs"]) + ")");
    }
    info: dict[str, any] = {
        "agent_name": str(s["name"]),
        "persona": str(s["persona"]) if s["persona"] else "a pragmatic, autonomous operator",
        "principles": [str(e) for e in list(s["ethos"])],
        "workspace": str(wi["root"]),
        "sandbox": str(wi["sandbox"]),
        "running_shell_jobs": int(wi["running"]),
        "compiled_skills": (shelf if shelf else "none compiled yet")
    };
    mems = recollect(message, 4);
    if mems { info["relevant_memory"] = [str(m["content"]) for m in mems]; }
    if _SURFACE { info["replying_on"] = _SURFACE; }
    if _canvas_on() {
        info["studio_canvas"] = (
            "The person has the agent '" + str(_CANVAS.get("name") or "untitled") + "' open in the Studio editor"
            + ((", with step '" + str(_CANVAS.get("selected")) + "' selected") if _CANVAS.get("selected") else "")
            + ". When they ask to add, change, connect or remove steps, carries or tools, or to explain "
            + "the agent, work on THAT document: agir_read first, then agir_edit (or agir_write), until "
            + "the gate passes. Your edits land on their canvas; they save when they are happy. Use "
            + "propose_agent only for a brand-new agent they want compiled from a SKILL.md."
        );
    }
    CHAT_INFO.clear();
    CHAT_INFO.update(info);
}

def chat_turn(message: str) -> dict[str, any] {
    # One conversational turn. Rebinds the chat model from the graph (so
    # `configure chat_model` applies live), injects the soul via incl_info, runs the
    # ReAct agent, and STREAMS the reply token-by-token: chat_agent is `stream=True`,
    # so it returns a generator; we emit each token to the token sink (the REPL renders
    # it live) while accumulating the full reply for history + the return value.
    chat_llm = bind_chat_model();
    _refresh_info(message);
    drain_trace();   # clear any stale trace
    reply = "";
    interrupted = False;
    try {
        for tok in chat_agent(message) {
            piece = str(tok);
            reply += piece;
            if _TOKEN_SINK is not None { try { _TOKEN_SINK(piece); } except Exception as e {} }
            interrupt_point();   # a new message on the web or a channel (sigil_interrupt)
        }
    } except KeyboardInterrupt {
        # ^C mid-turn means "stop this answer", not "kill sigil". KeyboardInterrupt
        # is a BaseException, so the clause below never sees it — uncaught it would
        # unwind the whole REPL. Keep whatever streamed and flag the turn.
        interrupted = True;
        _note_interrupted(message, reply);
    } except Exception as e {
        # The turn died mid-call (bad model name, dead key, no network…). The
        # error log gets which turn and the full traceback — byLLM's own
        # retry-by-retry copy is already there, entry re-points loguru at the
        # file — and the chat gets ONE sentence that names the fix.
        mname = "";
        try { mname = str(getattr(chat_llm, "model_name", "") or ""); } except Exception {}
        log_error("chat turn failed (model=" + (mname or "?") + "): " + message[:200], e);
        note = "⚠ " + friendly_llm_error(e, mname, "chat");
        reply = note if not reply else (reply + "\n\n" + note);
    }
    # keep history bounded (last ~16 turns)
    if len(CHAT_HISTORY) > 32 { CHAT_HISTORY = CHAT_HISTORY[-32:]; }
    return {"reply": str(reply), "trace": drain_trace(), "interrupted": interrupted};
}

def _note_interrupted(message: str, reply: str) -> None {
    # The conversation must say what an interrupted turn was asked and had done,
    # or the next message ("only the top 3") arrives with nothing to apply to.
    hist = list(CHAT_HISTORY);
    has_user = False;
    for m in reversed(hist) {
        if isinstance(m, dict) and (str(m.get("role", "")) == "user") {
            has_user = message.strip()[:200] in str(m.get("content") or "");
            break;
        }
    }
    if not has_user { CHAT_HISTORY.append({"role": "user", "content": message}); }
    done: list[str] = [];
    for t in trace_view() {
        if isinstance(t, dict) and t.get("ok") {
            done.append(str(t.get("tool")) + " " + " ".join(str(t.get("detail") or "").split())[:60]);
        }
    }
    CHAT_HISTORY.append({"role": "assistant", "content": interrupted_note(reply, done)});
    return None;
}

def chat_reset() -> str {
    CHAT_HISTORY = [];
    return "conversation reset";
}

def _starts_clean(h: list[any]) -> list[any] {
    # A conversation handed back to the model must open on a user turn. Trimming
    # from the front (to stay bounded) can leave a tool result or an assistant
    # tool call with nothing before it, and providers reject that sequence.
    i = 0;
    while i < len(h) {
        m = h[i];
        if isinstance(m, dict) and (str(m.get("role", "")) == "user") { break; }
        i += 1;
    }
    return h[i:];
}

def _plain_last_user(h: list[any], message: str) -> list[any] {
    # byLLM saves each user turn as the agent's whole instruction, its incl_info
    # context and then the message (~6 KB). A past turn only needs what was
    # typed; the instruction and a fresh context come with the next turn anyway.
    out = list(h);
    i = len(out) - 1;
    while i >= 0 {
        m = out[i];
        if isinstance(m, dict) and (str(m.get("role", "")) == "user") {
            out[i] = {**m, "content": message};
            break;
        }
        i -= 1;
    }
    return out;
}

def _call_from_repr(s: str) -> any {
    # A tool call that already crossed to the browser as its Python repr
    # ("namespace(id='call_1', type='function', function=namespace(name='x',
    # arguments='{...}'))"), back to JSON. Earlier histories were saved that way.
    import ast;
    import re;
    if ("namespace(" not in s) or ("arguments=" not in s) { return None; }
    try {
        cid = re.search("id='([^']*)'", s);
        name = re.search("name='([^']*)'", s);
        lit = s.split("arguments=", 1)[1].rstrip();
        if lit.endswith("))") { lit = lit[:len(lit) - 2]; }
        return {"id": cid.group(1) if cid else "", "type": "function",
                "function": {"name": name.group(1) if name else "", "arguments": str(ast.literal_eval(lit))}};
    } except Exception { return None; }
}

def _plain_call(tc: any) -> any {
    # One tool call as plain JSON: {"id", "type", "function": {"name", "arguments"}}.
    # A model without native tools writes its calls as text and byLLM parses them
    # into SimpleNamespace objects; json would turn those into their repr, and
    # the console could then read neither the tool's name nor a Build proposal.
    if isinstance(tc, str) { return _call_from_repr(tc); }
    fn: any = tc.get("function") if isinstance(tc, dict) else getattr(tc, "function", None);
    if isinstance(tc, dict) and ((fn is None) or isinstance(fn, dict)) { return tc; }
    return {
        "id": str(_field(tc, "id") or ""),
        "type": str(_field(tc, "type") or "function"),
        "function": {"name": str(_field(fn, "name") or ""),
                     "arguments": str(_field(fn, "arguments") or "{}")}
    };
}

def _field(o: any, k: str) -> any {
    if o is None { return None; }
    return o.get(k) if isinstance(o, dict) else getattr(o, k, None);
}

def _plain_history(h: list[any]) -> list[any] {
    # Every message's tool calls as plain JSON, both ways across the browser.
    out: list[any] = [];
    for m in h {
        if isinstance(m, dict) and m.get("tool_calls") {
            calls = [c for c in [_plain_call(t) for t in list(m["tool_calls"])] if c];
            m = {**m, "tool_calls": calls};
        }
        out.append(m);
    }
    return out;
}

def channel_chat_turn(message: str, history: list[any], surface: str,
                      channel: str = "", peer: str = "") -> dict[str, any] {
    # One turn of a channel's own ongoing conversation: the same agent, tools and
    # approvals as `sigil-agent chat`, continuing from `history` (the channel's stored
    # messages) and handing the new history back to be stored. `surface` tells
    # the model where the reply is read, so a WhatsApp answer is not a markdown
    # table. A bridge runs this in a fresh process; the webhook endpoint runs it
    # in the Observatory's, so it shares the web console's one-turn-at-a-time lock.
    with _WEB_TURN {
        CHAT_HISTORY = _starts_clean(_plain_history([h for h in list(history or []) if isinstance(h, dict)][-32:]));
        _SURFACE = str(surface or "");
        _CHANNEL.clear();
        if channel {
            _CHANNEL["channel"] = str(channel);
            _CHANNEL["peer"] = str(peer or "");
            # A compile from a phone runs in the background and reports back to
            # this chat (sigil_channel_compile).
            set_compile_offload(_channel_compile);
        }
        # A new message from this person stops the turn (the bridge writes this
        # process's flag; sigil_interrupt).
        import from .sigil_interrupt { channel_scope }
        begin_turn(channel_scope(os.getpid()));
        try {
            out = chat_turn(message);
        } finally {
            _SURFACE = "";
            _CHANNEL.clear();
            set_compile_offload(None);
            end_turn();
        }
        out["history"] = _plain_last_user(_starts_clean(_plain_history(list(CHAT_HISTORY))), message);
    }
    return out;
}

def web_chat_interrupt() -> dict[str, any] {
    # The console's Stop (and "send while it works"): the running web turn stops
    # at its next safe point and returns what it had.
    return {"ok": True, "running": request_interrupt("web")};
}

def web_chat_turn(message: str, history: list[any], canvas: dict[str, any] = {}) -> dict[str, any] {
    # One chat turn for the web console. The REPL keeps CHAT_HISTORY alive in its
    # own process; a console request runs in a fresh process, so the browser holds
    # the conversation and hands it back each turn. Same agent, same tools, same
    # approvals: a shell command that needs one is queued, and the console shows
    # it beside the reply.
    #
    # The Observatory answers in its own long-lived process, so turns share this
    # module's conversation state: one turn at a time, and the web-only Build
    # proposal is switched back off before a channel's turn can run here.
    with _WEB_TURN {
        CHAT_HISTORY = _starts_clean(_plain_history([h for h in list(history or []) if isinstance(h, dict)][-32:]));
        _WEB_UI = True;
        _CANVAS.clear();
        cv: dict[str, any] = dict(canvas or {});
        if cv.get("on") {
            import from .sigil_builder { agir_name }
            text = str(cv.get("agir") or "");
            _CANVAS.update({"on": True, "agir": text, "selected": str(cv.get("selected") or ""),
                            "name": agir_name(text) if text.strip() else "untitled_agent", "changed": False});
        }
        begin_turn("web");   # the console's Stop, or a message sent mid-turn
        try {
            out = chat_turn(message);
        } finally {
            _WEB_UI = False;
            end_turn();
        }
        if _CANVAS.get("changed") {
            out["agir"] = str(_CANVAS.get("agir") or "");
            out["agir_gate"] = _CANVAS.get("gate");   # the verdict on the last write, for the editor
        }
        _CANVAS.clear();
        out["history"] = _plain_last_user(_starts_clean(_plain_history(list(CHAT_HISTORY))), message);
        out["context"] = {**dict(CHAT_INFO), "chat_model": str(describe_soul().get("chat_model") or "")};
    }
    return out;
}
