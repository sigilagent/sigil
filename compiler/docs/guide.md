# sigil: the compiler

`sigil` is the Sigil compiler. It does two things to an AG-IR: it checks it, and it
lowers it to a program, either for an agent framework a team already runs or for Jac.

| `--target` | Lowers to |
|---|---|
| `adk` | Google ADK 2.x |
| `openai-agents` | OpenAI Agents SDK |
| `maf` | Microsoft Agent Framework |
| `jac` | Jac, Sigil's own back-end: one runnable `.jac` file |

It is one program. It makes no model call, opens no connection, starts no server and
keeps no state. A person writes the AG-IR, or the coding agent the team already uses
does; `sigil skill` prints the file that teaches that agent how.

The rest is the **Sigil agent** (`sigil-agent`): the lift from `SKILL.md` to AG-IR,
the skill library, the graph, the chat and the Observatory. The agent calls this
compiler to check and lower what it lifts.

## Install

```bash
# Linux (x86_64, aarch64; glibc) and macOS on Apple silicon: into ~/.local/bin
curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install.sh | bash

# Windows (x86_64), in PowerShell: into %LOCALAPPDATA%\Programs\sigil, on your user PATH
irm https://github.com/sigilagent/sigil/releases/latest/download/install.ps1 | iex

# through npm, on any of those
npm install -g @sigilagent/sigil

# anywhere a container runs: Intel Macs, Alpine
docker run --rm -v "$PWD:/work" ghcr.io/sigilagent/sigil check agent.agir
```

The installers take the agent along when asked: `bash -s -- --agent` after the
curl, or `$env:SIGIL_AGENT = '1'` before the PowerShell line. After the compiler they
hand over to the newest agent release's own installer. Where an agent is installed
already they do that unasked, since this installer used to be the agent's;
`SIGIL_COMPILER_ONLY=1` keeps them to the compiler.

Podman runs the same image with the same arguments. Each build is a directory of
about 50 MB holding the program and the Python it runs on. It needs nothing else
installed, and it unpacks nothing at run time. [What it does on your
machine](security.md) lists everything it touches.

## The loop

```bash
sigil skill -o SKILL.md                         # once: give this to your coding agent
sigil check agent.agir                          # names, the gate, then every target
sigil lower agent.agir --target adk -o out/     # writes out/<name>/agent.py
python out/<name>/agent.py "<task>" [--<input> <value> ...]
```

1. Your agent (or you) writes `agent.agir`.
   [Writing an AG-IR](../../docs/reference/writing-ag-ir.md) is the full guide; the
   skill file is the short version an agent works from.
2. `sigil check` names what is wrong. Fix that, then check again.
3. `sigil lower` writes the program. Do not edit it; change the AG-IR and lower again.

## Commands

