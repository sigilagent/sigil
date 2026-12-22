<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/logo-lockup.png">
    <img src="docs/assets/logo-lockup-light.png" width="440" alt="SigilAgent">
  </picture>
  <p><strong>The agent compiler — <code>SKILL.md</code> in, a typed agent harness out.</strong></p>
  <p>
    <a href="https://github.com/sigilagent/sigil/actions/workflows/ci.yml"><img src="https://github.com/sigilagent/sigil/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
    <a href="https://github.com/sigilagent/sigil/releases/latest"><img src="https://img.shields.io/github/v/release/sigilagent/sigil?color=8b5cf6" alt="release"></a>
    <a href="https://www.npmjs.com/package/@sigilagent/sigil"><img src="https://img.shields.io/npm/v/@sigilagent/sigil?color=8b5cf6&label=npm" alt="npm"></a>
    <a href="LICENSE"><img src="https://img.shields.io/github/license/sigilagent/sigil?color=8b5cf6" alt="license"></a>
    <a href="https://sigilagent.com"><img src="https://img.shields.io/badge/site-sigilagent.com-22d3ee" alt="website"></a>
    <a href="https://sigilagent.com/reference/"><img src="https://img.shields.io/badge/docs-reference-22d3ee" alt="docs"></a>
    <a href="https://arxiv.org/abs/2607.27309"><img src="https://img.shields.io/badge/paper-arXiv%3A2607.27309-f5c451" alt="paper"></a>
  </p>
  <p>
    <a href="https://www.jaseci.org/"><img src="docs/assets/jaseci-logo.png" height="26" alt="Jaseci" align="middle"> &nbsp;<b>built with Jac</b></a>
  </p>
</div>

In every agent harness today, a skill is a prompt. The model reads the
instructions and you hope it follows them. A frontier model mostly does; a small
model skips steps, ignores MUSTs, and forgets the verification you asked for.

Sigil treats the skill as source code. You write the same plain-markdown
`SKILL.md` you already write, and the compiler turns it into a typed program the
model runs *inside*: mandatory steps become nodes the run must visit, in the
skill's order. Prohibitions become constraints with no edge to traverse. Code
snippets become runnable tool bodies. Verification steps become gates with typed
verdicts. The model's judgment is confined to typed slots at exactly the points
where the skill calls for judgment.

That is why a compiled skill runs faithfully on a small, cheap, even fully-local
model: the structure a weak model would skip is no longer skippable.

```bash
sigil-agent compile ./SKILL.md -e agent.jac    # SKILL.md  →  one runnable agent
./agent.jac "extract the tables from report.pdf"
SIGIL_MODEL=ollama_chat/qwen3:8b ./agent.jac "..."   # any model can run it
```

Sigil is two programs. **`sigil`**, the compiler, takes an AG-IR (the typed graph
a skill lowers to) and emits an agent for Google ADK, the OpenAI Agents SDK,
Microsoft Agent Framework or Jac. It makes no model call and has no setup.
**`sigil-agent`**, the agent, does the part that needs a model: it lowers a
`SKILL.md` into AG-IR, hands it to the compiler, and keeps every compiled skill,
your config and its own memory on one graph.

<table align="center"><tr>
<td width="50%"><img src="docs/assets/term-compile.svg" alt="sigil-agent compile — the live build view: spec loop, workflow spine, annotator flows, assemble, gates, each with counts and timing"></td>
<td width="50%"><img src="docs/assets/term-run.svg" alt="a compiled artifact run in a terminal: a live node path, timing, and the produced artifact"></td>
</tr><tr>
<td align="center"><sub><b>Compiling</b> is a live build view — every stage, with counts and timing.</sub></td>
<td align="center"><sub><b>Running</b> a compiled skill is a terminal app — node-by-node, with its output.</sub></td>
</tr></table>

## Install

```bash
curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install.sh | bash -s -- --agent
# or
npm install -g @sigilagent/sigil-agent
```

