# Chat mode and the tool-belt

`sigil-agent chat` is a conversational, tool-using agent — one running conversation you
can do everything from. It renders replies as markdown, streams a live trace of
every tool call, and prompts inline to approve any gated shell command.

Bare `sigil-agent` on a terminal opens it too, and so does `sigil-agent --claude` alone. When
nothing is listening for a conversation (a pipe, a script, CI) or `SIGIL_URL`
points at a gateway, bare `sigil-agent` prints the help instead; `sigil-agent help` always does.

## The screen

On a real terminal `sigil-agent chat` takes over the whole screen, the way vim or
Claude Code do, and gives your shell back exactly as it was when you leave. The
screen holds a scrollable transcript (your turns, the streamed reply, every tool
call and approval, slash-command output, anything a tool prints), a status row
with what the agent is doing and for how long, a bordered input box, and a
footer with the model, sandbox and skill count.

| key | does |
|---|---|
| `⏎` · `^J` or `⌥⏎` | send · new line |
| `esc` | interrupt the agent (mid-turn) · deny an approval |
| `^C` | interrupt · clear the input · press twice to quit |
| `^D` | quit |
| `PgUp` `PgDn`, mouse wheel | scroll back · `End` returns to the latest |
| `y` / `n` | answer an approval |

Messages typed while the agent is working are queued and sent in order when the
turn ends. The mouse is captured for scrolling, so select text with shift-drag
(option-drag in iTerm2), or use `/copy` to put the last reply on the clipboard.

`sigil-agent chat --classic` (or `SIGIL_TUI=0`) keeps the inline REPL instead, and a
piped or scripted run (stdin or stdout not a terminal) always gets it.

The agent decides first whether a message needs a tool at all. Greetings,
questions, and anything answerable in words get a plain reply. Tools are for real
side effects: files, code, live data, scheduling, memory, delegation.

## The tools

### Files and code

Relative paths resolve in the workspace. Absolute paths reach the real host
unless `sandbox` is on — see [workspace-and-tools](workspace-and-tools.md).

- `ws_list(subdir)` — one directory level. `ws_tree(subdir, depth)` — recursive
  survey, skipping noise dirs like `.git` and `node_modules`, for getting the
  shape of a repo.
- `ws_grep(pattern, path)` — regex search across files, returns `path:line: text`.
- `ws_read(path, offset, limit)` — read a file. Large files are paged
  (line-numbered, with a `lines X-Y of N` header), so read on rather than
  concluding from the first page.
- `ws_write(path, content)` and `ws_edit(path, old, new)`.
- `ws_exec(command, wait_seconds)` — real shell, uncontained by default, through
  the exec-approval gate. Nothing is killed on a timer: it reports the output so
  far and, if the command is still going, a job id. `ws_watch(job_id)` keeps
  watching (new output only), `ws_kill(job_id)` stops it, `ws_jobs()` lists them.
  The agent reads what actually happened and decides whether to wait — see
  [workspace-and-tools](workspace-and-tools.md).

`ws_tree`, `ws_grep` and `ws_read` are read-only and need no approval.

When analyzing a codebase the agent surveys with `ws_tree`, locates with
`ws_grep`, and reads several files before drawing conclusions, fanning out with
`spawn_parallel` for a repo-scale review.

### Web