| Command | What it does |
|---|---|
| `sigil check <file.agir> [--target <t>]... [--name <n>] [--json] [--require-typecheck]` | Three passes, stopping at the first that fails. (1) **Structure**: an edge to a node that is not there, a read or write of an undeclared carry, a guard over one, a guard outside the [portable grammar](../../docs/reference/ais-spec.md#53-the-control-plane--edges), no `RETURN`. (2) The **gate**: `COMPILE`, `G4`, `G2_OVERLOAD`. (3) Each **target**: it lowers the text, and the program it emits must parse. With no `--target` it checks all four. |
| `sigil lower <file.agir> --target <t> [-o <dir>] [--name <n>]` | Writes `<dir>/<name>/agent.py` and an `__init__.py` that exports the entry object. For `--target jac` it writes one executable file, `<dir>/<name>.jac`. The three framework targets write the same path, so use a separate `-o` directory for each. |
| `sigil targets` | Lists the targets. |
| `sigil skill [-o <file>]` | Prints the skill file for this version, or writes it to a file. |
| `sigil version` | Prints the version. |

Exit status: `0` ok, `1` the AG-IR failed a check, `2` the command line was wrong.
An input file that is missing or cannot be read (a directory, no permission) is a
wrong command line, `2`. A file that is read but is not UTF-8 text is a failed
AG-IR, `1`. Either way `sigil` names the file on stderr. `check` also prints
`gate: ok` before it lowers to each target, so a target can still fail after it: read
the exit status, not the gate line.

Until the compiler took the name, `sigil` was the agent's command. An agent command
given here (`sigil chat`, `sigil compile`, `sigil gate` …) exits `2` with the
`sigil-agent` command to run instead, and how to install the agent.

`check --json` prints one JSON document: `ok`, `report`, `typechecked`, `structure[]`
and `targets[]`. Each target entry has `ok`, `deviations[]` and `error`.

`COMPILE` type-checks the lowered Jac with `jac check`. It uses `SIGIL_JAC` if that is
set, otherwise a `jac` on your PATH, otherwise `~/.local/bin/jac`. A `SIGIL_JAC` that
does not run, or a `jac` that exits non-zero without a diagnostic, fails the gate
(`jac check could not run` / `could not type-check`): a check that never happened is
not counted as passed. With no jac at all, the gate still lowers the AG-IR and still
runs G4 and G2_OVERLOAD, the report says the type-check did not run, `--json` says
`"typechecked": false`, and the check passes. `--require-typecheck` makes that a
failure (exit `1`), for a pipeline that installed jac and must not pass without it.

A `(deviation)` line is not a failure. It records where a target does something other
than exactly what the AG-IR says, and it is the same on every target. Some deviations
are properties of the target (a `MUTATE` lowers as a whole-value revision). Others
point at something to fix, such as a loop with no `cap`.

## Giving the skill to your agent

`sigil skill` prints one Markdown file with frontmatter (`name`, `description`). Put
it where your agent reads instructions. At the time of writing:

| Agent | Where |
|---|---|
| Claude Code | `.claude/skills/sigil/SKILL.md` |
| Cursor | `.cursor/rules/sigil.mdc` |
| GitHub Copilot | `.github/instructions/sigil.instructions.md` |
| Gemini CLI | reference it from `GEMINI.md` |
| anything that reads `AGENTS.md` | reference it from `AGENTS.md` |

```bash
sigil skill -o .claude/skills/sigil/SKILL.md
```

The file ships inside the compiler, so it always describes the installed version.
Write it again after an upgrade. Then ask the agent for what you want, for example:
"build a ticket-triage agent for ADK that classifies, extracts the fields, validates
them in code and drafts a reply". It writes the `.agir`, runs `sigil check` until it
passes, and lowers it.

## Running what it emits

The program needs its framework and nothing of Sigil. `SIGIL_MODEL` picks the model on
every target.

**Google ADK**

```bash
sigil lower ticket-triage.agir --target adk -o out/
pip install google-adk
export GEMINI_API_KEY=...
python out/ticket_triage/agent.py "triage this ticket" --ticket_path ticket.txt
adk web out/                     # the same workflow in ADK's own UI
```

The package exports `root_agent`, a `Workflow`. The default model is
`gemini-3.5-flash-lite`.

**OpenAI Agents SDK**

```bash
sigil lower ticket-triage.agir --target openai-agents -o out/
pip install openai-agents
export OPENAI_API_KEY=...
python out/ticket_triage/agent.py "triage this ticket" --ticket_path ticket.txt
```

The package exports `run_workflow`; call `await run_workflow(task)` from your own
code. The default model is `gpt-5.4-nano`.

**Microsoft Agent Framework**

```bash
sigil lower ticket-triage.agir --target maf -o out/
pip install agent-framework
export OPENAI_API_KEY=...        # or OPENAI_BASE_URL for an OpenAI-compatible endpoint
python out/ticket_triage/agent.py "triage this ticket" --ticket_path ticket.txt
```

The package exports `workflow`, a built `Workflow` (made with `WorkflowBuilder`)
that DevUI can open. The default model is `gpt-5.4-nano`.

**Jac**

```bash
sigil lower ticket-triage.agir --target jac -o out/
jac run --no-serve out/ticket_triage.jac -- "triage this ticket" --ticket_path=ticket.txt
```

It is one file, the same program the Sigil agent ejects. It needs the `jac`
toolchain with a model backend, which `sigil` does not install; a machine with the
Sigil agent has both. Inputs take the `--name=value` form here. `SIGIL_MODEL` takes
a LiteLLM model name (`gemini/gemini-3.5-flash-lite`); the default is `gpt-4o-mini`.

### What a tool body receives is the same on every target

A declared object reaches a tool body as a `dict` holding every declared field. A
declared enum arrives as a `str`, the member's name. A tool returns them in the same
forms. This is part of the instruction set
([ais-spec §7.7](../../docs/reference/ais-spec.md#77-values-at-the-tool-boundary)).
Every target is tested against the same model-free documents and must produce the
same bytes.

[Targets](targets.md) has the full mapping from each AG-IR instruction to each
framework, what faults and how, and what is not covered.

## In CI

`sigil check` is a deterministic gate with an exit status, so it fits a pipeline:

```bash
for f in agents/*.agir; do sigil check "$f" || exit 1; done
```

You can commit the `.agir` files and lower them in the build. Or you can commit the
lowered programs, have CI lower them again, and fail on any diff.

## Building it yourself

The compiler is a [neojac](https://github.com/jaseci-labs/neojac) project in
`compiler/`. With neojac installed (the version `compiler/jac.toml` names):

```bash
cd compiler
neojac install --frozen          # PyYAML, from jac.lock
neojac check                     # types, lint, and the module graph (archwire.jac)
neojac run sigil_suite           # the test suite
neojac build sigil               # -> dist/sigil/, for the machine you are on
neojac run sigil -- check ../examples/ticket-triage/ticket-triage.agir
```

## Limits

- `sigil` does not run the agent and cannot tell you whether its answers are good.
  It proves the program is well formed.
- It does not read a `SKILL.md`. Lifting a skill into an AG-IR takes a model; that is
  the Sigil agent's `compile`.
- No native build for Intel Macs or musl Linux; use the container there.
- The framework targets do not cover live MCP tool dispatch or messaging channels.
- Windows: on a machine where a Python 3.15 is installed and registered on another
  drive than `sigil` (say Python on `C:`, `sigil` on `D:`), `sigil` stops at start
  with "ValueError: path is on mount 'C:', start on mount 'D:'". The Python that
  neojac builds into it reads that installation's registry key, which it should not.
  Install `sigil` on the same drive as that Python (the installer's default,
  `%LOCALAPPDATA%`, is on the system drive), until neojac fixes it.
