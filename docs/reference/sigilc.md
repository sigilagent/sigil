# sigilc: the compiler alone

`sigilc` is the lean edition of Sigil. It does two things to an AG-IR that already
exists: it checks it, and it lowers it to a program for the agent framework a team
already runs, or to Jac.

| `--target` | Lowers to |
|---|---|
| `adk` | Google ADK 2.x |
| `openai-agents` | OpenAI Agents SDK |
| `maf` | Microsoft Agent Framework |
| `jac` | Jac, Sigil's own back-end: one runnable `.jac` file |

It is one binary. It makes no model call, opens no connection, starts no server and
keeps no state. The AG-IR is written by a person or by the coding agent the team
already uses; `sigilc skill` prints the file that teaches that agent how.

What it leaves out is the rest of Sigil: the lift from `SKILL.md`, the agent, the
graph, the chat and the Observatory. For those, install `sigil`.

## Install

```bash
# one binary into ~/.local/bin (Linux x86_64/aarch64, macOS on Apple silicon)
curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install-sigilc.sh | bash

# or through npm
npm install -g @sigilagent/sigilc

# or anywhere a container runs: Windows, Intel Macs, Alpine
docker run --rm -v "$PWD:/work" ghcr.io/sigilagent/sigilc check agent.agir
```

On Windows, either run the installer inside WSL or use the container. Podman runs the
same image with the same arguments.

The binary carries its own runtime and unpacks it into `~/.cache/jac` the first time
it runs (about 490 MB, a few seconds, once). [What it does on your machine](sigilc-security.md)
lists everything it touches.

## The loop

```bash
sigilc skill -o SKILL.md                         # once: give this to your coding agent
sigilc check agent.agir                          # names, the gate, then every target
sigilc lower agent.agir --target adk -o out/     # writes out/<name>/agent.py
python out/<name>/agent.py "<task>" [--<input> <value> ...]
```

1. Your agent (or you) writes `agent.agir`. [Writing an AG-IR](writing-ag-ir.md) is
   the full guide; the skill file is the short version an agent works from.
2. `sigilc check` says what is wrong, by name. Fix that and check again.
3. `sigilc lower` writes the program. Do not edit it; change the AG-IR and lower again.

## Commands

| Command | What it does |
|---|---|
| `sigilc check <file.agir> [--target <t>]... [--name <n>] [--json]` | three passes, stopping at the first that fails: **structure** (an edge to a node that is not there, a read or write of an undeclared carry, a guard over one, no `RETURN`), the **gate** (`COMPILE`, `G4`, `G2_OVERLOAD`: the same checks as `sigil gate`), then each **target** lowers the text and the program it emits must parse. No `--target` checks all four. |
| `sigilc lower <file.agir> --target <t> [-o <dir>] [--name <n>]` | writes `<dir>/<name>/agent.py` and an `__init__.py` exporting the entry object; for `--target jac`, one executable file, `<dir>/<name>.jac` |
| `sigilc targets` | lists the targets |
| `sigilc skill [-o <file>]` | prints the skill file for this version, or writes it |
| `sigilc version` | |

Exit status: `0` ok, `1` the AG-IR failed a check, `2` the command line was wrong.
`check --json` prints one JSON document: `ok`, `report`, `typechecked`, `structure[]`
and `targets[]` (each with `ok`, `deviations[]`, `error`).

A `(deviation)` line is not a failure. It records where a target does something other
than exactly what the AG-IR says, and it is the same on every target. Some are
properties of the target (a `MUTATE` lowers as a whole-value revision). Others point
at something to fix, such as a loop with no `cap`.

## Giving the skill to your agent

`sigilc skill` prints one Markdown file with frontmatter (`name`, `description`). Put
it where your agent reads instructions. At the time of writing:

| Agent | Where |
|---|---|
| Claude Code | `.claude/skills/sigilc/SKILL.md` |
| Cursor | `.cursor/rules/sigilc.mdc` |
| GitHub Copilot | `.github/instructions/sigilc.instructions.md` |
| Gemini CLI | reference it from `GEMINI.md` |
| anything that reads `AGENTS.md` | reference it from `AGENTS.md` |