macOS and Linux. That installer is the compiler's: it puts `sigil` on your PATH and,
given `--agent`, hands over to the newest agent release's own installer, which lands
the agent in `~/.sigil/app`. The npm package is a launcher whose first run performs
that install, pinned to the package's version, so `npm update -g
@sigilagent/sigil-agent` is how an npm install moves to the next release. The agent's
installer installs the compiler it runs as well. Without `--agent` you get the
compiler alone ([below](#the-compiler-alone-sigil)).

On Windows, run this in PowerShell:

```powershell
$env:SIGIL_AGENT = '1'; irm https://github.com/sigilagent/sigil/releases/latest/download/install.ps1 | iex
```

The compiler runs natively on Windows. jac has no Windows build yet, so the agent
runs in Docker Desktop or WSL2, and you get a `sigil-agent` command that forwards to
it. See [docs/reference/windows.md](docs/reference/windows.md).

The agent's installer compiles it once, so the first command starts warm. On a fresh
install at a terminal it then connects a model (`sigil-agent setup`), asks whether Sigil
should start when you log in, and starts it: the scheduler plus the Observatory
at http://localhost:8199. `sigil-agent update` recompiles and restarts whatever was
running.

Connecting a model is required: setup will not finish without one, and three of the routes
need no API key: sign in with ChatGPT and your ChatGPT plan pays; use the Claude
Code CLI you already have; or run models locally with Ollama. OpenRouter is a
browser sign-in too, and pasting an OpenAI, Anthropic, Gemini or Z.ai key works as
before.

```bash
sigil-agent setup                                  # connect a model (required), pick the tiers
sigil-agent connect chatgpt                        # …or connect one route directly
sigil-agent connections                            # what is connected, and which tiers can run
```

```bash
sigil-agent compile ./SKILL.md -e agent.jac        # SKILL.md to a standalone agent, end to end
sigil-agent solve "turn report.pdf into clean CSV" # compile on a miss, reuse on a hit
sigil-agent library                                # the compiled skills, with run stats
sigil-agent                                        # chat: the conversational agent over the same graph
```

Models are configured on the graph: `sigil-agent setup` points the tiers at what you
connected, and `sigil-agent models set <tier> <name>` changes one. A fresh graph seeds
them from `SIGIL_FRONTIER`, `SIGIL_SMALL` and `SIGIL_ROUTER`. An ejected runnable
picks its model from `SIGIL_MODEL`. Details:
[`docs/reference/connections.md`](docs/reference/connections.md).

## The compiler alone: `sigil`

The compiler is its own program, in [`compiler/`](compiler/). It checks an AG-IR and
lowers it to the agent framework you already run (**Google ADK**, the **OpenAI
Agents SDK** or **Microsoft Agent Framework**) or to Jac. It makes no model call,
opens no connection and needs no setup. It is built with
[neojac](https://github.com/jaseci-labs/neojac) into one self-contained program for
Linux, macOS and Windows. The coding agent you already use writes the AG-IR;
`sigil skill` prints the file that teaches it how.

```bash
sigil skill -o SKILL.md                      # give this to Cursor, Copilot, Gemini or Claude Code
sigil check agent.agir                       # names, the gate, then every target
sigil lower agent.agir --target adk -o out/  # or openai-agents, maf, jac
python out/<name>/agent.py "<task>"
```

In the emitted program a model only fills typed slots, and every transition is a
guard evaluated in code, so the same AG-IR behaves the same on all three frameworks
and on Jac, Sigil's own back-end (`--target jac`).
Install and guide: [`compiler/docs/guide.md`](compiler/docs/guide.md). What it does
on your machine, and how to verify it:
[`compiler/docs/security.md`](compiler/docs/security.md).

## Works with Claude Code — both directions

Sigil plugs into the harness you already use, and needs no API key to do it.
Compile on the `claude` CLI you already have, then serve every skill you compile
back into it as a tool.

```bash
sigil-agent --claude compile ./SKILL.md          # compile on your Claude subscription
claude mcp add sigil -- sigil-agent mcp-serve    # each compiled skill → a Claude Code tool
```

Claude Code decides *when*; the compiled harness decides *how*. A skill loaded
into context is advice the model may follow. Behind one of these tool calls
there is no prompt left to drift from.

byLLM dispatches through litellm, and litellm lets you own a provider prefix, so
a headless `claude -p` is just another model — typed returns and tool-using slots
included. Each compiled skill becomes one MCP tool, triggered by the skill's own
`description:` frontmatter and carrying its run record. When a compile fails its
gate, a tool-using session gets the workspace and the compile oracle as a command
(`sigil-agent gate`) and iterates until it passes; the oracle stays the authority.

Details: [`docs/reference/claude-code.md`](docs/reference/claude-code.md).

## How a skill compiles

The pipeline splits where a traditional compiler does: a front-end that owns all
the judgment, and a back-end that owns none. The front-end is the agent's
(`sigil-agent`); the back-end is the compiler (`sigil`), and the AG-IR is the one
contract between them.

```mermaid
flowchart LR
    SKILL["SKILL.md<br/><i>plain-markdown instructions</i>"]
    IR["AG-IR<br/><i>typed graph contract</i>"]
    JAC["agent.jac<br/><i>runnable agent harness</i>"]
    RUN["any model executes it<br/><i>small / local included</i>"]
    SKILL -- "LIFT · sigil-agent<br/>gated for faithfulness" --> IR
    IR -- "LOWER · sigil<br/>zero judgment" --> JAC
    JAC -- run --> RUN