- `web_search(query)` — open-web search. Tries these in order:
  1. a search sign-in (`sigil-agent connect tavily` · `exa` · `parallel` · `perplexity`, no key)
  2. `BRAVE_API_KEY` / `SERPER_API_KEY` / `FIRECRAWL_API_KEY`
  3. ChatGPT's own search, when a tier runs on your plan
  4. Claude Code's WebSearch, in claude mode
  5. Exa with no account, so it works with nothing set up

  See
  [models](models.md#web-search-providers).
- `web_fetch(url)` — read a specific URL, SSRF-guarded. Works on keyless JSON
  APIs such as `api.github.com`, so "new PRs/issues in a repo" needs no search key.

### Automation

`schedule_task`, `list_scheduled`, `cancel_scheduled`. See
[automation-and-cron](automation-and-cron.md).

### Memory and skills

`remember_fact`, `recall_memory`, `learn_skill`, `list_skills`, plus
`sigil_compile(path)`, which compiles a SKILL.md in-process — never shell out to
`sigil-agent compile`, see [workspace-and-tools](workspace-and-tools.md). More in
[memory-and-skills](memory-and-skills.md).

### Compiled skills — one tool each

Every compiled skill is also a tool of the agent's own, named `skill_<signature>`
and described by the skill's `intent`. The agent reaches for one the way it
reaches for `ws_read`: because the tool list says it exists and what it is for —
no "run the csv-clean skill" required. This is the same surface `sigil-agent mcp-serve`
publishes to Claude Code ([claude-code](claude-code.md)), pointed inward.

The list is rebuilt every turn, so a skill compiled two messages ago is callable
on the next one, with no restart. Sub-agents get the same tools.

`use_skill(signature, task)` still runs one by name, for when the signature is
already in hand. Both doors go through the same gates below.

`sigil-agent tools skills` lists what is on the belt and the gate in front of each;
`/skills` in the REPL shows the same as a `tool` and `gate` column.

### Sub-agents

`spawn_parallel(tasks)` runs independent sub-tasks concurrently, via Jac
`flow`/`wait` over `root`-spawned worker walkers. `spawn_subagent(task)`
delegates one.

### Channels and external

`model_connections()`, `connect_model(provider)` and `use_model_provider(provider)` for
model providers: what is connected, starting a browser sign-in, and pointing the tiers
at one. `connect_model` never takes an API key: a key typed into chat would reach the
model and the transcript, so it sends you to `/connect <provider>`, which asks without
echoing (see [connections](connections.md)).
`connect_channel(kind)` and `setup_channel(name, kind)` for messaging setup (see
[channels](channels.md)), `send_message(channel, peer, text)`, and
`mcp_call(name, args_json)` for registered MCP servers.

### Self-config and docs

`cfg_set_model`, `cfg_set_persona`, `cfg_set_prompt_mode`. `list_docs()` and
`read_docs(topic)` let the agent read this reference to answer questions about
itself.

## Slash commands (in the REPL)

`/help` · `/soul` · `/config` · `/tools` · `/workspace` · `/sandbox <mode>` ·
`/cron` · `/connect [provider]` · `/connections` · `/channels` · `/channel <kind>` · `/skills` · `/docs [topic]` ·
`/model <tier> <name>` · `/remember <fact>` · `/recall <query>` · `/copy` ·
`/reset` · `/clear` · `/exit`.

## Tool policy

Which tools are permitted is governed by `tool_allow` / `tool_deny` /
`tool_profile` on the soul (see [configuration](configuration.md)). Deny wins
over allow.

Compiled skills answer to the policy under their tool name, so
`configure tool_deny skill_clean_csv` takes that skill off the belt — in chat, in
sub-agents, and over `sigil-agent mcp-serve`. A denied skill is not filtered at call
time; it is never listed, so the model is never shown a door it cannot open.

## The skill gate

A compiled skill writes files and shells out, so the agent starting one on its
own goes through the exec-approval gate — the same one in front of `ws_exec`,
keyed `skill:<signature>`:

```
⚠ approve skill  clean_csv  turn messy.csv into a tidy one
    run this skill? [y/N]
```

Answering yes allowlists that skill, so you are asked once, not once per run.
Headless (a daemon tick, a channel message) there is nobody to ask: the run is
refused and the question lands in `sigil-agent approvals pending`, where

```bash
sigil-agent approvals approve "skill:clean_csv" allow-always
sigil-agent approvals allow "skill:*"           # or: let the agent run any of them
```

settles it. The gate stands at the tool boundary, not in the runner — `sigil-agent
solve` and `sigil-agent run` are you asking directly, and are not re-asked.

Over `sigil-agent mcp-serve` the policy filter applies but the approval prompt does
not: there is no operator at the far end of a stdio pipe to answer it, so an
approval there would be a hang rather than a question.
