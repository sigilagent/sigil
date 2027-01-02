---
name: sigil
description: Write an agent workflow as an AG-IR file and compile it with sigil into a Google ADK, OpenAI Agents SDK, Microsoft Agent Framework or Jac program. Use when asked to build, change or port an agent or multi-step LLM workflow for one of those, or when a file ends in .agir.
---

# Building agents with sigil

`sigil` is a compiler. You write one YAML file, an **AG-IR** (`<name>.agir`), that
describes an agent as a graph of typed steps. `sigil` checks it and lowers it to a
Python program for the agent framework the team already runs, or to a Jac program. You do not write the
framework code by hand, and you do not edit what `sigil` emits: change the AG-IR and
lower it again.

Why this instead of writing the framework code directly: in the emitted program a
model only fills typed slots. Every transition between steps is a guard evaluated in
code, every check is code, and a slot answer that does not match its type is retried
and then fails loudly. The same AG-IR behaves the same on every target: a suite of
programs is run on all four and must agree. Two things are outside it, so do not lean
on them: a tool that raises outside a `recover:` block, and an input the caller leaves
out.

`sigil` makes no model call and opens no network connection. Run it as often as you
like.

## The loop

```bash
sigil check agent.agir                 # names, the gate, then every target
sigil lower agent.agir --target adk -o out/
python out/<name>/agent.py "<task>" [--<input> <value> ...]
```

1. **Write** `<name>.agir`.
2. **Check** it: `sigil check <name>.agir`. Exit status `0` means it passed, `1`
   means the AG-IR is wrong and the report says how, `2` means the command line was
   wrong.
3. **Fix only what the report names**, then check again. Read the first error first:
   later ones are often caused by it. Do not add, drop or reword steps to get past a
   diagnostic. If a diagnostic can only be satisfied by changing what the agent does,
   stop and ask the user.
4. When it exits `0`, **lower** it: `sigil lower <name>.agir --target <t> -o
   <dir>`. Go by the exit status, not by `gate: ok`: the gate line comes before the
   targets, and a target can still fail after it. This writes `<dir>/<name>/agent.py` and an `__init__.py`. The three framework
   targets all write that same path, so give each target its own `-o` directory.
5. **Report** to the user: the path written, the target, any `(deviation)` lines
   (places where the target could not do exactly what the AG-IR says), and how to run
   it. Do not claim the agent works: `sigil` proves the program is well formed, and
   only a run against a model shows what it does.

Targets (`sigil targets` lists them):

| `--target` | Framework | Install to run the result | Entry object |
|---|---|---|---|
| `adk` | Google ADK 2.x | `pip install google-adk` | `root_agent` |
| `openai-agents` | OpenAI Agents SDK | `pip install openai-agents` | `run_workflow` |
| `maf` | Microsoft Agent Framework | `pip install agent-framework` | `workflow` |
| `jac` | Jac, Sigil's own runtime | the `jac` toolchain | one file, `<name>.jac` |

`--target jac` writes `<dir>/<name>.jac` instead of a package. Run it with
`jac run --no-serve <name>.jac -- "<task>" --<input>=<value>` (inputs need the `=`
form there).

`sigil check` with no `--target` checks all four. `--name <name>` overrides the name
taken from the frontmatter. `--json` prints one JSON document
(`ok`, `report`, `targets[]`) for scripts. The emitted program reads `SIGIL_MODEL` to
pick its model and the framework's usual API-key variables; it needs its framework and
nothing of Sigil.

## The document

One YAML document. The frontmatter `name` becomes the package name.

```yaml
---
name: <snake_case_name>
description: <what it does and when to use it>
---
agir_version: 0.2
standalone: true
shape: pipeline

types:                       # named enums and objects (may be {})
  <TypeName>:
    kind: enum
    members: [a, b, c]
  <OtherType>:
    kind: object
    fields:
      <field>: {type: str, doc: "what this field is"}

knowledge:                   # reference text a model step needs, in full
  <key>:
    resident_on: [<node id>, ...]
    body: |
      ...

walker:
  name: <CamelCaseName>
  carries:                   # every value that flows through the run
    task: {type: str, role: input}
    <input>: {type: str, role: input, doc: "..."}
    <value>: {type: <type>, produced_by: <node id>}

nodes:                       # the first node is the entry
  - id: <id>
    type: <OPCODE>
    reads:  [<carry>, ...]
    writes: [<carry>, ...]
    doc: "the instruction, in one or two sentences"

edges:                       # required: the control flow
  - {from: <id>, to: <id>, modality: mandatory}
  - {from: <id>, to: <id>, modality: mandatory, guard: "<carry> <op> <value>"}   # see Guards

tools:                       # the code that executable nodes run
  <tool_name>:
    sig: "(a, b) -> str"
    surface: OBSERVE         # or ACT·artifact for a tool that writes
    serves: [<node id>]
    body: |
      def <tool_name>(a, b):
          ...
```