```

The AG-IR in the middle is one typed graph read four ways: the step flowchart,
the control-flow graph, the dataflow of typed carries, and the knowledge/tool
residency map. Its primitives are closed, and each has exactly one lowering —
that is what lets the back-end be deterministic.

LIFT's anchor is the spec loop: a model extracts candidate rules, and a
deterministic grounding check drops any rule whose quote is not verbatim in the
skill, so a hallucinated rule can never survive. Coverage critics hunt for
dropped obligations, and a code audit catches modality drift. Then the gates
check the result — the SIGIL paper's validation checks G1–G6, then COMPILE, the
compile oracle, which round-trips every candidate IR through the mechanical
back-end and the `jac` type-checker. Repair comes first: mechanical autofixes,
then scoped model repair, then faithful degradation, and whatever remains rides
the result as typed findings. A compile fails when no runnable module exists, or
when an error finding survives that repair budget, and `--strict` restores
fail-on-any-finding for CI.

Compiling interactively also offers to lint the skill first. Obligations the spec
loop found underspecified or self-contradictory come back as findings, and your
one do / maybe / don't answer both settles the obligation and writes the sentence
that encodes it durably into the `SKILL.md`. Standalone:
`sigil-agent lint <SKILL.md> [--fix]`.

Full walkthrough: [`src/compiler/README.md`](agent/src/compiler/README.md) and
[`docs/reference/skill-compilation.md`](docs/reference/skill-compilation.md).

## Ejecting

A compiled skill leaves Sigil in two shapes.

```bash
sigil-agent compile ./SKILL.md -e agent.jac        # one file, one task
./agent.jac "extract the tables from report.pdf"
./agent.jac --input_pdf=report.pdf                 # or bind typed inputs directly
./agent.jac --mcp                                  # or serve itself as an MCP tool server
```

The generated module embeds its full runtime helper library, so the artifact is a
single executable `.jac` that runs anywhere a `jac` binary goes — no sigil, no
session, no graph. `--mcp` makes it a stdio JSON-RPC server that invokes the
skill in-process, with the tool schema derived from the artifact's own typed
inputs.

```bash
sigil-agent eject-agent clean_csv ./csvbot         # …or a whole agent: memory, cron,
cd csvbot && ./csvbot daemon start                 #    channels, a daemon of its own
```

An ejected agent has its own soul, memory, schedule and channels — a peer of the
Sigil that made it, not a client. It runs the skills it shipped with and cannot
author new ones. See [`docs/reference/ejecting-agents.md`](docs/reference/ejecting-agents.md).

## The agent around the compiler

The compiler is the core; Sigil also ships a persistent agent built on it. The
agent is an object-spatial graph — its skills are compiled `TaskGraph`s, its
memory and config are nodes, and `solve` routes every task through them. On a hit
it runs the compiled skill on the small model; on a miss the frontier model
compiles a new one and persists it. The expensive model is paid once per class of
task, and the cheap model rides it forever. Memory is three graph-native layers:
procedural (the compiled skills), episodic (`Attempt` nodes — every run and its
outcome), and semantic (`Memory` nodes — durable facts, injected at execution
time so the compiled procedure stays class-general).

Every compiled skill is also a **tool** on that agent — `skill_<signature>`,
triggered by the skill's own description, on the chat agent, its sub-agents, and
inside other compiled skills. Nobody has to say "use the csv-clean skill"; the
tool list says it exists and what it is for. Both gates stay the operator's: the
tool policy decides whether a skill is offered at all, and the exec-approval gate
asks before the agent starts one on its own.

Around that: chat (a tool-using ReAct agent with file, shell and web tools behind
an exec-approval gate), MCP tool servers, Discord / Telegram / WhatsApp / Slack
channels, cron jobs as real graph nodes, and a web console — `sigil-agent serve` —
for compiling skills, running them and watching every run's tokens.

## Layout

```
compiler/                Sigil, the compiler (a neojac project): `sigil check` / `lower`
  src/sigil.jac            the commands (check / lower / targets / skill / version)
  src/compiler/            check.jac, the gate (COMPILE · G4 · G2_OVERLOAD), and the
                           LOWER back-end: Jac, ADK, OpenAI Agents SDK, Agent Framework
  skill/SKILL.md           the skill file `sigil skill` prints
  docs/                    the compiler's guide, security page and target mapping
  install.sh · install.ps1 · npm/ · docker/   how a release hands it out