```bash
sigilc skill -o .claude/skills/sigilc/SKILL.md
```

The file ships inside the compiler, so it always describes the version installed.
Write it again after an upgrade. Then ask the agent for what you want: "build a
ticket-triage agent for ADK that classifies, extracts the fields, validates them in
code and drafts a reply". It writes the `.agir`, runs `sigilc check` until it passes,
and lowers it.

## Running what it emits

The program needs its framework and nothing of Sigil. `SIGIL_MODEL` picks the model on
every target.

**Google ADK**

```bash
sigilc lower ticket-triage.agir --target adk -o out/
pip install google-adk
export GEMINI_API_KEY=...
python out/ticket_triage/agent.py "triage this ticket" --ticket_path ticket.txt
adk web out/                     # the same workflow in ADK's own UI
```

The package exports `root_agent`, a `Workflow`. Default model `gemini-3.5-flash-lite`.

**OpenAI Agents SDK**

```bash
sigilc lower ticket-triage.agir --target openai-agents -o out/
pip install openai-agents
export OPENAI_API_KEY=...
python out/ticket_triage/agent.py "triage this ticket" --ticket_path ticket.txt
```

The package exports `run_workflow`; `await run_workflow(task)` from your own code.
Default model `gpt-5.4-nano`.

**Microsoft Agent Framework**

```bash
sigilc lower ticket-triage.agir --target maf -o out/
pip install agent-framework
export OPENAI_API_KEY=...        # or OPENAI_BASE_URL for an OpenAI-compatible endpoint
python out/ticket_triage/agent.py "triage this ticket" --ticket_path ticket.txt
```

The package exports `workflow`, a `WorkflowBuilder` graph that DevUI can open.
Default model `gpt-5.4-nano`.

**Jac**

```bash
sigilc lower ticket-triage.agir --target jac -o out/
jac run --no-serve out/ticket_triage.jac -- "triage this ticket" --ticket_path=ticket.txt
```

One file, the same program `sigil compile -e` and `sigil lower --target jac` write. It
needs the `jac` toolchain with a model backend, which `sigilc` does not install; a
machine with `sigil` installed has both. Inputs take the `--name=value` form here.
`SIGIL_MODEL` takes a LiteLLM name (`gemini/gemini-3.5-flash-lite`); the default is
`gpt-4o-mini`.

### Values in tool bodies differ between Jac and the frameworks

A declared object reaches a tool body as a `dict` on the three framework targets and
as an object with attributes on `jac`. A declared enum is a string there and an enum
member on `jac`. Scalars are the same everywhere. A tool that reads an object or an
enum should normalise it first, as `examples/ticket-triage` does:

```python
fields = fields if isinstance(fields, dict) else (dict(vars(fields)) if fields else {})
category = getattr(category, "name", category)
```

`sigilc check` cannot see this difference: both forms type-check. The skill file
tells an agent to write tools this way.

[Agent-framework targets](agent-framework-targets.md) has the full mapping from each
AG-IR instruction to each framework, what faults and how, and what is not covered.

## In CI

`sigilc check` is a deterministic gate with an exit status, so it fits a pipeline:

```bash
for f in agents/*.agir; do sigilc check "$f" || exit 1; done
```

Commit the `.agir` files and lower them in the build, or commit the lowered programs
and have CI lower again and fail on a diff.

## Building it yourself

```bash
tools/build-lean.sh              # -> dist/lean/sigilc, for the machine you are on
```

It needs the jac version `jac.toml` pins. The script lays out a separate project
holding only the files in `tools/lean-files.txt`, with a `jac.toml` generated from
the repo's (same version, no model backend, no web app), and runs
`jac build --as binary --fat`. From a checkout you can also run the compiler without
building: `jac run --no-serve src/sigilc.jac -- check agent.agir`.

## Limits

- `sigilc` does not run the agent and cannot tell you whether its answers are good.
  It proves the program is well formed.
- No lift: it does not read a `SKILL.md`. That is `sigil compile`.
- No native binary for Windows or Intel Macs; jac publishes no runtime for them.
- The Linux binary needs glibc.
- The framework targets do not cover live MCP tool dispatch or messaging channels.