What the fixed keys mean, so you can copy them without guessing:

- `agir_version`, `standalone`, `shape`: write them as shown.
- `types` and `knowledge` may be left out when empty.
- `modality: mandatory` is the normal edge. `forbidden` means the edge does not exist.
- A tool's `surface` is `OBSERVE` for a tool that reads or computes and `ACT·artifact`
  (with that middle dot) for one that writes. A node's `surface: artifact` marks the
  `ACT` that writes the deliverable.
- `serves` lists the nodes a tool runs for. Naming the tool on the node (`tool: <name>`)
  does the same.
- `sig` gives a type for one result (`-> str`) and names for several
  (`-> (ok, problems)`), matched to the node's `writes` by position.

Two keys are easy to forget and nothing works without them:

- **`edges`**. With no edges the run visits the first node and stops.
- **`walker.carries`**. A node may only read or write a declared carry (a read may also
  name a `knowledge` key). `role: input`
  is given on the command line (`task` is the positional argument, any other input is
  `--<name> <value>`). `produced_by: <node>` is written by that node.

## Opcodes: who executes a step

The node's `type` decides whether code, a model or a person runs it.

**A model fills a typed slot.** Use these only where the work needs judgment.

| type | use it for |
|---|---|
| `SELECT` | choose one member of an enum. The tightest form; prefer it. |
| `EXTRACT` | pull a declared object or typed value out of text. Set `output: <TypeName>`. |
| `MUTATE` | correct an existing value, changing only what must change. Set `output:`. |
| `GENERATE` | write new open-ended text. |
| `DELEGATE` | one bounded tool-using subtask the workflow leaves open ("explore until..."). Give it `autonomy: {tools: [...]}`. Do not split it into fixed steps. |

**Code runs, by construction.** These cannot be skipped or done wrong. Prefer them.

| type | use it for |
|---|---|
| `OBSERVE` | read or check something: read a file, fetch, validate. Name its `tool`. |
| `ACT` | cause an effect: write a file, send something. Name its `tool`; add `surface: artifact` when it writes the deliverable. |
| `COMPUTE` | a pure function of its inputs. Name its `tool`. |
| `BRANCH` | pick the next node from `guard`s on its out-edges. One edge may use `guard: otherwise`. |
| `LOOP` | a code check with a repair path. Set `cap: <n>` and a `tool` that returns the verdict; guard its out-edges on that verdict. |
| `RETURN` | the single exit. |

**A person answers.** Use this where the workflow needs someone's approval or decision.

| type | use it for |
|---|---|
| `ESCALATE` | ask a person. `doc` is the question, `reads` are shown with it, `writes` is one `str`, `bool` or enum carry for the answer. Route its out-edges on `<id>__status`, which you read but do not declare. |

```yaml
- {id: approve, type: ESCALATE, reads: [amount], writes: [approved], doc: "Approve this refund?"}
# edges
- {from: approve, to: decide, guard: "approve__status == answered"}
- {from: approve, to: hold,   guard: "approve__status in {timeout, unavailable, invalid}"}
```

The answer is written only when the status is `answered`. With no reply, no person to
ask, or a reply that is not an allowed answer, the answer keeps its value and the status
says which. A program that goes on without testing the status fails the check.

`cap` counts how many times the `LOOP` node itself runs. `cap: 3` is three checks at
most, so two repairs. When the cap is reached the run stops testing the verdict and
takes the loop's forward edge, the first out-edge that does not lead back into the loop.

What a run prints at the end differs by target. Anything a caller needs must be written
to a file by an `ACT`.

Rules that follow from this:

