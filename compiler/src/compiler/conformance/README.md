# The conformance suite

One set of AG-IR programs, run on every backend, held to one set of expectations.

An AG-IR is supposed to mean the same thing wherever it is lowered. The per-backend
tests cannot show that: each one checks its own backend against what its author
expected of it. This suite checks the backends against the program. A case says what
the program does. A backend that does something else is wrong, whichever one it is.

## What a case is

A YAML file in `cases/`:

```yaml
name: select_branch
covers: [SELECT, BRANCH, GENERATE, RETURN]
doc: One sentence: the behaviour this case pins.
observe: [lane, note]          # carries whose final value is compared
agir: |
  ...                          # the program
runs:
  - id: first_arm
    task: "go"                 # optional
    params: {}                 # optional: values for input carries
    files: {}                  # optional: files to create before the run
    calls:                     # what each model slot answers, in call order
      - [pick, fast]
      - [write_fast, "FAST NOTE"]
    expect:
      visits: {pick: 1, route: 1, write_fast: 1, done: 1}   # unlisted instructions: 0
      snapshot: {lane: fast, note: "FAST NOTE"}
      files: {}                # exact content of files the run must leave
      prompts: {}              # slot -> text that must appear in what it was sent
      # or, instead of all of the above:
      # fault: "route dead-end"  # the run must abort (ais-spec §10.1), with a
      #                          # fault whose message contains this text
```

A scripted answer is written once, in a neutral form: an enum member's name, a
mapping for an object, a string for text. `conformance.py` turns it into what each
backend's scripted model takes.

## How the comparison is made

No backend exposes its final carries the same way, so the suite does not ask them to.
Before lowering, `conformance.prepare()` adds one instruction to the program in front
of `RETURN`: a `COMPUTE` whose tool receives the observed carries and writes them to
`snapshot.json`. Because that is an ordinary tool call, every case also holds every
backend to the tool boundary (ais-spec §7.7).

A fault is the program aborting: the `SigilFault` a framework lowering raises, the
`RuntimeError` the Jac lowering raises, or a Jac run that ends without reaching
`RETURN`. Anything else is a crash of the backend or of the harness: a TypeError in a
runtime, a scripted model with no replies left, a lowered module that does not
compile, a `jac run` that does not finish within `SIGIL_CONFORMANCE_TIMEOUT` seconds
(300). A crash fails the run whatever it expects, and a run that expects a fault
says which one, because Google ADK and Agent Framework report any error that stopped
a run as a `SigilFault`: a fault with another message fails too. The backends word
their faults alike up to quoting (`route dead-end at 'route'` / `route dead-end at
route`), so name the fault by the part they share.

A Jac run that fails keeps its directory (`agent/build/conformance/run_*/<run>`, with
`run.log` and `progress.jsonl`), and the failure message names it and ends with the
log's tail.

## Running it

```bash
# Google ADK, OpenAI Agents SDK, Microsoft Agent Framework (from compiler/)
pip install google-adk openai-agents agent-framework pyyaml pytest
pytest src/compiler/mechanical/conformance_test.py

# the Jac backend: running a lowered Jac program takes jac and a model backend,
# which the compiler does not carry, so this half runs in the agent (from agent/)
jac test src/conformance_tests.jac

# every case passes `sigil check` (from compiler/)
neojac run sigil_suite
```

All three are offline and deterministic, and all run in CI on every pull request.

## Adding a case

Write the YAML, run both commands. If the backends agree with you, you are done. If
one does not, either it has a bug (fix it) or the spec does not say (decide, and write
it into `docs/reference/ais-spec.md` first). A case must not assert a behaviour the
spec leaves open.

When a backend cannot be fixed yet, list it in the case:

```yaml
known_divergence:
  jac: "why it differs"
```

or, to also pin how it differs:

```yaml
known_divergence:
  jac: {reason: "why it differs", shows: ["visits[hold]: expected 1, got 0"]}
```

The runners then require that backend to fail the case, with every `shows` text in
its differences. When it is fixed, or diverges some other way, the case fails until
the entry is changed, so the list cannot go stale. A crash is never a known
divergence: it fails the run. There are none at the moment.

## What it has found

Writing the first cases found these, all fixed in the change that added the suite:

