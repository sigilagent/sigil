# Overview

Sigil is a skill compiler. You write a skill as plain markdown, and Sigil
compiles it into a typed agent harness: a program the model runs *inside*, so
every step, rule, and check in the skill is enforced by structure rather than
hoped for in a prompt. See [skill-compilation](skill-compilation.md) for the
pipeline.

Everything the compiler produces and needs lives on one persistent
object-spatial graph: compiled skills, configuration, memory. There are no
config files on disk.

## The two-tier economics

A frontier model is paid once, at compile time, to author the typed procedure
(the AG-IR) that the compiler lowers and gate-checks. From then on a cheap,
small, even fully-local model executes the compiled harness: the structure a weak
model would skip is no longer skippable.

## How a request flows

- **`sigil-agent compile ./SKILL.md [-e out.jac]`** — the explicit path: compile a
  skill onto the graph; `-e` also ejects one self-contained runnable program.
- **`sigil-agent solve "<task>"`** — the compiler applied at runtime: route the task
  against the compiled-skill library (**HIT** — run it on the cheap model),
  compile a new skill for a new class of task (**MISS**), or recompile an
  existing one to cover a near-match (**PARTIAL**). See
  [memory-and-skills](memory-and-skills.md).
- **Chat mode** (`sigil-agent chat`) — a conversational agent over the same graph:
  files, shell, web, cron, memory, skills, MCP, channels, parallel sub-agents.
  See [chat-and-tools](chat-and-tools.md).

## The graph (the compiler's persistent memory)

```mermaid
graph LR
    root((root)) -->|Embodies| Soul
    root -->|Anchored| Registry
    Soul -->|Knows| Spec["Spec — the AG-IR contract"]
    Soul -->|Remembers| Memory["Memory — durable facts"]
    Soul -->|Owns| Registry
    Registry -->|Crystallized| TaskGraph["TaskGraph — a compiled skill"]
    TaskGraph -->|Ran| Attempt["Attempt — one run"]
    TaskGraph -->|MutatedFrom| TaskGraph
```

The `Soul` node holds all configuration — persona, model tiers, workspace, sandbox,
channels, policies. `awaken()` rebinds the agent's cognition from the graph on every run,
so a `configure` change takes effect on the next turn with no restart.

## Interfaces

- `sigil-agent chat`, or just `sigil-agent` — the conversational agent, full-screen (markdown,
  live tool trace, inline approvals); `sigil-agent chat --classic` for the inline REPL.
- `sigil <command>` — one-shot CLI (`solve`, `soul`, `configure`, `cron`, `channel`,
  `docs`, `models`, `teach`, `recall`, …). Run `sigil-agent` with no args for the full list.
- `sigil-agent serve` (= `jac start observatory.jac`) — the full-stack server: REST API + the Observatory web UI
  (see below), plus the `api_inbound` webhook for channels.

## The Observatory

The web console has three places, in its top bar:

- **Studio** (the home page) — a chat with Sigil beside the shelf of compiled
  agents and a viewer that draws the selected agent's AG-IR as a graph. The chat is
  a general one. Ask for an agent and Sigil scopes it with you; once it is confident,
  it proposes the agent with a **Build** button, which compiles the SKILL.md it wrote
  and shows every compile stage in the conversation. The paperclip compiles a skill
  folder you already have. Each shelf entry shows its steps as marks: diamonds are
  steps the model decides, squares run as code, dots route or return. In the viewer,
  click a step to inspect it, and **Ask Sigil about this step** frames your next
  message around it. Set `SIGIL_CHAT_PROPOSE=0` to turn the Build proposal off.

  **Edit** (or **Start on a blank canvas**) swaps the viewer for the editor: the
  AG-IR on a canvas you change by hand. Drag steps in from the palette, drop a wire
  on empty canvas (or press **+** under a card) to add the next step already
  connected, press `/` to search for any step or action, right-click anything, and
  hover a carry to light up which steps write and read it. The side panel edits the
  selected step, the carries and types, the tools' code and the raw YAML (both
  ways). **Validate** runs the same gate as `sigil-agent gate`, **Save** gates and then
  registers the next version, and **Run** saves and runs it, lighting each step as
  the agent reaches it. Every edit is one undo step, and unsaved work is kept per
  agent in the browser.

  While the editor is open, the chat edits the same document. Ask for a change
  ("add a step that counts the tasks and pass it to save", "rename plan_ok") and it
  lands on the canvas as one undoable step, with the steps it touched highlighted.
  **Edits by** in the chat's header picks who makes it: **Sigil** (the chat agent,
  through its `agir_read` / `agir_edit` / `agir_write` tools, each write gated) or
  an authoring agent: the built-in Claude Code runner or any ACP agent Sigil knows
  (see [Authoring agents](skill-compilation.md)). An authoring agent works on a
  scratch copy as `agent.ir`, may edit only there and run only `sigil-agent gate`, and
  shows its tool calls as it goes. Nothing reaches the library until you press
  **Save**.
- **Dashboard** — what needs you (approvals, failing skills or schedules, unfaithful
  compiles) and a tile for every other page: runs, usage, memory, automations,
  approvals, model providers, channels, MCP & tools, compile reports, the full skill
  library, settings and docs.
- **Settings** — model providers, models, keys and secrets, the agent's persona,
  behaviour, tool policy, workspace and sandbox, and the system.

⌘K searches all of it, and asks Sigil whatever you type.

The console answers from the running server itself, on the same graph as the CLI,
so pages load in milliseconds and what the CLI or the daemon writes shows up on the
next request. A compile still runs as its own background job, so a long compile
never holds the server. `SIGIL_API_SUBPROCESS=1` (set where the server starts) goes
back to answering each request in a fresh `sigil-agent api` process.