- A decision that needs judgment is a `SELECT` whose result a `BRANCH` then tests in
  code. A model never chooses a transition.
- A verification is an `OBSERVE` or `LOOP` tool returning a `bool`, tested by a guard.
  Never ask a model to "double-check".
- One obligation per model step. More than six mandates in one `GENERATE` fails the
  gate (`G2_OVERLOAD`): split it.
- Every `OBSERVE`, `ACT`, `COMPUTE` and `LOOP` needs a tool. A node with none has
  nothing to run.
- Exactly one `RETURN`. Every node must be reachable from the first.
- Two branches may meet at one node. It runs when the branch that was taken arrives.
- A `doc` on a model step is an instruction to the model, not a check. "Exactly three
  sentences" in a `doc` is a request. If it must hold, check it in code.

## When a tool fails: `recover:`

What a target does when a tool raises differs: some record the error and go on, Jac
stops the run. To make it the same everywhere, and to repair and retry, add `recover:`
to the `OBSERVE`, `ACT`, `COMPUTE` or `CALL` that can fail:

```yaml
- id: read_file
  type: OBSERVE
  tool: read_text
  reads: [path]
  writes: [text]
  recover:
    attempts: 2          # repairs before giving up
    repair:
      doc: "Work out which file the task meant and correct the path."
      tools: [list_dir]  # optional
    escalate:            # optional: ask a person when the repairs run out
      doc: "Reading the input failed."
```

On failure a model repairs the node's inputs (`path` here, never `text`) and the same node
runs again. When the attempts run out it asks a person, if `escalate` is there, whether to
retry. If nothing works the run stops with `unrecovered failure`, instead of reporting
success. The node's edges stay as you wrote them.

- The repair may change what the node is given, never what it produces.
- An `ACT` with `attempts` above 0 must be marked `idempotent: true`, because a retry
  repeats its effect. For an effect that must not happen twice, use `attempts: 0` and
  `escalate`.
- A guard may read `read_file__ok` and `read_file__error`; do not declare them.

## Guards

A guard is one of four forms, with the carry on the left:

| form | example |
|---|---|
| a carry | `fields_ok` |
| a negated carry | `not fields_ok` |
| a carry compared with one value | `severity >= 3`, `count == 0`, `status == 'open'`, `kind != other`, `total < limit` |
| a carry in a set | `kind in {billing, bug}` |

The carry may be a field of an object carry (`invoice.total >= 10000`). The value is a
number, a quoted string, `true`/`false`, an enum member (bare or quoted) or another
carry. The operators are `==  !=  <  <=  >  >=`. `otherwise` marks the default edge.

There is no `and`, no `or`, no function call, no arithmetic. `sigil check` refuses a
guard outside these forms. Compute anything richer in a tool into a `bool` carry and
guard on that. Guards on a node are tried in edge order and the first that holds wins.

## Carries and types

Types are `str`, `int`, `float`, `bool`, `list`, `dict`, `list[str]`, a name declared
under `types:`, or `list[<that name>]`. Type every carry. When a model step writes a carry that a
tool then reads, the carry's type must match what the tool expects: an untyped carry
across that boundary fails the gate (`G4`), because it would crash at run time.

**A list of records** that a model fills is an object with a list field, because a
model step's `output` is a type name. Tools receive it as a `dict` whose list holds one
`dict` per record. A list that only code produces can be a `list[Item]` carry directly.
A field's type may be any type a carry can have, including an enum or another object.

```yaml
types:
  Item:
    kind: object
    fields:
      owner: {type: str, doc: "who does it; empty if nobody"}
      what: {type: str, doc: "the action"}
  ItemList:
    kind: object
    fields:
      items: {type: "list[Item]", doc: "one entry per action"}
```

There are no optional fields. Use an empty string or `0` for "not given" and say so in
the field's `doc`.

**A carry no step has written holds its type's default**: `""`, `0`, `0.0`, `false`, an
empty list or dict, an object with every field at its default. An enum holds its
**first member**. That happens whenever a step sits on a branch that was not taken, so
a tool after a merge cannot tell "never set" from "set to the first member". Put a
neutral member first (`none`, `unknown`) when a branch may skip the step.

