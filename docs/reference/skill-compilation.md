# Skill compilation

The core of Sigil: turning a plain-markdown `SKILL.md` into a typed, runnable
agent harness. The method is the one the SIGIL paper describes
([arXiv 2607.27309](https://arxiv.org/abs/2607.27309)): recover the skill's
requirements, build an AG-IR program in the Agent Instruction Set
([ais-spec.md](ais-spec.md)), validate and repair it, and lower it
deterministically. The compiler has two halves (`src/compiler/`):

- **The AI half** (`ai/`) — the LIFT front-end. Frontier-model judgment under a
  faithfulness constraint: extract what the skill *mandates*, design the graph
  that realizes it, never add, drop, or soften a rule.
- **The mechanical half** (`mechanical/`) — the LOWER back-end. Deterministic,
  judgment-free transpilation of the typed contract (AG-IR) into a runnable
  OSP module. If lowering ever needs a guess, the front-end is at fault.

## The pipeline

```mermaid
flowchart LR
    S["SKILL.md"] --> SPEC["spec loop\n(grounded rules)"]
    SPEC --> SPINE["workflow spine\n(the CFG)"]
    SPINE --> FLOWS["annotator flows\nIO · context · knowledge · HIL"]
    FLOWS --> ASM["assemble\n(one AG-IR)"]
    ASM --> GATES{"validation\nG1…G6 · constraints\ncompile oracle"}
    GATES -->|fail| REPAIR["bounded repair"] --> FLOWS
    GATES -->|pass| OUT["agent.jac"]
```

- **Spec loop** — the anchor. The model proposes rules; code disposes: every
  rule must quote the skill *verbatim* (hallucinated rules are dropped
  mechanically), three coverage critics hunt for dropped obligations, a deontic
  audit catches modality drift ("may" hardened into "must"). Loops until sound,
  complete, and drift-free.
- **Workflow spine** — gives every rule its AIS opcode: executable
  (`COMPUTE`/`OBSERVE`/`ACT`) when the skill supplies an implementation or the
  output is a function of the inputs, the tightest semantic opcode
  (`SELECT`/`EXTRACT`/`MUTATE`/`GENERATE`) when it needs judgment, `DELEGATE`
  for an open subprocedure — and wires the control-flow graph. A validator
  enforces: every mandatory rule realized by an instruction, open subprocedures
  never shredded into fixed calls, prohibitions become constraints — never paths.
- **Annotator flows** (parallel) — dataflow (carries), knowledge scoping (which
  node sees which reference text), the snippet sort (runnable tool bodies vs
  grounding knowledge), and human-gate points.
- **Assemble** — joins the views on the rule-id spine and persists `traces_to`
  onto every node: full provenance, skill sentence → rule → node → compiled
  ability → runtime trace.

## The gates

The checks are the paper's pre-lowering validation (Appendix A.2, Table 2).
Each paper check has an id `G1`–`G6`; each Sigil check under it carries a
suffix:

| Paper check | Gate | Rejects | Severity |
|---|---|---|---|
| G1 source grounding | `G1_TRACE` | one instruction or tool claiming far more rules than it can realize | warn |
| G2 requirement realization | `G2` | a mandate folded into some other slot's interior (*monolithic*) or missing | warn |
| | `G2_ARTIFACT` | a mandated deliverable that nothing actually writes to disk | error |
| | `G2_EMBODY` | a bundle artifact a rule names that the program never embodies | warn |
| | `G2_OVERLOAD` | one semantic instruction carrying more than six mandates | error |
| | `G2_FLOW` | a reachable data flow a `forbid_flow` constraint prohibits | error |
| | `G2_ORDER` | a path to a step that skips the step a `require_before` constraint puts first | error |
| G3 execution preservation | `G3_HIL` | a branch on human feedback whose decision is left to model judgment | error |
| G4 type and data flow | `G4` | a carry whose type disagrees with the tool that consumes it | error |
| | `G4_REACH` | an instruction unreachable from the entry | error |
| | `G4_INPUT` | an external input mined from the task sentence instead of declared | error |
| G5 reference resolution | `G5` | a tool or knowledge entry that *points* at content instead of embodying it ("see FORMS.md") | warn |
| | `G5_BLOAT` | a slot prompt carrying the surrounding document rather than its mandate | warn |
| G6 binding and control flow | `G6_ENV` | an import or binary the tools need that is missing here | warn |
| | `G6_PAR` | claimed parallelism that is not real | error |
| — | `COMPILE` | an AG-IR that doesn't lower to a clean-compiling module (real `jac check`, every time) | fatal |

What a failure triggers, in order: mechanical autofixes (each re-gated through
COMPILE), then scoped model repair with each flow fixing its own view, then
faithful degradation. Whatever still remains rides the result as typed
`{gate, severity, message}` findings.

**A compile fails when an `error` survives the repair ladder**, as the paper
specifies — an error is a runtime crash or a violated mandate, so a module that
carries one is not persisted even though it lowered. Warnings ride a runnable,
`degraded` result. A compile with no runnable module fails with the COMPILE
diagnostics attached rather than a bare error.

```bash
SIGIL_GATE_FAIL_ON_ERROR=0   # keep a module whose errors survived repair (pre-paper behavior)
SIGIL_STRICT=1               # also fail on warnings (or --strict) — what you want in CI
```

### The per-slot output budget

Every `by llm` slot is emitted with a `max_tokens` budget derived from its
**declared output type** — a bool, int, float or enum slot gets 96, a filled
object or dict 1500, a list 2000, prose 2500. The scalar floor is 96 rather than
the handful of tokens the value needs because a reasoning model spends its first
tokens thinking; a non-reasoning model still stops at the value. An uncapped
slot has no reason to stop: on the compliance suite, slots ran to 30–70k characters and a weak model's graph
stalled part-way, so the nodes downstream never fired and the run scored as
non-compliance rather than as the stall it was.

```bash
SIGIL_SLOT_BUDGET=0      # emit no cap at all
SIGIL_SLOT_BUDGET=1200   # override the PROSE budget (bounded types keep theirs)
```

A denser graph wants a smaller prose budget — the suite used 1200 for a 44-slot
agent against 2500 elsewhere.

**If output looks cut off, raise this before suspecting the model.** byLLM
surfaces `finish_reason == "length"` as an error only for *tool calls*; a
truncated plain-text answer comes back as ordinary content, so too small a budget
shortens a deliverable quietly. The defaults are the values measured sufficient
on the suite, not values chosen to be tidy.

### Batching list-driven PARALLEL fan-outs (in progress)

A `PARALLEL` that fans out over a list-typed carry makes one worker call per
item, each re-sending the same prompt. The batching analysis
(`concurrency.batch_candidates`) finds the fan-outs whose per-item calls can be
packed into batched calls. A candidate has:
- a list-typed read carry as its fan-out source;
- a worker with no autonomy tools;
- no G6_PAR false-parallelism issue;
- a text, list or `any` write carry, or none;
- generated names that clash with nothing in the program (`name_collision`
  otherwise), the batching runtime's own helpers (`_batch_*`) included.

G6_PAR reports every `PARALLEL` as an advisory `G6_PAR-BATCH` line (in
`par_report`, never a finding): either a candidate, with its list carry, worker
slot and types, or the reason it is not one.

```bash
SIGIL_BATCH=1   # compile time: record each PARALLEL's decision on the IR as `batch:`
```

- **Off (the default):** the batching pre-pass does not run and no `batch:` field
  is read, so the emitted module is byte-identical to the unbatched compiler's.
  (The advisory `G6_PAR-BATCH` lines above are reported either way.)
- **On:** the decision is recorded on the instruction, and every candidate gains
  a batched slot next to its per-item worker:
  `<node>_batch_worker(items: list[<X>BatchItem]) -> list[<X>BatchResult]`.
  Each item and result carries an integer `id`. The slot's `sem` is the node's
  `doc` plus the batching rules: one result per id, ids unchanged, nothing merged,
  reordered or invented, each result the answer the item's sub-task asks for
  (never a description of the work), placed in the exact `'result'` field
  alongside `'id'` with no other keys and plain JSON without markdown code
  fences. (The per-item worker's "short result of what you did and where any
  output landed" is not carried over: a batched worker has no tools, and in the
  live sweep that sentence led batched calls to report the work instead of
  answering.)
- **How the batched program runs.** The fan-out splits the list into chunks of K
  and calls the batched slot once per chunk, with the chunks running
  concurrently. It then puts the results back into item order by id and writes
  the node's carry exactly as the per-item fan-out would. K is chosen at run
  time:

  ```bash
  SIGIL_BATCH_K=8     # run time: 8 items per batched call
  SIGIL_BATCH_K=all   # run time: one call for the whole list
  SIGIL_BATCH_K=1     # run time: the per-item path (still in the artifact)
  ```

  Unset, the IR's `batch.k` applies (default 4). `0` or a negative number also
  takes the per-item path; a value that is not a whole number is ignored.
- **Every batched answer is validated.** An item counts only if exactly one
  result carries its id and that result is non-empty. Failed items are re-run,
  concurrently, through the original per-item worker; the rest of the chunk keeps
  its batched answers.
  - **Per-item reasons:** `missing`, `duplicate` (every copy is dropped),
    `ill_typed` (empty), and `unknown_id` (a result for an id the chunk did not
    have: logged, nothing re-run).
  - **Whole-chunk reasons**, where every item of the chunk is re-run: `call_error`,
    `truncated` (no text came back, or the reply's JSON runs out before it
    closes: the output budget ran out, before or during the answer) and
    `parse_error` (no JSON, or complete JSON that does not convert). Before failing
    a chunk with `parse_error` or `truncated`, the runtime runs deterministic parse
    recovery (`_batch_recover_rows`) on `OutputConversionError`. It reads a reply
    that is JSON as a whole, or else the JSON inside a markdown code fence (prose
    around the fence and a language tag are skipped, and a ```` ``` ```` inside an
    answer does not end the fence), and unwraps a bare JSON array or a
    single-list wrapper key (such as `results`). An id given as a digit string
    counts as that number; a boolean id counts as no id. Recovered chunks still go through the full per-item validation above,
    and each one is logged as a `recovered` record, which is not a fallback.
  - **Identical answers.** A chunk whose valid answers are all the same (ignoring
    case, spacing and edge punctuation), with at least 3 of them, is suspect: a
    single canned reply given to every item passes the checks above. Its first
    valid item is re-run through the per-item worker. If that answer agrees, the chunk
    stands (`uniform_checked`: one extra call). If not, every item of the chunk
    is re-run (`uniform`). The minimum is set at run time:

    ```bash
    SIGIL_BATCH_UNIFORM_MIN=5     # run time: only check chunks of 5 or more identical answers
    SIGIL_BATCH_UNIFORM_MIN=0     # run time: no identical-answer check
    ```
- **The fallback log.** Every fallback event, every recovered chunk and one
  summary per batched node go to a JSON-lines log. A batched module keeps the
  run's totals in its `_BATCH_STATS` global, including `recovered_chunks` and
  `recovered_items`:

  ```bash
  SIGIL_BATCH_LOG=batch.jsonl   # run time: one JSON line per fallback event, per recovered chunk and per batched node
  ```
- **The batched slot's output budget** is the per-item budget scaled by K:
  `min(K × (per_item + 24) + 64, cap)`. It follows `SIGIL_SLOT_BUDGET` (`0` leaves
  both uncapped). The cap defaults to 16384 and can be changed at run time:

  ```bash
  SIGIL_BATCH_MAX_TOKENS=8000   # run time: cap one batched call's output
  ```

  A batched call runs with `max_output_retries=0`, so a reply that does not parse
  is not retried K items at a time.
- **Authoring the field:** `batch: {eligible: false}` opts a node out, and
  `batch: {k: 8}` sets the batch size for a candidate. `eligible: true` on a node
  the analysis rejects is overridden (`author_rejected`). Other implementations
  ignore the field (AIS §12.2).

### Turning a gate off

Every gate is **on by default** — one you have to remember to enable is one that
is off. But a gate meets corpora its author never saw, and when it is wrong the
cost is a skill that will not compile at all, so each has a way out that does not
involve editing the compiler:

```bash
SIGIL_GATE_G2_OVERLOAD=0          # turn one check off
SIGIL_GATE_G2=0                   # ...or a whole paper check (G2 and every G2_*)
SIGIL_GATES_OFF=G2_OVERLOAD,G4_REACH   # or several, in one variable
```

Names are the ids in the table above. The numbered ids from before the paper
alignment still work where they are unambiguous: `G7`…`G14` map to `G6_ENV`,
`G6_PAR`, `G4`, `G1_TRACE`, `G2_EMBODY`, `G2_OVERLOAD`, `G5_BLOAT` and
`G4_INPUT` (and `G9_REACH` to `G4_REACH`); `G1`…`G6` now name the paper's
checks. `SIGIL_G6_ENV_HARD=1` / `SIGIL_G2_EMBODY_HARD=1` (or the older
`SIGIL_G7_HARD` / `SIGIL_G11_HARD`) make those warnings errors. Values `0`, `false`,
`no` and `off` all disable; anything else, including unset, leaves the gate on.

Reach for these when a gate is demonstrably wrong about your corpus — not to get
a compile through. A disabled gate does not make the shape it rejects lowerable;
it only stops the compiler telling you about it.

### Runtime guards in the compiled program

The emitted program also guards what it writes and what it feeds a model slot.
Both are **on by default** and switched off the same way as a gate, at run time:

```bash
SIGIL_WRITE_GUARDS=0   # write every deliverable verbatim
SIGIL_INPUT_CAPS=0     # hand model slots their full inputs
```

- **Write guards.** A write that would land on a file the run was handed as
  input goes to `<path>.out` instead. Empty content never creates or overwrites
  a file. Text is never written into a binary format (`.xlsx`, `.pdf`, …); it is
  parked as `<path>.txt`. A `.json` or `.csv` path must receive that format: a
  document wrapped in a fence or prose is recovered, anything else is parked as
  `<stem>.md` and the refusal says so. When the task shows a JSON example for
  the file, a missing top-level key is reported with the write. The task text
  every slot reads gains a one-paragraph `[DELIVERABLE FORMAT]` note when the
  task names a `.json` deliverable.
- **Input caps.** A text input to a model slot is cut at 60k characters, and a
  list or dict input keeps its shape but at most 400 elements per sequence
  (fewer, until it fits in ~60k characters of JSON). Code nodes always get the
  full value.

Values `0`, `false`, `no` and `off` disable; anything else, including unset,
leaves the guard on. As with gates, these are for a task the heuristic is wrong
about.

Three more switches concern the environment the program runs in rather than its
output:

```bash
SIGIL_SUBPROCESS_FIX=0   # leave subprocess.Popen exactly as Python ships it
SIGIL_VERSION_PARITY=0   # preflight binds the latest release, not the image's pin
SIGIL_THINK=low          # opt-in: reasoning effort for glm/deepseek/qwen3/… slots
```

- **Subprocess fix** (on by default). A tool that spawns `python` on an image
  with only `python3`, or runs a script with the program's own embedded
  interpreter, is pointed at the image's `python3`. An installer whose output the
  caller did not capture writes to `$TMPDIR/sigil_pip_<pid>.log` instead of the
  caller's terminal.
- **Version parity** (on by default). The dependency preflight asks the image's
  `python3` which version of each module it pins, binds that version, and
  re-pins any distribution in the bind directory that disagrees with the image.
- **`SIGIL_THINK`** (off unless set). `low`/`medium`/`high` becomes
  `reasoning_effort`, `false` turns thinking off. A text slot that comes back
  empty is retried once with thinking off either way.

An ejected program serving MCP (`--mcp`) bounds each call at
`SIGIL_CALL_TIMEOUT` seconds (default 840, under a 900 s client cap) and answers
with the files produced so far when the procedure is still running.

## Linting a skill first

An interactive compile offers to lint before it compiles. The lint reuses the
spec loop's extraction, so the obligations it surfaces are the same ones the
compiler is about to type: the ones whose modal force is underspecified, and the
ones that contradict another rule.

For each finding you answer once — do, maybe, or don't — and that answer both
settles the obligation for this compile and rewrites the sentence in your
`SKILL.md` so the ambiguity is gone for good. The rewrite is mechanically
guarded: the replaced span is verbatim and at most one sentence, the new text
must clear a length floor, keep every backtick token, carry a modal marker, and
survive a punctuation check. Accepting everything is safe by construction.

```bash
sigil lint ./SKILL.md            # findings only
sigil lint ./SKILL.md --fix      # findings, and apply the accepted rewrites
```

## Underspecified obligations

Plenty of skills state an obligation without ever saying how binding it is —
`Run the validator before shipping.` is a sentence with no *must*, no *may*, no
*never*. The extractor has to type it anyway, and whatever it picks is a guess.

Often, though, the skill *did* say — one scope out. Markdown puts obligations
under headings and inside lists, and either can carry a force the item itself
omits:

```markdown
## Required steps           <- the heading mandates its whole section
Run the validator.          <- states no marker, but is not a maybe

You may optionally:         <- the intro governs the list under it
- Bump the minor version.   <- states no marker, but is not a mandate
```

The spec loop reads that. Which heading encloses a line and which intro opens a
list are facts about the markdown, and the force is then read with the same
deontic marker tables the rest of the loop uses — the identical move that
already demotes fenced example code to a *maybe*. An obligation whose container
states a force inherits it, the nearest scope wins, and a span that states a
force of its own is never overridden by what encloses it.

**No model is involved.** That is a requirement rather than an optimization: the
spec is the anchor every later stage is audited against, so a spec that varied
with the model doing the compiling would not be an anchor. Extraction can afford
a model because `ground_rules` mechanically drops any span not verbatim in the
skill, so different models converge on the same document text. A modality
verdict has no such check behind it — two models can read one heading oppositely
and both pass every gate. Code has to own this decision or nothing does.

It is deliberately narrow. Inheritance fires only when the governing line states
exactly one force, and heading words are matched against explicit tables, not
interpreted — `## Recipes` and `## Common tasks` settle nothing.

Structural bindings are reported with the heading or intro they came from, so
you can see what the document decided for you. They are *not* warnings: the
skill did state the force, so failing `--strict` over it would punish a
well-organized skill.

### The adjudicator

Whatever structure cannot settle is the **residue** — obligations the author
genuinely left open. Three tiers can answer those:

| Tier | Who answers |
|---|---|
| `--clarify` | you do, inline, one at a time. Nothing outranks it |
| *(default)* | **the adjudicator**, standing in for you, from the skill's own text |
| `--no-adjudicate` | nobody — assumed a *maybe*, no model call at all |

The adjudicator gets one batched call over the whole residue. Each item arrives
with a deterministic evidence packet — its heading chain, its neighbouring
lines, and which of those state a force of their own — all read off the
markdown by code before the model sees anything.

Every answer must cite a span that is **verbatim in the skill and outside the
obligation's own sentence** (that sentence is what got flagged, so quoting it
back settles nothing). Answers failing either check are dropped, along with
unrecognized verdicts and any attempt to re-modalize a rule that was never
flagged. Dropped answers fall back to *maybe*, and the rejections are reported
rather than swallowed.

**On model dependence, plainly:** this tier is model-dependent and the grounding
check does not remove that. Two models can read one heading differently and both
cite it verbatim — grounding bounds *where* an answer may come from, never
*which* answer it is. That is why the deterministic pass runs first and keeps as
much as possible out of here, why every decision is reported with the model that
made it and the span it came from, and why `--no-adjudicate` exists. Use it when
you need a compile with no model-dependent decision in it.

What the adjudicator may never do is decide silently. Every answer lands in the
compile's warnings, so `--strict` still fails on a skill that left the question
open, no matter which tier resolved it.

## Using it

```bash
sigil compile ./SKILL.md                 # compile → skill set on the graph
sigil compile ./SKILL.md -e agent.jac    # …and eject ONE self-contained runnable
sigil compile ./SKILL.md --clarify       # answer underspecified obligations yourself
sigil compile ./SKILL.md --no-adjudicate # assume 'maybe' instead; no model-dependent call
./agent.jac "extract the tables"         # runs on any model: SIGIL_MODEL=…
sigil register-skill ./SKILL.md          # same gated compile as `compile`
sigil register-skill ./x.agir agir       # hand-authored AG-IR, no model call
sigil register-skill ./y.jac osp         # drop in a precompiled module
sigil gate ./x.agir                      # run COMPILE, the compile oracle, on its own
sigil relearn <signature>                # recompile a stored skill at a bumped version
sigil relower [sig]                      # re-lower stored AG-IR with the current compiler, in place (no model call)
```

There is one compile pathway: `compile`, `register-skill <SKILL.md>` and the
`solve` loop's recompiles all run the same gated engine. Skills persist their
source, so `relearn` re-enters the compiler with the original skill text.

## The standard tool library

An executable instruction lowers through a tool, and a tool needs a body. Before, the author had
to hand-write Python for every mundane step — read this file, grep that directory, run
that script — and when it didn't, the node lowered to a marker comment and the assemble
gate killed the compile. The work was never hard; it was just never offered.

These always exist and can be bound by name:

| Tool | Surface | |
|---|---|---|
| `read_file(path)` | OBSERVE | read a text file |
| `list_dir(path)` | OBSERVE | one directory level |
| `glob_files(pattern, path)` | OBSERVE | find files, recursively |
| `grep(pattern, path)` | OBSERVE | regex over file contents |
| `write_file(path, content)` | ACT | write text, creating parents |
| `run_command(command)` | ACT | shell, exit code + output |
| `http_get(url)` | OBSERVE | fetch a public URL |

The names match the vocabulary a skill written for any agent runtime already uses —
Anthropic's own skills declare `allowed-tools: Bash Read Grep Glob` — so a lift maps onto
them without translation. Binding one takes no body:

```yaml
tools:
  read_file:
    surface: OBSERVE
    serves: [n4_read_primer]
```

The library's canonical signature wins over whatever the author wrote, so the inlined
body's parameter names always match the wrapper generated around them. An explicit
`body:` or `command:` still takes precedence — the library is a floor, not a ceiling.

**Inlined, not imported.** Each body is self-contained stdlib Python, spliced into the
generated module at lower time. A compiled skill runs in a subprocess where Sigil is not
importable, and `compile -e` ejects a program that must run with no repo at all — so a
library that had to be imported at run time would be no library at all.

## Watching the compile

`sigil compile` is verbose by default: each stage prints as it opens, and — in claude
mode, where the provider can stream — the model's output appears under it as it is
generated, dimmed and indented, thinking included.

```
  ◐ spec loop

      Let me carefully extract the rules from the skill text…
      1. Quote must be VERBATIM from the skill
      2. Read modality from deontic vocabulary only…

  ✔ spec loop        14 rules · 3 rounds · ok  41.2s
  ◐ workflow spine
```

A compile is dozens of model calls over many minutes. Before this it showed a stage
label, a spinner, and then a verdict — hiding the only thing worth watching, since the
words being written *are* the artifact being built.

`--quiet` (or `SIGIL_VERBOSE=0`, or `sigil configure verbose off`) falls back to the
compact view, which rewrites one line in place per stage. Verbose mode deliberately does
not do that: rewriting the current line only works when nothing else is writing to it.

An opt-in alternate front-end swaps the staged LIFT authoring for a Claude Code
session that writes the AG-IR against the compile oracle, keeping the grounded
spec loop and the gate battery: `sigil --claude compile ./SKILL.md --agent`. See
[claude-code](claude-code.md) for what that trades away.

### Authoring agents

The session that writes the AG-IR (and the agent a failing compile escalates to)
need not be Claude Code. Any agent that speaks the
[Agent Client Protocol](https://agentclientprotocol.com) can do it:

```bash
sigil compile ./SKILL.md --author gemini          # a preset
sigil compile ./SKILL.md --author "acp:my-agent --acp"   # any ACP command line
export SIGIL_AUTHOR_AGENT=codex                    # the default for --agent
```

| preset | runs |
|---|---|
| `claude-cc` (default) | the built-in Claude Code runner (`claude -p`) |
| `claude` | `npx -y @zed-industries/claude-code-acp` |
| `codex` | `npx -y @zed-industries/codex-acp` |
| `gemini` | `gemini --experimental-acp` |
| `qwen` | `qwen --experimental-acp` |
| `goose` | `goose acp` |
| `opencode` | `opencode acp` |

Without `npx`, the npm-based presets run through bun (jac's own, if nothing else).
Each agent uses its own login; Sigil never passes it an `ANTHROPIC_API_KEY` unless
`SIGIL_CLAUDE_ALLOW_API_KEY` is set.

Sigil is the ACP client, and it answers the agent's permission requests itself:
reads and edits inside the scratch workspace are allowed, the one command allowed
is the compile oracle (`sigil gate`, with no shell operators), and everything else
(paths outside the workspace, other commands, web fetches) is refused. The rules
are stated in the agent's first prompt; when an agent ends its turn on a refusal,
Sigil tells it what was refused and why, and lets it finish (up to three times).
The compile notes list anything it was refused. `SIGIL_ACP_KEEP_LOG=1` keeps the
agent's own log. The Observatory's editor uses the same agents for chat-driven
edits (see [overview](overview.md#the-observatory)).

## Running a compiled artifact

An ejected artifact is a terminal app, not a script. Run it in a terminal
and you get a live TUI: a banner, the walker's node path rendering as it
executes (with per-node timings), human gates asked inline (`? question`
→ type your answer — the compiled skill's clarify loops become a real
conversation), and a styled outcome with the report and every artifact the run
created. No task argument? It prompts for one. Zero extra dependencies — pure
ANSI, part of the compiled runtime. Piped, captured, or in CI the same run is
byte-identical to the old plain output (`AGIR_TUI=0/1` overrides detection).

Compiled runs are honest by construction: a walker that never reaches its
terminal reports `INCOMPLETE` (never a silent success), runaway loops abort at
`AGIR_STEP_BUDGET` (default 256) naming the node, and human gates ask a real
channel when one is attached (`HIL_QA_FILE`; an honest sentinel in batch).
Every run leaves a node-path trace (`AGIR_PROGRESS`) and, under the runtime, a
per-call token/cost log — so any step traces back to the exact sentence in the
skill that mandated it.