agent/                   the Sigil agent (a jac project; everything below is inside it)
  observatory.jac          full-stack server entrypoint — API + web UI
                           (root: jac derives the client entry from the basename)
  src/
    main.jac               CLI entrypoint (compile / solve / chat / serve / …)
    compiler/              the agent's compiler pipeline
      ai/                    LIFT: spec_loop · workflow · flows · assemble · gates · repair · eject
      mechanical/            LOWER: the AG-IR → OSP transpiler + runtime assets, and the
                             ADK / OpenAI Agents SDK / Agent Framework targets
      check.jac              the compile oracle on one AG-IR
    contracts/             the AG-IR standard (primitives · authoring contract)
    sigil.jac              graph model + routing + the compile/execute cognition
    chat_agent.jac         the conversational ReAct agent
    sigil_skill_tools.jac  every compiled skill as a gated tool on that agent
    sigil_workspace.jac    tool-belt: file tools, gated exec, SSRF-guarded web
  web/                     the web console (one module per page)
  tools/sandbox/           containerized harness for running compiled agents
  npm/                     the agent's npm launcher
  .jac/data/               (runtime) the persistent graph
docs/                    the reference and the site (shared; the AIS spec and AG-IR guide)
examples/                example skills, AG-IRs and what they lower to (shared)
```

The user reference lives in [`docs/reference/`](docs/reference/) — loaded at
runtime by the agent itself, so what you read is exactly what Sigil reads to
answer questions about itself.

## Status

The compiler is built and verified end to end: the gated LIFT converges on
MockLLM-driven tests, the compile oracle round-trips real AG-IRs through the
mechanical half with a clean `jac check`, and ejected runnables execute
standalone. The graph runtime — routing, soul/memory/config lifecycle, chat,
cron, channels, Observatory — is built and tested.

## Paper

The design and evaluation behind Sigil are written up in
**[SIGIL: Compiling Agent Skills into Typed Harnesses](https://arxiv.org/abs/2607.27309)**
— compiled skills execute 86% of mandated steps versus 56% for the same skill
read as a prompt, at 0.58× the tokens.

```bibtex
@misc{dantanarayana2026sigil,
  title         = {SIGIL: Compiling Agent Skills into Typed Harnesses},
  author        = {Dantanarayana, Jayanaka and Kashmira, Savini and Tang, Lingjia and Mars, Jason},
  year          = {2026},
  eprint        = {2607.27309},
  archivePrefix = {arXiv},
  primaryClass  = {cs.SE},
  doi           = {10.48550/arXiv.2607.27309},
  url           = {https://arxiv.org/abs/2607.27309}
}
```