Do not name a carry `path`, `content`, `text`, `data`, `file`, `out` or `dest`. Tool
parameters are bound to carries by name, so a carry with one of those names is passed
to every tool that has such a parameter. Use `ticket_path`, `reply_text`, `out_file`.

## Tools

A tool is a self-contained Python function in `body:`. Its name is the tool's name and
its parameters match `sig`. Import what it needs inside the function. To return
several values, declare them in `sig` (`-> (ok, problems)`) and return a tuple; the
node's `writes` lists the carries in the same order.

Parameters bind to carries by name: a parameter `ticket_text` receives the carry
`ticket_text`. Name them the same and nothing else matters.

A parameter with no carry of its name binds by role, which is how the built-ins below
are used. A path parameter (`path`, `file`, `out`, `dest`, ...) takes the read whose
name ends in `_path` or `_file`. A content parameter (`content`, `text`, `data`,
`body`, ...) takes the first read that is not path-shaped. So `read_file` with
`reads: [ticket_path]` reads that file, and `write_file` with
`reads: [report_text, out_path]` writes the text to the path, in either order.

Name the input that says where to write `out_path`, or end it in `_out_path`
(`report_out_path`). An input path with any other name is taken to be a file to read,
and not every target will write to it.

A tool should not raise for a failure it expects. Return a verdict (a `bool` and a
message) and route on it. What happens when a tool does raise is not the same on every
target, unless the node has a `recover:` block (below the opcodes). The built-ins do not raise either: `read_file` on a missing file returns a
string beginning `[read_file: no such file`, so check for it if the file may be absent.

A typed value has one form at the tool boundary, the same on every target:

| the carry's type | a tool body receives | a tool body returns |
|---|---|---|
| a declared object | a `dict` with every declared field | a `dict`; a missing field takes its default |
| a declared enum | a `str`, the member's name | the member's name |
| `str`, `int`, `float`, `bool`, `list`, `dict` | that value | that value |

So read `fields["severity"]` and compare `category == "billing"`. Do not use attribute
access (`fields.severity`) or `.name`/`.value`: they are not portable.

These common tools are built in. Declare the name with no `body` and the compiler
supplies it:

| builtin | signature |
|---|---|
| `read_file` | `(path) -> str` |
| `list_dir` | `(path) -> str` |
| `glob_files` | `(pattern, path) -> str` |
| `grep` | `(pattern, path) -> str` |
| `write_file` | `(path, content) -> str` |
| `run_command` | `(command) -> str` |
| `http_get` | `(url) -> str` |

## Knowledge

Reference material a model step needs (a rubric, a required format, a style rule) goes
under `knowledge`, in full, with `resident_on` naming the nodes that use it. It is put
in those steps' prompts. Never write "see the policy document": if the text is not in
the AG-IR, the agent does not have it.

## A complete example

A support-ticket triage agent. It passes `sigil check` and runs on every target. Note the
shape: a model classifies and extracts; code validates what the model extracted, with a
capped repair loop; code routes on the validated value; a model drafts; code writes.

