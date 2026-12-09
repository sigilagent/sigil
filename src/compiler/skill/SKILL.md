---
name: sigilc
description: Write an agent workflow as an AG-IR file and compile it with sigilc into a Google ADK, OpenAI Agents SDK, Microsoft Agent Framework or Jac program. Use when asked to build, change or port an agent or multi-step LLM workflow for one of those, or when a file ends in .agir.
---

# Building agents with sigilc

`sigilc` is a compiler. You write one YAML file, an **AG-IR** (`<name>.agir`), that
describes an agent as a graph of typed steps. `sigilc` checks it and lowers it to a
Python program for the agent framework the team already runs, or to a Jac program. You do not write the
framework code by hand, and you do not edit what `sigilc` emits: change the AG-IR and
lower it again.

Why this instead of writing the framework code directly: in the emitted program a
model only fills typed slots. Every transition between steps is a guard evaluated in
code, every check is code, and a slot answer that does not match its type is retried
and then fails loudly. The same AG-IR behaves the same on every target.

`sigilc` makes no model call and opens no network connection. Run it as often as you
like.

## The loop

```bash
sigilc check agent.agir                 # names, the gate, then every target
sigilc lower agent.agir --target adk -o out/
python out/<name>/agent.py "<task>" [--<input> <value> ...]
```

1. **Write** `<name>.agir`.
2. **Check** it: `sigilc check <name>.agir`. Exit status `0` means it passed, `1`
   means the AG-IR is wrong and the report says how, `2` means the command line was
   wrong.
3. **Fix only what the report names**, then check again. Read the first error first:
   later ones are often caused by it. Do not add, drop or reword steps to get past a
   diagnostic. If a diagnostic can only be satisfied by changing what the agent does,
   stop and ask the user.
4. When it prints `gate: ok`, **lower** it: `sigilc lower <name>.agir --target <t> -o
   <dir>`. This writes `<dir>/<name>/agent.py` and an `__init__.py`.
5. **Report** to the user: the path written, the target, any `(deviation)` lines
   (places where the target could not do exactly what the AG-IR says), and how to run
   it. Do not claim the agent works: `sigilc` proves the program is well formed, and
   only a run against a model shows what it does.

Targets (`sigilc targets` lists them):

| `--target` | Framework | Install to run the result | Entry object |
|---|---|---|---|
| `adk` | Google ADK 2.x | `pip install google-adk` | `root_agent` |
| `openai-agents` | OpenAI Agents SDK | `pip install openai-agents` | `run_workflow` |
| `maf` | Microsoft Agent Framework | `pip install agent-framework` | `workflow` |
| `jac` | Jac, Sigil's own runtime | the `jac` toolchain | one file, `<name>.jac` |

`--target jac` writes `<dir>/<name>.jac` instead of a package. Run it with
`jac run --no-serve <name>.jac -- "<task>" --<input>=<value>` (inputs need the `=`
form there).

`sigilc check` with no `--target` checks all four. `--json` prints one JSON document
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
  - {from: <id>, to: <id>, modality: mandatory, guard: "<python expression over carries>"}

tools:                       # the code that executable nodes run
  <tool_name>:
    sig: "(a, b) -> str"
    surface: OBSERVE         # or ACT·artifact for a tool that writes
    serves: [<node id>]
    body: |
      def <tool_name>(a, b):
          ...
```

Two keys are easy to forget and nothing works without them:

- **`edges`**. With no edges the run visits the first node and stops.
- **`walker.carries`**. A node may only read or write a declared carry (a read may also
  name a `knowledge` key). `role: input`
  is given on the command line (`task` is the positional argument, any other input is
  `--<name> <value>`). `produced_by: <node>` is written by that node.

## Opcodes: who executes a step

The node's `type` decides whether code or a model runs it.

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
| `RETURN` | the single exit. Its `reads` are what the run reports. |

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

## Carries and types

Types are `str`, `int`, `float`, `bool`, `list`, `dict`, `list[str]`, or a name
declared under `types:`. Type every carry. When a model step writes a carry that a
tool then reads, the carry's type must match what the tool expects: an untyped carry
across that boundary fails the gate (`G4`), because it would crash at run time.

Do not name a carry `path`, `content`, `text`, `data`, `file`, `out` or `dest`. Tool
parameters are bound to carries by name, so a carry with one of those names is passed
to every tool that has such a parameter. Use `ticket_path`, `reply_text`, `out_file`.

## Tools

A tool is a self-contained Python function in `body:`. Its name is the tool's name and
its parameters match `sig`. Import what it needs inside the function. To return
several values, declare them in `sig` (`-> (ok, problems)`) and return a tuple; the
node's `writes` lists the carries in the same order.

Parameters bind to carries by name: a parameter `ticket_text` receives the carry
`ticket_text`. Name them the same.

**Do not assume how a typed value arrives in a tool body.** The targets differ:

| the carry's type | on `adk`, `openai-agents`, `maf` | on `jac` |
|---|---|---|
| a declared object | a `dict` | an object with attributes |
| a declared enum | a string, the member's name | an enum member |
| `str`, `int`, `float`, `bool` | the same everywhere | the same everywhere |

So a tool that reads an object or an enum normalises it first. Then one AG-IR runs
on every target:

```python
fields = fields if isinstance(fields, dict) else (dict(vars(fields)) if fields else {})
category = getattr(category, "name", category)
```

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

A support-ticket triage agent. It passes `sigilc check` and runs on every target. Note the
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
    doc: "Check the extracted fields in code; repair at most twice, then advance."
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
          # a declared object is a dict on the framework targets and an object on jac
          f = fields if isinstance(fields, dict) else (dict(vars(fields)) if fields else {})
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
          fields = fields if isinstance(fields, dict) else (dict(vars(fields)) if fields else {})
          category = getattr(category, "name", category)   # an enum member on jac, a string elsewhere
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
sigilc lower ticket_triage.agir --target adk -o out/
python out/ticket_triage/agent.py "triage this ticket" --ticket_path ticket.txt
```

## When the check fails

`sigilc check` runs three passes and stops at the first that fails.

**`structure: FAILED`** lists names that point at nothing. Each line names the node or
edge.

| the report says | fix |
|---|---|
| `node 'x' reads 'y', which is not a declared carry or a knowledge key` | declare `y` under `walker.carries`, or fix the spelling |
| `node 'x' writes 'y', which walker.carries does not declare` | declare `y` with `produced_by: x` |
| `edge a -> b: 'b' (to) is not a node id` | fix the id, or add the node |
| `edge a -> b: guard "..." reads 'y', which is not a declared carry` | a guard may only test carries; fix the name |
| `carry 'y' is produced_by 'x', which is not a node` | fix the node id |
| `no RETURN node` | add one `RETURN` and an edge into it |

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

- `sigilc` does not run the agent and does not know whether its answers are good.
- The framework targets do not cover live MCP tool dispatch or messaging channels.
- A cycle with no `LOOP` cap is bounded only by the program's step budget. Give every
  loop a `cap`.
