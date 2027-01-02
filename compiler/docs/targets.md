# Agent-framework targets: Google ADK, OpenAI Agents SDK, Microsoft Agent Framework

> **Status: experimental.** Mechanical back-ends beside the Jac/OSP one. Each lowers
> any AG-IR to a program for an agent framework a team already runs, with the same
> structural guarantees the Jac artifact has.

| `--target` | Framework | What the program is | Runs with |
|---|---|---|---|
| `adk` | [Google ADK](https://google.github.io/adk-docs/) 2.x | a `Workflow` graph: function nodes, routed `Edge`s, `JoinNode`s | `python agent.py`, `adk run`, `adk web`, Vertex AI Agent Engine |
| `openai-agents` | [OpenAI Agents SDK](https://openai.github.io/openai-agents-python/) (AgentKit's code half) | `Agent`s with `output_type`, and the control flow as plain async Python | `python agent.py`, `await run_workflow(task)` |
| `maf` | [Microsoft Agent Framework](https://learn.microsoft.com/agent-framework/) | a `Workflow` built with `WorkflowBuilder`: executors, conditional edges, fan-in edge groups | `python agent.py`, `workflow.run(...)`, DevUI |

```bash
sigil check ticket-triage.agir --target maf        # names, the gate, then the target
sigil lower ticket-triage.agir --target maf -o out/

python out/ticket_triage/agent.py "triage ticket.txt"
SIGIL_MODEL=gemini-3.5-flash-lite python out/ticket_triage/agent.py "..."   # any target, any model
```

The AG-IR can be hand-written, drawn in the Observatory's editor, written by a coding
agent from `sigil skill`, or lifted from a `SKILL.md` by the Sigil agent
(`sigil-agent compile ./SKILL.md --target openai-agents --target-out out/`, which
calls this compiler for the last step).

The package is `out/<name>/agent.py` plus an `__init__.py` exporting the entry object
(`root_agent` for ADK, `run_workflow` for the Agents SDK, `workflow` for MAF). It needs
its framework and nothing of Sigil. From a checkout, without building the compiler,
`python compiler/src/compiler/mechanical/agir_lower.py <file.agir> <out_dir> --target <t>`
does the same.

## Why

AG-IR was always meant to be the analyzable middle, not a Jac detail. Two consequences:

- **The lift is optional.** The expensive step is SKILL.md → AG-IR. An expert (or a
  model you prompt directly, or a visual editor) can write the AG-IR instead, and
  `sigil lower` turns it into a program mechanically.
- **The guarantees live in the lowering, not the framework.** Each framework's idiomatic
  style lets a model drive: ADK's LLM-routed sub-agents, the Agents SDK's handoffs,
  MAF's agent orchestrations. These targets use only each framework's deterministic
  pieces for control and confine models to typed slots, so the *same AG-IR behaves the
  same on all three* — the test suite runs every behavioural test against each.

## The mapping

| AG-IR (ais-spec) | ADK | OpenAI Agents SDK | Microsoft Agent Framework |
|---|---|---|---|
| carry file (§2.1) | `ctx.state` | a dict | workflow shared state |
| `OBSERVE`/`ACT`/`COMPUTE` | function node calling the tool | step function calling the tool | executor calling the tool |
| `SELECT`/`EXTRACT`/`MUTATE` | `LlmAgent(output_schema=…)` via `ctx.run_node` | `Agent(output_type=…)` via `Runner.run` | `Agent` with `response_format` |
| `GENERATE` into one text carry | plain-text `LlmAgent` | `Agent` with no `output_type` | `Agent` with no `response_format` |
| `DELEGATE` | `LlmAgent` + tools + schema | `Agent` + `function_tool`s + `output_type` | `Agent` + tools + `response_format` |
| `BRANCH` / guards | `ctx.route` + routed `Edge`s | the step returns its successor | `send_message(token)` + `condition=` edges |
| `LOOP` with `cap` | the same + cap | the same + cap | the same + cap |
| `PARALLEL`, structural | out-edges run concurrently, `JoinNode` | `asyncio.gather`, then the join runs once | out-edges + `add_fan_in_edges` |
| `PARALLEL`, data | one worker per element, concurrently | the same | the same |
| `RETURN` | terminal output | `run_workflow` returns it | `yield_output` |
| `forbidden` edge | absent | absent | absent |

Shared by all three: the enum of a `SELECT` is a `Literal` and a declared object is a
pydantic model; a slot answer that does not validate is retried (`SIGIL_SLOT_RETRIES`,
default 2) and then **faults**; the step budget (`SIGIL_STEP_BUDGET`, default 256)
faults on exhaustion; a route with no matching guard and no default faults. A model
**never chooses a transition** on any target — `sigil_decide()` evaluates the guards in
code and each framework only carries the decision.

### Faults are never silent

A tool that raises is a *result* (§10.1): it is recorded, traced, routed on, and listed
under `_errors` in the report — and the CLI then exits `3`, so a wrapper reading only the
exit code cannot mistake it for a clean run. A *specified* fault (a hollow tool, a
budget, a dead-end route, an invalid slot) aborts the run.

A provider rate limit (HTTP 429) is neither: the slot backs off — honouring the
provider's retry hint — without spending a validation attempt, for up to
`SIGIL_RATE_LIMIT_WAIT` seconds (default 180). An exhausted *billing* quota is not
retried.

### Join detection

A node is an AND-join when two or more forward in-edges come from the siblings of one
unconditional fan-out. A merge after a guarded `BRANCH` is an OR-merge (one arm arrives)
and stays a plain node, and a loop back-edge never feeds a join (it would deadlock the
first pass). ADK's `JoinNode` and MAF's fan-in group both re-arm on each loop pass; the
Agents SDK target gathers the branches and runs the join once per pass.

## Models

`SIGIL_MODEL` picks the model on every target. Each target defaults to its home model
(ADK: `gemini-3.5-flash-lite`; Agents SDK and MAF: `gpt-5.4-nano`). ADK and the Agents
SDK run any LiteLLM name (`gemini-*`, `claude-*`, `ollama_chat/…`); MAF runs OpenAI
models (or any OpenAI-compatible server via `OPENAI_BASE_URL`) and `gemini-*` on its
Gemini client.

## Deviations are recorded

Anything that cannot be lowered exactly as written is listed in the module docstring
and in `SIGIL_DEVIATIONS`, and printed by `sigil lower` (ais-spec §10.3). They are
identical across targets. Current ones:

- `MUTATE` lowers as a whole-value revision slot (the prior value is an operand), not a
  verified diff.
- A cycle with no `LOOP` cap is bounded only by the step budget.
- A hollow `OBSERVE`/`COMPUTE` (no tool, no body) is re-owned to an `EXTRACT` slot; a
  hollow *tool* faults when called.
- An `ACT` with no tool writes its first text operand to the path the task names.

## Not covered

- **Visual builders.** AgentKit's Agent Builder and Copilot Studio are canvases over
  these SDKs; their stored workflow formats are not a stable public target. MAF's
  declarative (YAML) workflows are the most promising next target, and would be lossy.
- **The Jac backend's production fallbacks**: the rung-3 scoped-author fallback, live
  MCP tool dispatch, `send_message` channels, and the degenerate "spawn a worker over
  the task" `PARALLEL`. The step counter is approximate across concurrent branches.
- **MAF final state.** The framework exposes no shared state after a run, so the report
  is the output and `sigil_run` returns a snapshot taken at `RETURN`.

## Layout

Paths are under `compiler/`, except `examples/`, which is at the repository root.

| File | Role |
|---|---|
| `src/compiler/mechanical/targets.jac` | the seam to the rest of the compiler: reads the AG-IR with `load_agir`, shares the builtin tool library |
| `src/compiler/mechanical/agir_lower.py` | shared analysis, the per-instruction plan, shared emitters, the standalone CLI |
| `src/compiler/mechanical/{adk,openai_agents,maf}_lower.py` | one emitter per target |
| `src/compiler/mechanical/assets/agir_core_runtime.py.txt` | the runtime core inlined into every program |
| `src/compiler/mechanical/assets/{adk,openai_agents,maf}_runtime.py.txt` | the per-framework adapters |
| `src/compiler/mechanical/targets_test.py` | offline tests, every behavioural test on every target: `cd compiler && pytest src/compiler/mechanical/targets_test.py` |
| `examples/ticket-triage/` (repository root) | a hand-written AG-IR, run on all three |