```yaml
---
name: ticket_triage
description: Triage one inbound support ticket — classify it, extract its fields, validate them, and draft either a customer reply or an on-call page. Use when a support ticket needs routing.
---
agir_version: 0.2
standalone: true
shape: pipeline

types:
  Category:
    kind: enum
    members: [billing, bug, account, other]
  TicketFields:
    kind: object
    fields:
      customer_email: {type: str, doc: "the customer's email address, exactly as written in the ticket"}
      product: {type: str, doc: "the product or plan the ticket is about"}
      severity: {type: int, doc: "1 (question) .. 4 (outage / data loss / money taken in error)"}
      summary: {type: str, doc: "one sentence: what is wrong, in the customer's terms"}

knowledge:
  severity_rubric:
    resident_on: [extract_fields, fix_fields]
    body: |
      Severity, strictly:
        4 — production down, data loss, or the customer was charged in error
        3 — a core feature is broken for this customer, no workaround
        2 — broken, but a workaround exists
        1 — a question or a request
  reply_style:
    resident_on: [draft_reply]
    body: |
      Plain, warm, specific. Restate the problem in one sentence, say what happens
      next and when. Never promise a refund or a fix date. Sign off as "Support Team".

walker:
  name: TicketTriage
  carries:
    task: {type: str, role: input}
    ticket_path: {type: str, role: input, doc: "path to the ticket text file"}
    ticket_text: {type: str, produced_by: read_ticket}
    category: {type: Category, produced_by: classify}
    fields: {type: TicketFields, produced_by: extract_fields}
    fields_ok: {type: bool, produced_by: validate_fields}
    field_problems: {type: str, produced_by: validate_fields}
    severity: {type: int, produced_by: validate_fields}
    reply_md: {type: str, produced_by: draft_reply}
    page_text: {type: str, produced_by: draft_page}
    triage_path: {type: str, produced_by: write_triage}

nodes:
  - id: read_ticket
    type: OBSERVE
    tool: read_file
    reads: [ticket_path]
    writes: [ticket_text]
    doc: "Read the ticket."
  - id: classify
    type: SELECT
    reads: [ticket_text]
    writes: [category]
    doc: "Which queue does this ticket belong to?"
  - id: extract_fields
    type: EXTRACT
    output: TicketFields
    reads: [ticket_text]
    writes: [fields]
    doc: "Extract the ticket's fields. Use the severity rubric exactly."
  - id: validate_fields
    type: LOOP
    cap: 2
    tool: validate_fields
    reads: [fields, ticket_text]
    writes: [fields_ok, field_problems, severity]
    doc: "Check the extracted fields in code. Two checks at most, so one repair, then advance."
  - id: fix_fields
    type: MUTATE
    output: TicketFields
    reads: [fields, field_problems, ticket_text]
    writes: [fields]
    doc: "Correct exactly the fields listed in field_problems, using the ticket text. Leave every other field unchanged."
  - id: route_severity
    type: BRANCH
    reads: [severity]
  - id: draft_page
    type: GENERATE
    reads: [ticket_text, category, fields]
    writes: [page_text]
    doc: "Write a terse on-call page (max 4 lines): severity, product, customer email, and the one-sentence summary."
  - id: draft_reply
    type: GENERATE
    reads: [ticket_text, category, fields]
    writes: [reply_md]
    doc: "Write the reply to the customer."
  - id: write_triage
    type: ACT
    surface: artifact
    tool: write_triage
    reads: [category, fields, severity, reply_md, page_text]
    writes: [triage_path]
    doc: "Write the triage record."
  - id: done
    type: RETURN
    reads: [triage_path, category, severity]

edges:
  - {from: read_ticket, to: classify, modality: mandatory}
  - {from: classify, to: extract_fields, modality: mandatory}
  - {from: extract_fields, to: validate_fields, modality: mandatory}
  - {from: validate_fields, to: route_severity, modality: mandatory, guard: "fields_ok"}
  - {from: validate_fields, to: fix_fields, modality: mandatory, guard: "not fields_ok"}
  - {from: fix_fields, to: validate_fields, modality: mandatory}
  - {from: route_severity, to: draft_page, modality: mandatory, guard: "severity >= 3"}
  - {from: route_severity, to: draft_reply, modality: mandatory, guard: otherwise}
  - {from: draft_page, to: write_triage, modality: mandatory}
  - {from: draft_reply, to: write_triage, modality: mandatory}
  - {from: write_triage, to: done, modality: mandatory}

tools:
  read_file:
    surface: OBSERVE
    serves: [read_ticket]
  validate_fields:
    sig: "(fields, ticket_text) -> (fields_ok, field_problems, severity)"
    surface: OBSERVE
    serves: [validate_fields]
    body: |
      def validate_fields(fields, ticket_text):
          import re
          f = dict(fields or {})
          problems = []
          email = str(f.get("customer_email") or "").strip()
          if not re.fullmatch(r"[^@\s]+@[^@\s]+\.[A-Za-z]{2,}", email):
              problems.append("customer_email is not a valid address")
          elif email.lower() not in (ticket_text or "").lower():
              problems.append("customer_email does not appear in the ticket")
          try:
              sev = int(f.get("severity"))
          except (TypeError, ValueError):
              sev = 0
          if sev not in (1, 2, 3, 4):
              problems.append("severity must be an integer 1..4")
          if not str(f.get("summary") or "").strip():
              problems.append("summary is empty")
          return (not problems), "; ".join(problems), max(1, min(4, sev or 1))
  write_triage:
    sig: "(category, fields, severity, reply_md, page_text) -> str"
    surface: ACT·artifact
    serves: [write_triage]
    body: |
      def write_triage(category, fields, severity, reply_md, page_text):
          import json, os
          rec = {"category": category, "severity": severity, "fields": fields,
                 "action": "page" if page_text else "reply",
                 "page": page_text or None, "reply": reply_md or None}
          path = os.path.join(os.getcwd(), "triage.json")
          with open(path, "w", encoding="utf-8") as f:
              json.dump(rec, f, indent=2)
          return path
```