| Backend | What was wrong |
|---|---|
| Jac | a `LOOP`'s `cap` was ignored at run time: a repair that never succeeded ran to the step budget (256 visits) and aborted, where the program said to stop after `cap` tries and go on |
| Jac | an AG-IR with no `types:` section crashed the lowering |
| Jac | after a `BRANCH` whose guards overlap, the instruction the arms merge on never ran, and the run ended without reaching `RETURN` |
| Jac | a code tool that wrote an object or enum carry had its result discarded (found just before, by a live run; pinned here) |
| Jac | `count == 0` on a `BRANCH` compared an int with the string `"0"` and was never true; `kind != 'alpha'` compared an enum member with a string and was always true (found by a trial agent reading the lowered code) |
| Jac | a tool returning a one-field object (`{"items": [...]}`) had the mapping mistaken for a `{carry: value}` wrapper, and the value was dropped |
| all four | a returned list of records was stored without fitting each record to its type |
| frameworks | an unwritten enum carry started as `""` and an unwritten object as `{}`, not the type's default |
| Jac | an instruction reached along two routes (an `ESCALATE` whose timeout and refusal both lead to `hold`) counted as always arriving at the merge after it, so the other arm waited at the merge forever and the run ended without reaching `RETURN` (found by `escalate_route`) |
| frameworks | a `COMPUTE` body could call no builtin: the expression's names answered `len` with the string `'len'`, so `len(self.items)` failed and the carry stayed at its default (`compute_builtins`) |
| OpenAI Agents SDK | a fan-out nested in one branch of another took the inner join as the outer one's, so the instructions after the outer join ran twice (`nested_fanout`) |
| frameworks | a `BRANCH` inside one arm of a fan-out hid the fan-out from the join analysis: the join and everything after it ran once per arm (`branch_in_parallel_arm`) |
| frameworks | a `LOOP` that reached its cap took its first forward edge without testing its guard (`loop_cap_forward_guards`) |
| Jac | the same `LOOP` ended without reaching `RETURN` when it stopped on its verdict, and at its cap took its first forward edge untested (`loop_cap_forward_guards`) |
| frameworks | a carry or field named `type` was renamed `type_` in the slot schema, so the answer was stored as JSON text under the carry and the guard on it never held (`soft_keyword_names`) |
| frameworks | a `list[T]` carry that a tool returned as JSON text was stored as the raw records, extra keys kept and missing fields absent (`list_of_records_carry`) |
| all four | a `recover:` region's counters ran for the whole run: in a `LOOP`, the second pass found its repairs spent and its question already answered, and faulted without asking (found by `recover_in_loop`, `recover_repair_in_loop`) |
| all four | `recover.repair.writes` was ignored: the expansion read it after taking the block off the node, so the repair wrote every operand |
| Jac | a return that did not fit its carry counted as a failed attempt inside a `recover:` region; the frameworks, and the spec, count it as a result (found by `recover_misfit`) |

## People and failures

`escalate_route`, `recover_repair` and `recover_escalate` pin `ESCALATE` (ais-spec §4.6)
and `recover:` (§10.6). `recover_in_loop` and `recover_repair_in_loop` pin that the
repairs and the question are per execution of the step, and `recover_misfit` that only a
raise is a failed attempt. A run scripts the person with `human:`, the replies in order and
`null` for no reply; a run without `human:` has nobody to ask. Both reach every backend
as `SIGIL_HUMAN_ANSWERS`. The cases are read through the same expansion the backends
apply (`src/compiler/mechanical/agir_expand.py`), so a region's generated instructions
are scripted and counted by name: `read_file__repair` answers like any slot, and
`read_file__check` has a visit count.

## What it does not cover yet

- `DELEGATE` (a tool-using model loop), data-`PARALLEL` (one worker per element) and
  `CALL`. Each needs a scripted tool-calling model, and the four backends script that
  differently.
- A repair `DELEGATE` that calls tools: the cases' repairs answer directly, for the
  reason above.
- Durable suspension while an `ESCALATE` waits (§4.6 makes it a MAY): every backend here
  waits in-process.
- A failed tool outside a `recover:` region (§10.1). The frameworks record the error and
  go on; the Jac backend still aborts the run. The spec says the first.
- Which write takes the task's filename when a program has several (§7.3). The Jac
  backend gives intermediate writes a derived name; the frameworks do not distinguish.
  The spec does not say.
- Whether a write may take its destination from an input carry that is not named as
  one. The Jac backend refuses unless the carry is named `out`, `output`, `dest` or
  `target` (optionally `_path`, `_file`, ...) or ends that way (`report_out_path`): it
  once overwrote the file it had been given to read. The frameworks bind any
  path-shaped read. The cases name destinations `out_path` / `..._out_path`, which
  every backend accepts.
- A `bool` carry handed a string. The frameworks read `"false"` as false; the Jac
  backend's `bool("false")` is true. Tools should return real booleans.
- An input the caller omits when there are several path inputs. The task-text fallback
  (§7.3) is applied differently.
- What a run prints as its report. The backends format it differently, so a caller
  that needs a value should have an `ACT` write it to a file.
- Step budgets, rate limits, slot retries.
- The text of a slot's prompt beyond "contains": the backends word prompts differently
  by design.