Run it after lowering:

```bash
sigil lower ticket_triage.agir --target adk -o out/
python out/ticket_triage/agent.py "triage this ticket" --ticket_path ticket.txt
```

## When the check fails

`sigil check` runs three passes and stops at the first that fails.

A passing check prints `gate: ok (N lines lowered)` and one line per target. The
structure pass prints only when it fails. Where no `jac` is installed, the gate line
says `not type-checked: no jac to check with`: the Jac target was lowered but not
type-checked, and the check still passes.

**`structure: FAILED`** lists names that point at nothing and guards the targets would
not agree on. Each line names the node or edge.

| the report says | fix |
|---|---|
| `node 'x' reads 'y', which is not a declared carry or a knowledge key` | declare `y` under `walker.carries`, or fix the spelling |
| `node 'x' writes 'y', which walker.carries does not declare` | declare `y` with `produced_by: x` |
| `edge a -> b: 'b' (to) is not a node id` | fix the id, or add the node |
| `edge a -> b: guard "..." reads 'y', which is not a declared carry` | a guard may only test carries; fix the name |
| `edge a -> b: guard "..." is not a portable guard` | rewrite it in one of the four forms under Guards, or compute a `bool` carry in a tool |
| `carry 'y' is produced_by 'x', which is not a node` | fix the node id |
| `no RETURN node` | add one `RETURN` and an edge into it |
| `ESCALATE 'x': no out-edge tests x__status` | route on `x__status == answered`, and send the other statuses somewhere |
| `ACT 'x' has recover with attempts N but is not declared idempotent` | add `idempotent: true` if a retry is harmless; otherwise `attempts: 0` and `escalate` |
| `node 'x': the repair may not write y, which 'x' itself produces` | let the repair write only the node's inputs |
| `node 'x': recover.repair.doc is required` | say what the repair may change |

**`gate: FAILED`** is the compiler's own verdict.

| the report says | cause | fix |
|---|---|---|
| `lowered module has no nodes` | the YAML did not parse, often an unquoted `:` in a value | quote the value, or use a `body: |` block |
| `tool 'x': body is not valid Python` | a syntax error in a tool `body` | fix the line it names |
| `jac check: N error(s)` | the lowered program does not type-check, usually a carry whose type does not fit how a guard or tool uses it | read the first error; it quotes the guard or call |
| `G4: carry 'y' crosses model->code untyped` | a model step writes a carry a tool reads, and the carry has no type | give the carry the type the tool expects |
| `G4: N of M nodes are unreachable from entry` | a missing edge | add the edge that reaches them |
| `G2_OVERLOAD` | one model step holds too many obligations | split it into one step per obligation |

**`target <t>: FAILED`** means the gate passed but that target could not lower the
AG-IR. The message names the construct.

### Read every `(deviation)` line

A deviation is not a failure: the program was written. It records where the target
does something other than exactly what the AG-IR says. Some are properties of the
target and you only pass them on to the user (a `MUTATE` lowering as a whole-value
revision). Others mean the AG-IR should be fixed before anyone runs it:

- `cycle(s) ... carry no LOOP cap`: give the loop node a `cap`.
- a hollow `OBSERVE`/`COMPUTE` re-owned to a model slot: the node has no tool, so a
  model is now guessing a value code was meant to produce. Bind a tool.
- an `ACT` with no tool: it will write its first text operand to a path taken from the
  task. Bind a tool that writes what you mean, where you mean.

## Limits

- `sigil` does not run the agent and does not know whether its answers are good.
- The framework targets do not cover live MCP tool dispatch or messaging channels.
- A cycle with no `LOOP` cap is bounded only by the program's step budget. Give every
  loop a `cap`.
