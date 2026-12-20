"""Tests — the mechanical back-end (LOWER).

The invariant under test: a synthesized tool must actually RUN its body. LIFT is
free to emit a tool `body` either as bare statements or as a complete `def`; both
shapes have to lower to a wrapper that returns the body's value. The complete-def
shape is the dangerous one — nesting it inside the wrapper is valid Python, so
`jac check` (and therefore the COMPILE compile oracle) stays green while every tool
call silently returns None.
"""

# A tool whose body is a COMPLETE def — the shape LIFT emits when the skill's
# snippet is itself a function.
glob DEF_BODY_IR: str = """---
name: shout
description: Uppercase some text.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  upcase:
    sig: "(text: str) -> str"
    surface: SENSE
    doc: "Uppercase the text."
    body: |
      def upcase(text):
          return (text or "").upper()
walker:
  name: ShoutAgent
  carries:
    task:
      type: str
      role: input
    loud:
      type: str
      produced_by: shout_it
nodes:
  - id: shout_it
    type: SENSE
    owner: code
    op: upcase
    reads: [task]
    writes: [loud]
  - id: done
    type: TERMINAL
edges:
  - {from: shout_it, to: done, modality: mandatory}
""";

# The same tool written the way the authoring contract asks for: bare statements.
glob STMT_BODY_IR: str = DEF_BODY_IR.replace(
    "      def upcase(text):\n          return (text or \"\").upper()",
    "      return (text or \"\").upper()"
);

test "a complete-def tool body is delegated to, not just nested" {
    src = transpile_ir(DEF_BODY_IR, "shout_def");
    assert "def _upcase(text=None):" in src;
    assert "def upcase(text):" in src;               # the body rode along verbatim
    assert "    return upcase(text=text)" in src;    # …and is actually CALLED
}

test "a bare-statement tool body is left alone" {
    src = transpile_ir(STMT_BODY_IR, "shout_stmt");
    assert "def _upcase(text=None):" in src;
    assert 'return (text or "").upper()' in src;
    assert "return upcase(" not in src;              # nothing to delegate to
}

# An ACT tool that writes a file: `path` names a destination, and no carry holds
# it. Binding it to None hands the tool a null path and the module raises at run
# time — the failure the delegating-call fix above surfaces.
glob ACT_PATH_IR: str = """---
name: saver
description: Save a note to a file.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  write_note:
    sig: "(content: str, path: str) -> str"
    surface: ACT·artifact
    doc: "Write content to path."
    body: |
      def write_note(content, path):
          with open(path, "w") as f:
              f.write(content)
          return path
walker:
  name: SaveAgent
  carries:
    task:
      type: str
      role: input
    note:
      type: str
      role: input
    saved:
      type: str
      produced_by: save_it
nodes:
  - id: save_it
    type: ACT
    owner: code
    op: write_note
    tool: write_note
    reads: [note]
    writes: [saved]
  - id: done
    type: TERMINAL
edges:
  - {from: save_it, to: done, modality: mandatory}
""";

test "an ACT tool's destination param resolves to a real path, never None" {
    src = transpile_ir(ACT_PATH_IR, "saver");
    assert "_write_note(self.note, _outname(self.task, \"saved.out\"))" in src;
    assert "_write_note(self.note, None)" not in src;
}

# path-FIRST write tool + a single content read: the blind positional fallback
# used to bind the CONTENT carry to `path` and leave `content` None — every
# deliverable became a 0-byte file named after its own content (caught live:
# algorithmic-art wrote an empty file literally called "Organic Fusion").
glob ACT_PATHFIRST_IR: str = """---
name: exporter
description: Export authored philosophy to a file.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  write_file:
    sig: "(path: str, content: str) -> str"
    surface: ACT·artifact
    serves: [export_it]
    doc: "Write content to path."
    body: |
      def write_file(path, content):
          with open(path, "w") as f:
              f.write(content or "")
          return path
walker:
  name: ExportAgent
  carries:
    task:
      type: str
      role: input
    philosophy_md:
      type: str
      role: input
    exported:
      type: str
      produced_by: export_it
nodes:
  - id: export_it
    type: ACT
    owner: code
    reads: [philosophy_md]
    writes: [exported]
  - id: done
    type: TERMINAL
    reads: [exported]
edges:
  - {from: export_it, to: done}
""";

test "a path-first write tool binds content by ROLE, not position" {
    src = transpile_ir(ACT_PATHFIRST_IR, "exporter");
    # content param gets the content carry; path param falls to the task-derived name
    assert "_write_file(_outname(self.task, \"exported.out\"), self.philosophy_md)" in src;
    # the misbinding this fixes: content carry as path, content None
    assert "_write_file(self.philosophy_md, None)" not in src;
}

# The read side of the same hole: a SENSE tool whose path param has no carry to
# bind — the input filename lives only in the task string. The ACT-only rung
# left it None and the tool's own guard killed the run at the FIRST node
# (caught live: _read_input_csv(None) -> "'path' must be a non-empty string").
glob SENSE_PATH_IR: str = """---
name: csv-reader
description: Read the input CSV named by the task.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  read_input_csv:
    sig: "(path: str) -> list"
    surface: SENSE
    serves: [read_it]
    doc: "Read a CSV file into rows."
    body: |
      def read_input_csv(path):
          if not isinstance(path, str) or not path:
              raise ValueError("'path' must be a non-empty string")
          import csv
          with open(path) as f:
              return list(csv.reader(f))
walker:
  name: CsvAgent
  carries:
    task:
      type: str
      role: input
    rows:
      type: list
      produced_by: read_it
nodes:
  - id: read_it
    type: SENSE
    owner: code
    op: read_input_csv
    tool: read_input_csv
    writes: [rows]
  - id: done
    type: TERMINAL
    reads: [rows]
edges:
  - {from: read_it, to: done, modality: mandatory}
""";

test "a SENSE tool's input path resolves from the task, never None" {
    src = transpile_ir(SENSE_PATH_IR, "csv-reader");
    assert "_read_input_csv(_inname(self.task))" in src;
    assert "_read_input_csv(None)" not in src;
    # and never the ACT helper: _outname prefers the save-verb filename, which
    # on the read side is the OUTPUT
    assert "_read_input_csv(_outname" not in src;
}

test "_inname prefers the read-verb filename and skips save-claimed ones" {
    import os;
    import re;
    asset = "";
    with open(os.path.join(os.path.dirname(__file__), "assets", "osp_runtime.py.txt")) as f {
        asset = str(f.read());
    }
    m = re.search(r"def _inname\(.*?(?=\ndef )", asset, re.S);
    assert m, "_inname must ship in the runtime asset";
    ns: dict[str, any] = {};
    exec(str(m.group(0)), ns);
    fn = ns["_inname"];
    # the two live task shapes
    assert fn("messy.csv") == "messy.csv";
    assert fn("clean the CSV file messy.csv and summarize it") == "messy.csv";
    # the misbind _outname would make: save-verb filename is the OUTPUT
    assert fn("clean data.csv and save as out.csv") == "data.csv";
    # bare-filename fallback skips save-claimed names even with no read verb
    assert fn("take stuff.csv then save as out.csv") == "stuff.csv";
    # no input named: honest empty, the tool's guard speaks
    assert fn("write a poem and save as poem.txt") == "";
    # absolute paths survive WHOLE — \b before a '/' can never hold, so the old
    # regex silently stripped the leading slash (read-verb path) or plucked a
    # basename fragment out of the middle of the pathname (bare fallback)
    assert fn("read the packet /a/b/campaign-list.explainer.json and explain it")
           == "/a/b/campaign-list.explainer.json";
    assert fn("explain the component using the packet at /a/b/campaign-list.explainer.json")
           == "/a/b/campaign-list.explainer.json";
    assert fn("load ~/data/in.csv and chart it") == "~/data/in.csv";
}

# `task` is not always the only input the IR declares. A carry marked
# `role: input` that no node produces can ONLY come from the invocation — bind
# just `task` and that field keeps its "" default, so the first node reading it
# dies on empty input. Same class as #85: the lowering dropping the IR's data on
# the way to the walker.
test "every unproduced input carry is bound at spawn, not just `task`" {
    src = transpile_ir(ACT_PATH_IR, "saver");
    # direct args (#argparse): the carry binds from caller params, falling back
    # to the task text, and the manifest is exported for the calling surface
    assert "spawn SaveAgent(task=task, note=str(_text_or_file(params.get('note', (_task_file_for('note', task) or _input_or_task('note', task)))))" in src;   # a content input handed a PATH is read; else the model reads it out of the task
    assert "_EJ_PARAM_KEYS: list[any] = ['note']" in src;
    assert "spawn SaveAgent(task=task);" not in src;
}

# An input the caller did not pass is read out of the task by the model, not
# replaced by the whole task: hackernews_topic_log searched Hacker News for the
# entire sentence "Find recent Hacker News posts about the topic: agentic AI ..."
# (0 hits; the topic alone had 73), and every run appended nothing, as designed.
test "an unpassed str input is read out of the task, with the task text as fallback" {
    src = transpile_ir(ACT_PATH_IR, "saver");
    # the helper is emitted once, ahead of run(), and it is a model call
    assert src.count("def _input_from_task(name: str, about: str, task: str) -> str by llm") == 1;
    assert "sem _input_from_task = " in src;
    assert src.index("def _input_or_task(") < src.index("def run(task: str");
    # SIGIL_INPUT_EXTRACT=0 (or nothing extracted) keeps the task text
    assert "if not _sigil_on(\"INPUT_EXTRACT\") { return task; }" in src;
    assert "return got if got else task;" in src;
    # and a module whose only input is `task` gets no helper and no extra call
    plain = transpile_ir(ACT_PATH_IR.replace("role: input", "produced_by: nobody"), "saver");
    if "_input_or_task('" not in plain { assert "def _input_from_task(" not in plain; }
}

# The other half of that rule: binding is for inputs the invocation actually
# supplies. A carry a node produces already has a source, and a non-str input
# cannot take the task text — binding either would fabricate data.
glob MIXED_INPUT_IR: str = """---
name: mixed
description: Inputs of several shapes.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  peek:
    sig: "(src_path: str) -> bool"
    surface: SENSE
    doc: "True if the path is non-empty."
    body: |
      def peek(src_path):
          return bool(src_path)
walker:
  name: MixedAgent
  carries:
    task:
      type: str
      role: input
    src_path:
      type: str
      role: input
    retries:
      type: int
      role: input
    seen:
      type: bool
      produced_by: peek_it
nodes:
  - id: peek_it
    type: SENSE
    owner: code
    op: peek
    tool: peek
    reads: [src_path]
    writes: [seen]
  - id: done
    type: TERMINAL
edges:
  - {from: peek_it, to: done, modality: mandatory}
""";

# A fan-out into independent checks that converge on a gate — the shape every
# "verify these N things, then decide" rule lowers to.
glob FANOUT_GATE_IR: str = """---
name: fanchk
description: Fan out two checks, then gate on both.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  check_a:
    sig: "(text: str) -> bool"
    surface: SENSE
    doc: "First check."
    body: |
      def check_a(text):
          return bool(text)
  check_b:
    sig: "(text: str) -> bool"
    surface: SENSE
    doc: "Second check."
    body: |
      def check_b(text):
          return len(text) > 1
  gate_all:
    sig: "(a_ok: bool, b_ok: bool) -> bool"
    surface: SENSE
    doc: "True when both checks hold."
    body: |
      def gate_all(a_ok, b_ok):
          return bool(a_ok) and bool(b_ok)
walker:
  name: FanAgent
  carries:
    task:
      type: str
      role: input
    a_ok:
      type: bool
      produced_by: run_check_a
    b_ok:
      type: bool
      produced_by: run_check_b
    all_ok:
      type: bool
      produced_by: gate
nodes:
  - id: fan
    type: SPAWN
    owner: code
  - id: run_check_a
    type: CODE
    owner: code
    op: check_a
    tool: check_a
    reads: [task]
    writes: [a_ok]
  - id: run_check_b
    type: CODE
    owner: code
    op: check_b
    tool: check_b
    reads: [task]
    writes: [b_ok]
  - id: gate
    type: ROUTE
    owner: code
    op: gate_all
    tool: gate_all
    reads: [a_ok, b_ok]
    writes: [all_ok]
  - id: done
    type: TERMINAL
edges:
  - {from: fan, to: run_check_a, modality: mandatory}
  - {from: fan, to: run_check_b, modality: mandatory}
  - {from: run_check_a, to: gate, modality: mandatory}
  - {from: run_check_b, to: gate, modality: mandatory}
  - {from: gate, to: done, guard: "all_ok == true"}
  - {from: gate, to: fan, guard: "all_ok == false"}
""";

# Taking only the first forward edge left run_check_b unreachable, so `b_ok` kept
# its default and the gate could never pass.
test "a fan-out visits every unguarded forward edge, not just the first" {
    src = transpile_ir(FANOUT_GATE_IR, "fanchk");
    assert "visit [-->][?:RunCheckA];" in src;
    assert "visit [-->][?:RunCheckB];" in src;
}

# A code ROUTE has to DECIDE before it branches: emitting only the branch left
# `all_ok` at its `False` default forever, so the route looped through its repair
# edge until the step budget blew.
test "a code ROUTE calls the tool that computes its own guard" {
    src = transpile_ir(FANOUT_GATE_IR, "fanchk");
    assert "self.all_ok = " in src;
    assert "_gate_all(self.a_ok, self.b_ok)" in src;
}

glob BUDGET_ROUTE_IR: str = """---
name: budgeted
description: A bounded repair loop — the route's budget guard is the bound.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
walker:
  name: BudgetedAgent
  carries:
    task: {type: str, role: input}
    errors: {type: str, produced_by: check_it}
    ok: {type: bool, produced_by: check_it}
    round: {type: int, produced_by: bump}
nodes:
  - id: check_it
    type: ROUTE
    owner: code
    op: check_it
    tool: check_it
    reads: [task]
    writes: [errors, ok]
  - id: bump
    type: CODE
    owner: code
    op: bump
    tool: bump
    reads: [round]
    writes: [round]
  - id: done
    type: TERMINAL
edges:
  - {from: check_it, to: done, guard: "ok == true"}
  - {from: check_it, to: bump, guard: "round < 3"}
  - {from: check_it, to: done, guard: "errors != \\"\\""}
  - {from: bump, to: check_it, modality: mandatory}
tools:
  check_it:
    sig: (task) -> (errors,ok)
    body: |
      def check_it(task):
          return "", True
  bump:
    sig: (round) -> round
    body: |
      def bump(round):
          return int(round or 0) + 1
""";

# A BRANCH on a dict carry read by key. Both guards used to lower to `True`, so
# the first arm always ran: given a topic, the skill still asked for one, sent
# that, and ended without searching (hackernews_topic_log v9, caught live).
glob DICT_GATE_IR: str = """---
name: dict_gate
description: Branch on a key of a code-produced dict.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
walker:
  name: DictGate
  carries:
    task: {type: str, role: input}
    ctx: {type: dict, produced_by: init}
    question: {type: str, produced_by: ask}
    result: {type: str, produced_by: work}
nodes:
  - id: init
    type: COMPUTE
    tool: init
    reads: [task]
    writes: [ctx]
  - id: gate
    type: BRANCH
    reads: [ctx]
  - id: ask
    type: COMPUTE
    tool: ask
    reads: []
    writes: [question]
  - id: work
    type: COMPUTE
    tool: work
    reads: [ctx]
    writes: [result]
  - id: done
    type: TERMINAL
edges:
  - {from: init, to: gate, modality: mandatory}
  - {from: gate, to: ask, guard: "ctx['has_topic'] == False", modality: conditional}
  - {from: gate, to: work, guard: "ctx['has_topic'] == True", modality: conditional}
  - {from: ask, to: done, modality: mandatory}
  - {from: work, to: done, modality: mandatory}
tools:
  init:
    sig: (task) -> ctx
    body: |
      def init(task):
          return {"has_topic": bool(str(task).strip())}
  ask:
    sig: () -> question
    body: |
      def ask():
          return "which topic?"
  work:
    sig: (ctx) -> result
    body: |
      def work(ctx):
          return "searched"
""";

test "a guard on a dict carry's key lowers to that key, not to True" {
    src = transpile_ir(DICT_GATE_IR, "dict_gate");
    assert "self.ctx['has_topic'] == False" in src, src;
    assert "self.ctx['has_topic'] == True" in src;
    assert "if True {" not in src;
    assert "elif True {" not in src;
}

test "guard paths take subscripts and .get() in every guard form" {
    cs = {"ctx": {"type": "dict"}, "n": {"type": "int"}, "rows": {"type": "list"}};
    assert _guard_expr('ctx["mode"] == "fast"', {}, cs, {}) == 'self.ctx["mode"] == "fast"';
    assert _guard_expr("ctx.get('n') > 2", {}, cs, {}) == "self.ctx.get('n') > 2";
    assert _guard_expr("rows[0] != ''", {}, cs, {}) == "self.rows[0] != ''";
    assert _guard_expr("not ctx['done']", {}, cs, {}) == "not self.ctx['done']";
    assert _guard_expr("ctx['done']", {}, cs, {}) == "self.ctx['done']";
    assert _guard_expr("n < ctx['limit']", {}, cs, {}) == "self.n < self.ctx['limit']";
    assert _guard_expr("ctx['kind'] in {a, b}", {}, cs, {}) == "self.ctx['kind'] in [\"a\", \"b\"]";
    # the shapes that already worked are unchanged
    assert _guard_expr("n < 3", {}, cs, {}) == "self.n < 3";
    assert _guard_expr("spec.size == 4", {}, cs, {}) == "self.spec.size == 4";
}

# A ROUTE guard the enum/equality shapes don't recognize used to fall through to
# a bare `True`, which is an ALWAYS-TAKEN branch: the repair edge lost its round
# budget (unbounded loop) and every edge behind it went unreachable. Numeric and
# string comparisons belong to _guard_expr, which has always handled them for
# non-ROUTE edges.
test "a ROUTE guard outside the enum shapes lowers to its real comparison" {
    src = transpile_ir(BUDGET_ROUTE_IR, "budgeted");
    assert "self.round < 3" in src;
    assert 'self.errors != ""' in src;
    assert "elif True {" not in src;
    assert "if True {" not in src;
}

# A guard's RHS can name a CARRY, not just a literal — it must compare against
# the carry's VALUE. The quoted-name fallback lowered `round < budget` to
# `self.round < "budget"`, an int<str TypeError at the first ROUTE (caught live:
# claude-api's `input_tokens_estimate > context_window` killed all 9 cells).
test "a ROUTE guard with a carry-name RHS compares values, not a quoted name" {
    ir = BUDGET_ROUTE_IR.replace('guard: "round < 3"', 'guard: "round < budget"')
                        .replace("round: {type: int, produced_by: bump}",
                                 "budget: {type: int, role: input}\n    round: {type: int, produced_by: bump}");
    src = transpile_ir(ir, "budgeted");
    assert "self.round < self.budget" in src;
    assert 'self.round < "budget"' not in src;
}

# ...but ONLY when the guard's subject is a real carry. A bare word naming
# nothing the walker holds is not lowerable: `self.more` reads a field that does
# not exist, so BOTH branches go dead and a loop that should spin falls straight
# through instead (runtime_budget's step-budget scenario is exactly this shape).
# Those keep the permissive default.
test "a ROUTE guard whose subject is no carry stays permissive" {
    ir = BUDGET_ROUTE_IR.replace('guard: "round < 3"', 'guard: "more"')
                        .replace('guard: "errors != \\"\\""', 'guard: "finished"');
    src = transpile_ir(ir, "budgeted");
    assert "self.more" not in src;
    assert "self.finished" not in src;
    assert "if True {" in src;
}

glob BUDGET_IR: str = """---
name: researcher
description: Look something up and summarize it.
---
agir_version: 0.1
standalone: true
shape: pipeline
types:
  Verdict:
    kind: enum
    members: [PASS, FAIL]
tools:
  lookup:
    sig: "(term: str) -> str"
    surface: SENSE
    doc: "Look a term up."
    body: |
      def lookup(term):
          return "def of " + term
walker:
  name: ResearchAgent
  carries:
    task: {type: str, role: input}
    summary: {type: str, produced_by: research}
    verdict: {type: Verdict, produced_by: judge}
    report: {type: str, produced_by: done}
nodes:
  - id: research
    type: GEN-RAW
    owner: model
    reads: [task]
    writes: [summary]
    traces_to: [r1]
    doc: "Research the task."
    autonomy: {tools: [lookup]}
  - id: judge
    type: GEN-ENUM
    owner: model
    reads: [summary]
    writes: [verdict]
    traces_to: [r2]
    doc: "Judge it."
  - id: done
    type: TERMINAL
edges:
  - {from: research, to: judge, modality: mandatory}
  - {from: judge, to: done, modality: mandatory}
""";


# An uncapped slot has no reason to stop. Measured on the compliance suite, slots
# ran to 30-70k characters and a weak model's graph stalled part-way; the nodes
# downstream never fired and the cell scored as non-compliance rather than as the
# stall it was. The budget comes from the slot's DECLARED output type.
test "each slot carries an output budget sized to its declared type" {
    src = transpile_ir(BUDGET_IR, "researcher");
    # enum: one member name can never need more.
    assert "def judge(summary: str) -> Verdict by llm(max_tokens=96);" in src;   # enum floor 96 (reasoning runtimes)
    # prose keeps the value measured sufficient on the suite, not a tidy one.
    assert "max_tokens=2500" in src;
    # no slot may go out uncapped
    assert "by llm;" not in src;
}

test "the budget merges with a slot's tools instead of replacing them" {
    # Regression: `tools` arrives as a complete "(tools=[...])", so appending a
    # second option group would emit `by llm(tools=[..])(max_tokens=..)`. The
    # corpus has no tool-bearing slot, so nothing else covers this path.
    src = transpile_ir(BUDGET_IR, "researcher");
    assert "def research(task: str) -> str by llm(tools=[lookup, *_skill_tools()], max_tokens=2500);" in src;
    # the bug this guards is two option groups on ONE slot line, not ")(" anywhere
    for ln in src.splitlines() {
        if "by llm(" in ln { assert ")(" not in ln, ln; }
    }
}

test "a fan-out worker is budgeted too" {
    # It runs unattended, N at a time, and nothing downstream reads it but the
    # join -- the slot most likely to ramble was the one with no cap.
    src = transpile_ir(MIXED_INPUT_IR, "mixed");
    assert "_worker(task: str) -> str by llm;" not in src;
}

test "SIGIL_SLOT_BUDGET=0 emits no cap at all" {
    # 0 is byllm's own "no cap" (filter_params drops it), so the off switch does
    # not need a second code path in the emitter.
    import os;
    os.environ["SIGIL_SLOT_BUDGET"] = "0";
    src = transpile_ir(BUDGET_IR, "researcher");
    del os.environ["SIGIL_SLOT_BUDGET"];
    # no SLOT declares a cap (the runtime's reasoning-token floor names max_tokens
    # in its own code, so the whole module is the wrong haystack)
    assert not [ln for ln in src.split("\n") if "by llm(" in ln and "max_tokens" in ln];
    assert "by llm(tools=[lookup, *_skill_tools()]);" in src;
}

test "SIGIL_SLOT_BUDGET=<n> overrides the prose budget only" {
    import os;
    os.environ["SIGIL_SLOT_BUDGET"] = "600";
    src = transpile_ir(BUDGET_IR, "researcher");
    del os.environ["SIGIL_SLOT_BUDGET"];
    assert "max_tokens=600" in src;
    # a type that bounds its own output is not raised or lowered by the override
    assert "max_tokens=96" in src;
}


# `report` is a jac keyword, and the walker's report field is the one `has` the
# emitter hardcodes rather than routing through _safe(). jac tolerated the bare
# name through 0.36 and rejects it in 0.37 (error[E0013]) — which broke every
# emitted artifact at once, invisibly, because the corpus type-checks clean on
# the pinned toolchain. Pin the escape so a toolchain bump cannot reintroduce it.
test "the emitted report field escapes its keyword name" {
    src = transpile_ir(MIXED_INPUT_IR, "mixed");
    assert "has `report: str" in src;
    # the bare declaration must be gone -- but only the DECLARATION. References
    # sit after a dot, where no escape is needed and none should appear.
    assert "    has report: str" not in src;
    assert "self.report" in src;
    assert "self.`report" not in src;
    assert "agent.`report" not in src;
}


# A caller-supplied carry must REACH the walker whatever its type. A non-`str`
# `role: input` used to be dropped from the spawn entirely, so the walker kept
# the type default and ran on [] / {} / 0 — and because empty-input checks pass
# vacuously, the artifact reported every check green having done nothing. It is
# bound through `_as_param`, which JSON-decodes the string the MCP inputSchema
# delivers and falls back to the SAME default the `has` declaration uses.
# Carries the walker produces for itself still stay out of the spawn.
test "spawn binding carries every caller input, typed, and skips produced ones" {
    src = transpile_ir(MIXED_INPUT_IR, "mixed");
    # The decoded value is wrapped in the DECLARED jac type: `_as_param` is
    # untyped python, so assigning it straight to a typed walker carry checks as
    # <Unknown> and the module fails to compile (error[E1053]). A skill could
    # reach FAITHFUL at the gate and still produce no artifact.
    # The fallback for an input that NAMES A FILE is the filename the task
    # mentions, never the sentence itself: `src_path` is a location, and binding
    # the whole prompt to it made a compiled artifact call open() on the prompt
    # ("[Errno 36] File name too long", offer-letter-generator/docx). `_inname`
    # applies here because this walker has exactly one such input; with two, the
    # caller must name them (see the sibling test).
    assert ("spawn MixedAgent(task=task, src_path=str(params.get('src_path', _inname(task))),"
            + " retries=int(_as_param(params.get('retries', ''), 0)))") in src;
    assert "src_path=str(params.get('src_path', task))" not in src;
    assert "retries=task" not in src;      # int input: the task text is not an int
    assert "retries=str(" not in src;      # nor a caller param bound as str
    assert "retries=bool(" not in src;     # the cast follows the declared type
    assert "seen=task" not in src;         # produced by peek_it, not by the caller
    assert "seen=str(" not in src;
    assert "seen=_as_param" not in src;
}


# `_body_lines` refuses to degrade an unparseable-but-plainly-Python body into a
# stub that returns its own source. The opener test must not mistake a
# STYLESHEET for Python: CSS at-rules all begin with "@", and so does a
# decorated Python function.
test "a CSS at-rule body is an asset, not unparseable Python" {
    for css in ["@tailwind base;\n.btn { color: red; }",
                "@media (min-width: 640px) {\n  .x { display: none }\n}",
                "@font-face { font-family: X; src: url(x.woff2); }"] {
        assert not _looks_python(css), css[:40];
        out = "\n".join(_body_lines(css, []));
        assert "raise SyntaxError" not in out, out;
        assert "non-Python tool body" in out, out;   # rides along as a string
    }
}

test "a decorated Python body that does not parse still fails loudly" {
    body = "@dataclass\nclass Row:\n    a: int =\n";
    assert not _py_ok(body);                          # genuinely unparseable
    assert _looks_python(body);                       # ...and genuinely Python
    out = "\n".join(_body_lines(body, []));
    assert "raise SyntaxError" in out, out;
}

# A verify-then-repair skill: a model proposes, code checks six ways, a gate folds
# the verdicts, and a GEN-EDIT repairs on failure. The shape any skill with a
# verification gate lowers to — and where three separate lowering faults met.
glob REPAIR_IR: str = """---
name: fixer
description: Propose names, verify them, repair on failure.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  run_checks:
    sig: "(answer) -> (c1,c2,c3,c4,c5,c6)"
    surface: SENSE
    doc: "Six independent verdicts."
    body: |
      def run_checks(answer):
          n = len(answer or [])
          return (n > 0, n > 1, n > 2, n > 3, n > 4, n > 5)
  gate_all:
    sig: "(c1,c2,c3,c4,c5,c6) -> all_ok"
    surface: SENSE
    doc: "True when every verdict holds."
    body: |
      def gate_all(c1, c2, c3, c4, c5, c6):
          return all([c1, c2, c3, c4, c5, c6])
walker:
  name: FixAgent
  carries:
    task:
      type: str
      role: input
    source:
      type: list[str]
      role: input
    answer:
      type: list[str]
      produced_by: propose
    c1: {type: bool, produced_by: checks}
    c2: {type: bool, produced_by: checks}
    c3: {type: bool, produced_by: checks}
    c4: {type: bool, produced_by: checks}
    c5: {type: bool, produced_by: checks}
    c6: {type: bool, produced_by: checks}
    all_ok:
      type: bool
      produced_by: gate
nodes:
  - id: propose
    type: GEN-FILL
    owner: model
    doc: "Propose one name per source item."
    reads: [source]
    writes: [answer]
  - id: checks
    type: CODE
    owner: code
    op: run_checks
    tool: run_checks
    reads: [answer]
    writes: [c1, c2, c3, c4, c5, c6]
  - id: gate
    type: ROUTE
    owner: code
    op: gate_all
    tool: gate_all
    reads: [c1, c2, c3, c4, c5, c6]
    writes: [all_ok]
  - id: fixit
    type: GEN-EDIT
    owner: model
    doc: "Repair the answer."
    reads: [answer, c1, c2, c3, c4, c5, c6]
    writes: [answer]
  - id: done
    type: TERMINAL
edges:
  - {from: propose, to: checks, modality: mandatory}
  - {from: checks, to: gate, modality: mandatory}
  - {from: gate, to: done, guard: "all_ok == true"}
  - {from: gate, to: fixit, guard: "all_ok == false"}
  - {from: fixit, to: checks, modality: mandatory}
""";

# Wired to read only the REJECTED attempt and the verdicts, a repair is blind: told
# THAT a check failed but never what the input was, it cannot know the answer, and a
# small model fills the gap by inventing. Give it the producer's inputs.
test "a repair slot inherits the reads of the node that produced its carry" {
    src = transpile_ir(REPAIR_IR, "fixer");
    assert "def fixit(source: list[str]" in src;
}

# The arity cap used to be a bare `[:6]` duplicated across seven sites. `fixit`
# declares SEVEN reads, so the tail was dropped with no diagnostic — and raising one
# copy emitted a slot whose call site passed fewer args than it declared.
test "a slot keeps every declared read, and its call site matches its arity" {
    src = transpile_ir(REPAIR_IR, "fixer");
    decl = src.split("def fixit(")[1].split(")")[0];
    # the first arg is a list carry, now wrapped `list(_cap_seq(self.source))`: split on the call itself
    call = [l for l in src.splitlines() if ("fixit(" in l) and ("def fixit" not in l)][0].split("fixit(", 1)[1].rsplit(");", 1)[0];
    # scope the check to the SIGNATURE — the walker also declares `has c6: bool`,
    # so searching the whole module would pass even with the read truncated away.
    assert "c6: bool" in decl;
    assert len(decl.split(",")) == len(call.split(","));
}

# byLLM leaks JSON structure into list elements ('' or '"},{"'). Downstream that is
# indistinguishable from a real item, so a count check fails and the repair "fixes"
# the blank by NAMING it instead of dropping it.
test "a list-returning slot's result is stripped of contentless elements" {
    src = transpile_ir(REPAIR_IR, "fixer");
    # cleaned at the source, after a JSON-text reply is parsed back into a list
    assert "_clean_strlist(_as_list_carry(propose(" in src;
}

# A code-owned verification step writing a bool verdict — the shape every "check
# that X holds" rule lowers to.
glob GATE_IR: str = """---
name: checker
description: Check a sentence is short enough.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  check_len:
    sig: "(sentence: str) -> bool"
    surface: SENSE
    doc: "True if the sentence is 25 words or fewer."
    body: |
      def check_len(sentence):
          return len((sentence or "").split()) <= 25
walker:
  name: CheckAgent
  carries:
    task:
      type: str
      role: input
    sentence:
      type: str
      role: input
    is_short:
      type: bool
      produced_by: check_it
nodes:
  - id: check_it
    type: SENSE
    owner: code
    op: check_len
    tool: check_len
    reads: [sentence]
    writes: [is_short]
  - id: done
    type: TERMINAL
edges:
  - {from: check_it, to: done, modality: mandatory}
""";

# The writing-plans shape: a GEN node writes an UNTYPED carry, and a tool consumes
# that carry as a dict. Declaring the slot `-> str` makes the tool's `.get()` fail
# on every model — the failure is in the contract, not the cognition.
glob CONSUMER_TYPE_IR: str = """---
name: header
description: Build a plan header.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  render_header:
    sig: "(header_fields) -> str"
    surface: SENSE
    doc: "Render the header from its fields."
    body: |
      def render_header(header_fields: dict) -> str:
          return header_fields.get("feature_name", "[none]")
walker:
  name: HeaderAgent
  carries:
    task:
      type: str
      role: input
    header_fields:
      type: any
      produced_by: fill_fields
    header_md:
      type: str
      produced_by: render_it
nodes:
  - id: fill_fields
    type: GEN-FILL
    owner: model
    reads: [task]
    writes: [header_fields]
    doc: "Fill in the header fields."
  - id: render_it
    type: SENSE
    owner: code
    op: render_header
    tool: render_header
    reads: [header_fields]
    writes: [header_md]
  - id: done
    type: TERMINAL
edges:
  - {from: fill_fields, to: render_it, modality: mandatory}
  - {from: render_it, to: done, modality: mandatory}
""";

test "an untyped carry takes its type from the tool that consumes it" {
    src = transpile_ir(CONSUMER_TYPE_IR, "header_consumer");
    # the slot must produce what the consumer reads, parameterized so byLLM can
    # schematize it (a bare `dict` raises "Untyped dict is not supported").
    assert "def fill_fields(task: str) -> dict[str, str] by llm(max_tokens=" in src;
    assert "-> str by llm(" not in src;
}

test "a bare dict/list slot return is widened so byLLM can schematize it" {
    ir = CONSUMER_TYPE_IR.replace("      type: any\n      produced_by: fill_fields",
                                  "      type: dict\n      produced_by: fill_fields");
    src = transpile_ir(ir, "header_bare_dict");
    assert "-> dict[str, str] by llm(max_tokens=" in src;
    assert "-> dict by llm(" not in src;
}

# A tool LIFT authored as a standalone stdin-script: a def plus a __main__ harness.
# Inlined into the ejected module (itself __main__), the guard fires and reads empty
# stdin — a JSONDecodeError before the real work. It must be stripped, and the def
# delegated to.
glob MAIN_GUARD_IR: str = """---
name: saver
description: Save content to a path.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  save_file:
    sig: "(content, path) -> str"
    surface: ACT·artifact
    doc: "Write content to path."
    body: |
      import sys, json, os
      def tool(content: str, path: str) -> str:
          os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
          with open(path, "w") as f:
              f.write(content)
          return path
      if __name__ == "__main__":
          data = json.load(sys.stdin)
          print(tool(data["content"], data["path"]))
walker:
  name: SaveAgent
  carries:
    task:
      type: str
      role: input
    content:
      type: str
      role: input
    saved:
      type: str
      produced_by: save_it
nodes:
  - id: save_it
    type: ACT
    owner: code
    op: save_file
    tool: save_file
    reads: [content]
    writes: [saved]
  - id: done
    type: TERMINAL
edges:
  - {from: save_it, to: done, modality: mandatory}
""";

test "an inlined tool body's __main__ stdin harness is stripped, not run" {
    src = transpile_ir(MAIN_GUARD_IR, "saver_main");
    assert 'if __name__ == "__main__":' not in src;   # the harness never rides in
    assert "json.load(sys.stdin)" not in src;          # …so it can't fire on empty stdin
    assert "def tool(content: str, path: str) -> str:" in src;   # the real def stays
    assert "return tool(content=content, path=path)" in src;   # …and is delegated to
}

test "every tool is emitted as a traced wrapper around its impl" {
    src = transpile_ir(DEF_BODY_IR, "shout_traced");
    assert "def _upcase__impl(text=None):" in src;              # body lives in the impl
    assert "def _upcase(text=None):" in src;                    # callers hit the wrapper
    # the call converts at the tool boundary on the way in and out (ais-spec §7.7)
    assert '_tui_tool("upcase", [("text", text)], lambda: _sigil_abi_out(_upcase__impl(_sigil_abi_in(text))))' in src;
}

glob GEN_IR: str = """---
name: noter
description: Write a note.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
walker:
  name: NoteAgent
  carries:
    task:
      type: str
      role: input
    note:
      type: str
      produced_by: draft
nodes:
  - id: draft
    type: GEN-RAW
    owner: model
    reads: [task]
    writes: [note]
    doc: "Write the note the task asks for."
  - id: done
    type: TERMINAL
edges:
  - {from: draft, to: done, modality: mandatory}
""";

test "a by-llm slot is bracketed so its inputs and output are visible" {
    src = transpile_ir(GEN_IR, "noter_traced");
    assert '_tui_llm_in("draft", [("task", self.task)]);' in src;
    assert "_tui_llm_out(self.note);" in src;
}

test "a bool verdict is assigned to its carry, not discarded" {
    src = transpile_ir(GATE_IR, "checker");
    assert "self.is_short = bool(_unwrap(_check_len(self.sentence), \"is_short\", 0, True));" in src;
    assert "carry keeps default" not in src;
}

test "the delegating call forwards params by name and leaves a defaulted extra to its default" {
    ir = DEF_BODY_IR.replace(
        "      def upcase(text):\n          return (text or \"\").upper()",
        "      def upcase(text, style=None):\n          return (text or \"\").upper()"
    );
    src = transpile_ir(ir, "shout_extra");
    # `text` is a wrapper param, `style` is not — it must not be invented.
    assert "    return upcase(text=text)" in src;
}

test "a defaulted inner param the sig omits keeps its default, a required one gets None" {
    # weighted-gdp-calc (jac arm): sig `(xlsx_file)`, body `def recalc_workbook(xlsx_file,
    # timeout=30)` was called as (xlsx_file, None) -> `timeout None soffice` exit 125 in
    # 0.1s, reported as "macro not configured", and the fix loop spun for 15 minutes
    ir = DEF_BODY_IR.replace(
        "      def upcase(text):\n          return (text or \"\").upper()",
        "      def upcase(text, timeout=30, *, mode=\"x\", need):\n          return (text or \"\").upper() * int(timeout)"
    );
    src = transpile_ir(ir, "shout_default");
    assert "    return upcase(text=text, need=None)" in src, [l for l in src.split("\n") if "return upcase(" in l];
    assert "timeout=None" not in src and "mode=None" not in src;
}

test "a body with helper defs delegates to `run`, not to nothing" {
    # LIFT's multi-def convention: helpers above, entry def named `run`. Bailing
    # on nfn != 1 left the wrapper defining functions and returning None.
    ir = DEF_BODY_IR.replace(
        "      def upcase(text):\n          return (text or \"\").upper()",
        "      def clean(s):\n          return (s or \"\").strip()\n\n      def run(text):\n          return clean(text).upper()"
    );
    src = transpile_ir(ir, "shout_helpers");
    assert "    return run(text=text)" in src;        # the entry def is CALLED
    assert "\n    return clean(" not in src;          # …not the helper (line-anchored:
                                                      # the body's own `return clean(...)`
                                                      # sits deeper inside `def run`)
}

# A verification tool that reports two carries at once — `-> (report, ok)`. The
# old lowering stuffed the stringified whole return into writes[0] and left every
# later write at its default: the verdict never landed, so no guard downstream
# could ever see a failed check.
glob MULTI_WRITE_IR: str = """---
name: checker2
description: Check a sentence and report.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  verify_all:
    sig: "(sentence: str) -> (verdict_report, ok)"
    surface: SENSE
    doc: "Report on the sentence; ok iff it passes."
    body: |
      def run(sentence):
          ok = len((sentence or "").split()) <= 25
          return {"verdict_report": "words ok" if ok else "too long", "ok": ok}
walker:
  name: Check2Agent
  carries:
    task:
      type: str
      role: input
    sentence:
      type: str
      role: input
    verdict_report:
      type: str
      produced_by: check_it
    ok:
      type: bool
      produced_by: check_it
nodes:
  - id: check_it
    type: SENSE
    owner: code
    op: verify_all
    tool: verify_all
    reads: [sentence]
    writes: [verdict_report, ok]
  - id: done
    type: TERMINAL
edges:
  - {from: check_it, to: done, modality: mandatory}
""";

test "a multi-write tool is destructured into EVERY carry it writes" {
    src = transpile_ir(MULTI_WRITE_IR, "checker2");
    assert "_rw = _verify_all(self.sentence);" in src;
    assert "self.verdict_report = str(_unwrap(_rw, \"verdict_report\", 0, False));" in src;
    assert "self.ok = bool(_unwrap(_rw, \"ok\", 1, False));" in src;
}

# A code ROUTE branching on a bool verdict — guards authored `ok == true` /
# `ok == false`. Quoting the RHS compared a bool carry to the string "true":
# both branches dead, the walker stalled at the route with no deliverable.
glob BOOL_ROUTE_IR: str = """---
name: gatekeeper
description: Pass or fix based on a check.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  check_len:
    sig: "(sentence: str) -> bool"
    surface: SENSE
    doc: "True if the sentence is 25 words or fewer."
    body: |
      def run(sentence):
          return len((sentence or "").split()) <= 25
walker:
  name: GateAgent
  carries:
    task:
      type: str
      role: input
    sentence:
      type: str
      role: input
    ok:
      type: bool
      produced_by: check_it
    fixed:
      type: str
      produced_by: fix_it
nodes:
  - id: check_it
    type: SENSE
    owner: code
    op: check_len
    tool: check_len
    reads: [sentence]
    writes: [ok]
  - id: route_it
    type: ROUTE
    owner: code
    reads: [ok]
  - id: fix_it
    type: GEN-EDIT
    owner: model
    reads: [sentence]
    writes: [fixed]
  - id: done
    type: TERMINAL
edges:
  - {from: check_it, to: route_it, modality: mandatory}
  - {from: route_it, to: done, modality: discretionary, guard: "ok == true"}
  - {from: route_it, to: fix_it, modality: discretionary, guard: "ok == false"}
  - {from: fix_it, to: done, modality: mandatory}
""";

test "a bool-carry guard lowers to its truthy form, never a string compare" {
    src = transpile_ir(BOOL_ROUTE_IR, "gatekeeper");
    assert "if self.ok { visit" in src;
    assert "elif not self.ok { visit" in src;
    assert '== "true"' not in src;                    # the dead-stall shape
}

# A param-less tool whose IR carries a FIXED command — the whole invocation is in
# the command string, there are no params to thread. Truncating to the executable
# ran `git` bare (usage text, exit 1) and the graph chewed on the error output.
glob FIXED_CMD_IR: str = """---
name: logger
description: Read recent git history.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  git_log_10:
    sig: "() -> text"
    surface: SENSE
    doc: "The last ten commits, one line each."
    command: git log --oneline -10
walker:
  name: LogAgent
  carries:
    task:
      type: str
      role: input
    log_text:
      type: str
      produced_by: read_log
nodes:
  - id: read_log
    type: SENSE
    owner: code
    op: git_log_10
    tool: git_log_10
    reads: []
    writes: [log_text]
  - id: done
    type: TERMINAL
edges:
  - {from: read_log, to: done, modality: mandatory}
""";

test "a fixed command keeps every token, not just the executable" {
    src = transpile_ir(FIXED_CMD_IR, "logger");
    assert '_run_cmd(["git", "log", "--oneline", "-10"], [])' in src;
    assert '_run_cmd(["git"], [])' not in src;        # the bare-binary bug
}

# --- mapping sections written as sequences ----------------------------------
# The contract asks for `tools: {upcase: {...}}`, but YAML makes a sequence of
# dicts just as natural and the authoring model reaches for it. It used to die in
# `_items` with `list indices must be integers or slices, not dict` — a TypeError
# naming no section, so the repair pass re-authored the same shape three times.

glob TOOLS_AS_SEQ_IR: str = DEF_BODY_IR.replace(
    "tools:\n  upcase:\n",
    "tools:\n  - name: upcase\n"
);

glob TOOLS_AS_NESTED_SEQ_IR: str = DEF_BODY_IR.replace(
    "tools:\n  upcase:\n    sig:",
    "tools:\n  - upcase:\n      sig:"
).replace(
    "    surface: SENSE\n    doc: \"Uppercase the text.\"\n    body: |\n      def upcase(text):\n          return (text or \"\").upper()",
    "      surface: SENSE\n      doc: \"Uppercase the text.\"\n      body: |\n        def upcase(text):\n            return (text or \"\").upper()"
);

glob CARRIES_AS_SEQ_IR: str = DEF_BODY_IR.replace(
    "  carries:\n    task:\n      type: str\n      role: input\n    loud:\n      type: str\n      produced_by: shout_it",
    "  carries:\n    - name: task\n      type: str\n      role: input\n    - name: loud\n      type: str\n      produced_by: shout_it"
);

test "tools written as a sequence of named dicts lower like the mapping form" {
    assert TOOLS_AS_SEQ_IR != DEF_BODY_IR, "fixture did not substitute";
    seq = transpile_ir(TOOLS_AS_SEQ_IR, "shout_seq");
    ref = transpile_ir(DEF_BODY_IR, "shout_seq");
    assert seq == ref, "sequence form lowered differently than the mapping form";
}

test "tools written as a sequence of single-entry mappings also lower" {
    assert TOOLS_AS_NESTED_SEQ_IR != DEF_BODY_IR, "fixture did not substitute";
    src = transpile_ir(TOOLS_AS_NESTED_SEQ_IR, "shout_nested");
    assert "def _upcase(text=None):" in src, src[:400];
    assert "def upcase(text):" in src, src[:400];      # the body still rides along
}

test "walker carries written as a sequence lower like the mapping form" {
    assert CARRIES_AS_SEQ_IR != DEF_BODY_IR, "fixture did not substitute";
    seq = transpile_ir(CARRIES_AS_SEQ_IR, "shout_car");
    ref = transpile_ir(DEF_BODY_IR, "shout_car");
    assert seq == ref, "sequence carries lowered differently than the mapping form";
}

test "a nameless entry in a sequence section says what to fix, not 'list indices'" {
    bad = DEF_BODY_IR.replace("tools:\n  upcase:\n", "tools:\n  - notaname: upcase\n");
    assert bad != DEF_BODY_IR, "fixture did not substitute";
    msg = "";
    try { transpile_ir(bad, "shout_bad"); }
    except Exception as e { msg = str(e); }
    assert "list indices" not in msg, msg;
    assert "no name" in msg, msg;
    assert "notaname" in msg, msg;          # names the offending entry's keys
}

test "a bare string in a sequence section becomes a name with an empty spec" {
    assert _items(["alpha", "beta"]) == [["alpha", {}], ["beta", {}]];
    # the mapping form is untouched
    assert _items({"a": 1, "b": 2}) == [["a", 1], ["b", 2]];
    assert _items(None) == [];
}

# --- the common tool library ------------------------------------------------
# A code-owned node lowers through a tool, and a tool needs a body. Without a
# standard library the author had to hand-write Python for `read this file`, and
# when it didn't the node lowered to a marker comment and the gate killed the
# compile. Binding by name now supplies the body.

glob TOOLIB_IR: str = """---
name: reader
description: Read a file and report it.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  read_file:
    surface: SENSE
    serves: [load]
walker:
  name: ReaderAgent
  carries:
    task:
      type: str
      role: input
    body:
      type: str
      produced_by: load
nodes:
  - id: load
    type: SENSE
    owner: code
    op: read_file
    reads: [task]
    writes: [body]
  - id: done
    type: TERMINAL
edges:
  - {from: load, to: done, modality: mandatory}
""";

test "a tool named after a builtin gets the library's body, no author Python" {
    src = transpile_ir(TOOLIB_IR, "reader");
    assert "def _read_file(" in src, src[:400];
    # the library's implementation rode in, not a marker comment or a stub
    assert "no such file" in src, "the builtin body was not inlined";
    assert "os.path.expanduser" in src;
    assert ("_live_tool(" + chr(34) + "read_file" + chr(34)) not in src, "fell through to the live-tool rung instead";
}

test "the library's canonical sig wins, so body and wrapper always agree" {
    # the author wrote no sig at all here; a mismatched one must not strand the
    # body's parameter names either
    q2 = chr(34);
    bad = TOOLIB_IR.replace("  read_file:" + chr(10) + "    surface: SENSE",
                            "  read_file:" + chr(10) + "    sig: " + q2 + "(wrong_name: str) -> str" + q2
                            + chr(10) + "    surface: SENSE");
    src = transpile_ir(bad, "reader2");
    assert "def _read_file(path=None):" in src, src[:400];
    assert "wrong_name" not in src, "the author's sig overrode the builtin's body params";
}

test "an author-written body still wins over the library" {
    q = chr(34);
    mine = TOOLIB_IR.replace("  read_file:" + chr(10) + "    surface: SENSE",
                            "  read_file:" + chr(10) + "    surface: SENSE" + chr(10)
                            + "    body: |" + chr(10) + "      return " + q + "MY OWN BODY" + q);
    src = transpile_ir(mine, "reader3");
    assert "MY OWN BODY" in src;
    assert "no such file" not in src, "the library overrode an explicit body";
}

test "the catalogue names every builtin, with its surface" {
    cat = builtin_catalogue();
    for n in builtin_names() { assert n in cat, n + " missing from the catalogue"; }
    assert "read_file" in cat and "run_command" in cat and "grep" in cat;
    assert "EXACT name" in cat, "must tell the author how to bind one";
    assert builtin("read_file") is not None;
    assert builtin("not_a_builtin") is None;
}

test "every builtin body is self-contained: no sigil import at run time" {
    # the whole point of inlining. `import sigil_mcp` in the live-tool path has
    # always raised ModuleNotFoundError in the run subprocess; a library that had
    # to be imported would reproduce exactly that bug.
    for n in builtin_names() {
        b = str(dict(builtin(n))["body"]);
        assert "import sigil" not in b, n + " imports sigil at run time";
        assert "from src" not in b, n + " imports the repo at run time";
        assert "return" in b, n + " never returns anything";
    }
}

# ---------------------------------------------------------------------------
# TERMINAL report — the fallback must serialize the DELIVERABLE, not plumbing.
# prod[:5] took the first five produced carries in carry-table (= pipeline)
# order, so a long pipeline reported its setup and never its answer (caught
# live: hackernews' n_done emitted ledger_path/seen_ids while self.summary sat
# unread one field away; the grounded eval scored that report 15/100).
# ---------------------------------------------------------------------------
glob PIPE_REPORT_IR: str = """---
name: digest-pipeline
description: Fetch, refine, deliver a digest.
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
tools:
  emit_ledger_path:
    sig: "() -> str"
    surface: SENSE
    doc: "Where the ledger lives."
    body: |
      def emit_ledger_path():
          return "ledger.json"
  fetch_raw:
    sig: "(ledger_path: str) -> str"
    surface: SENSE
    doc: "Fetch raw items."
    body: |
      def fetch_raw(ledger_path):
          return "raw:" + (ledger_path or "")
  build_digest:
    sig: "(raw: str) -> str"
    surface: ACT
    doc: "Fold raw items into the digest."
    body: |
      def build_digest(raw):
          return "digest of " + (raw or "")
walker:
  name: DigestPipeline
  carries:
    task:
      type: str
      role: input
    ledger_path:
      type: str
      produced_by: prep
    raw:
      type: str
      produced_by: fetch
    digest_out:
      type: str
      produced_by: refine
nodes:
  - id: prep
    type: SENSE
    owner: code
    op: emit_ledger_path
    tool: emit_ledger_path
    reads: []
    writes: [ledger_path]
  - id: fetch
    type: SENSE
    owner: code
    op: fetch_raw
    tool: fetch_raw
    reads: [ledger_path]
    writes: [raw]
  - id: refine
    type: ACT
    owner: code
    op: build_digest
    tool: build_digest
    reads: [raw]
    writes: [digest_out]
  - id: done
    type: TERMINAL
edges:
  - {from: prep, to: fetch, modality: mandatory}
  - {from: fetch, to: refine, modality: mandatory}
  - {from: refine, to: done, modality: mandatory}
""";

test "the TERMINAL report leads with the sink carry, not pipeline plumbing" {
    src = transpile_ir(PIPE_REPORT_IR, "digester");
    # digest_out is produced and read by no node — the deliverable
    assert 'f"DigestPipeline | digest_out={str(self.digest_out)[:300]}"' in src, src[-1500:];
    # consumed plumbing must NOT ride the report
    assert "ledger_path={str(self.ledger_path)" not in src;
    assert "raw={str(self.raw)" not in src;
}

test "with no sinks the report runs latest-produced first, never head-truncated" {
    # every produced carry re-read somewhere -> fall back to ALL produced,
    # ordered by producer position, terminal answer first
    ir = PIPE_REPORT_IR.replace("reads: [raw]", "reads: [raw, digest_out]");
    src = transpile_ir(ir, "digester2");
    assert 'digest_out={str(self.digest_out)[:300]} | raw={str(self.raw)[:300]} | ledger_path=' in src, src[-1500:];
}

test "a carry named summary is a recognized deliverable" {
    ir = PIPE_REPORT_IR.replace("digest_out", "summary");
    src = transpile_ir(ir, "digester3");
    assert 'summary={_artifact_text(self.summary, 1200)}' in src, src[-1500:];
}

# A plain-scalar value that itself contains a colon — a lifted digest/format line
# like `doc: Title : <title>` — used to raise ScannerError ("mapping values are
# not allowed here") straight out of yaml.safe_load, crashing the whole compile
# to an empty module. _load_ir now quotes-and-retries on failure.
glob COLON_IR: str = """name: hn-demo
walker:
  carries:
    stories: { type: list }
knowledge:
  - id: k1
    doc: Title : <title>
  - id: k2
    doc: Score : <score> points | Comments: <descendants>
""";

test "a colon-bearing plain scalar parses instead of crashing the compile" {
    ir = _load_ir(COLON_IR);
    kn = ir.get("knowledge");
    assert isinstance(kn, list) and len(kn) == 2, str(ir);
    # the colon-bearing values survive verbatim, just parsed as strings now
    assert str(kn[0]["doc"]) == "Title : <title>", str(kn[0]);
    assert str(kn[1]["doc"]) == "Score : <score> points | Comments: <descendants>", str(kn[1]);
}

test "the quote-and-retry never reshapes already-valid IR" {
    # a URL value (colon NOT followed by space) and a block scalar full of colons
    # both parse on the first pass, so the repair must leave them exactly as-is
    ir = _load_ir("""name: ok
tools:
  fetch: { url: http://example.com/x }
knowledge:
  - id: k1
    doc: |
      Title : <title>
      Why : because
""");
    assert str(_dict(ir.get("tools")).get("fetch").get("url")) == "http://example.com/x", str(ir);
    assert "Title : <title>" in str(ir.get("knowledge")[0]["doc"]), str(ir);
}

test "an unrepairable IR still degrades to an empty dict, never raises" {
    # `_load_ir` is called bare (no try) inside _transpile — a genuinely broken
    # doc must yield {} (an empty module), not an exception that unwinds compile
    ir = _load_ir("name: x\n  : : : \n\t\tbad: [unclosed");
    assert isinstance(ir, dict), str(type(ir));
}

test "two file inputs are never both filled from one prose filename" {
    # the wrong-input hazard the single-input fallback avoids: a template AND its
    # data file cannot both be `_inname(task)` — that hands the same path to both
    # and the artifact opens the JSON as its template. With two locations declared
    # the caller names them (flags / MCP schema properties); an unnamed call fails
    # loudly on an empty path instead of silently succeeding on the wrong file.
    ir = str(yaml.safe_dump({
        "types": {},
        "walker": {"name": "TwoIn", "carries": {
            "task": {"type": "str", "role": "input"},
            "template_file": {"type": "str", "role": "input"},
            "data_file": {"type": "str", "role": "input"}}},
        "tools": {"load_it": {"sig": "(template_file, data_file) -> dict", "surface": "SENSE",
                              "serves": ["load"],
                              "body": "def load_it(template_file: str, data_file: str) -> dict:\n    return {}\n"}},
        "nodes": [{"id": "load", "type": "SENSE", "owner": "code", "tool": "load_it",
                   "reads": ["task", "template_file", "data_file"], "writes": ["loaded"]}],
        "edges": []
    }, sort_keys=False));
    src = transpile_ir(ir, "twoin");
    assert "template_file=str(params.get('template_file', ''))" in src;
    assert "data_file=str(params.get('data_file', ''))" in src;
    # the BINDING form only — `_note_input_path(_inname(task))` is bookkeeping, not a bind
    assert "_inname(task)))" not in src;
    assert "params.get('template_file', _inname(task))" not in src;
    # both are still advertised to the caller
    assert "'template_file'" in src and "'data_file'" in src;
}

test "a write tool's destination never binds to the source it is reading" {
    # live fault (offer-letter/docx): once file inputs became declared carries, the
    # role rung handed `path` — the DESTINATION — the first pathish read it found,
    # which was the template being filled. The artifact then overwrote its own input
    # and produced no deliverable: 0/4 while the tool reported success. A destination
    # may not reuse a carry a source param of the same call already took, nor a
    # declared input when the call writes.
    ir = str(yaml.safe_dump({
        "types": {},
        "walker": {"name": "Filler", "carries": {
            "task": {"type": "str", "role": "input"},
            "template_file": {"type": "path", "role": "input"},
            "fill_data": {"type": "dict", "produced_by": "plan"},
            "out_file": {"type": "str", "produced_by": "fill"}}},
        "tools": {"fill_template": {"sig": "(template_file, fill_data, path) -> str",
                                    "surface": "ACT·artifact", "serves": ["fill"],
                                    "body": "def fill_template(template_file: str, fill_data: dict, path: str) -> str:\n    return path\n"}},
        "nodes": [{"id": "fill", "type": "ACT", "owner": "code", "tool": "fill_template",
                   "reads": ["template_file", "fill_data"], "writes": ["out_file"]}],
        "edges": []
    }, sort_keys=False));
    src = transpile_ir(ir, "filler");
    # The property under test is that the DESTINATION never reuses the SOURCE.
    # Both params are now pathish (is_path_param matches `*_file` by shape, which
    # is what lets `input_media`/`image_paths` mint a surface at all), so the
    # source carries a read-side fallback — caller-supplied still wins, and it can
    # never resolve to the deliverable's name.
    assert "_fill_template((self.template_file or _inname(self.task)), self.fill_data," in src;
    # the destination takes the task's filename, never the template
    assert "self.template_file or _outname" not in src;
    assert "_outname(self.task" in src;
}

test "a sys.executable subprocess is rewritten to the in-process runner" {
    # Under jac, sys.executable IS the jac binary, and its child cannot see the
    # artifact-local .jac/pydeps the preflight installed into (jac ignores
    # PYTHONPATH). court-form-filling failed 12/12 calls with No module named
    # 'pypdf' while pypdf was in the manifest and importable in the parent.
    body = "import subprocess, sys, os\n"
           + "proc = subprocess.run([sys.executable, script, pdf_path, out_pdf],\n"
           + "                      capture_output=True, text=True)\n"
           + "return proc.stdout if proc.returncode == 0 else proc.stderr";
    got = _rewrite_exec_subprocess(body);
    assert "_sigil_run_py([sys.executable, script, pdf_path, out_pdf]" in got, got;
    assert "subprocess.run(" not in got, got;
    # everything else survives verbatim: kwargs, the result surface, the return
    assert "capture_output=True, text=True" in got, got;
    assert "proc.returncode" in got and "proc.stdout" in got, got;
    import ast;
    ast.parse(got);

    # an aliased import is the same call
    aliased = "import subprocess as _sp, sys as _sys\nr = _sp.run([_sys.executable, s])";
    assert "_sigil_run_py([_sys.executable, s])" in _rewrite_exec_subprocess(aliased);

    # a real binary is a real subprocess and is NOT rewritten
    binary = "import subprocess\nsubprocess.run([\"pdftotext\", p], capture_output=True)";
    assert _rewrite_exec_subprocess(binary) == binary;
}

test "every model slot that produces text is unfenced, not only GEN-RAW" {
    # A GEN-EDIT slot returning a corrected script had its ```python line kept,
    # written to disk and executed: xlsx failed 16 of 18 calls with
    # "invalid syntax (<unknown>, line 1)".
    ir = """
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
walker:
  name: A
  carries:
    task:      { type: str, role: input }
    draft:     { type: str, produced_by: n_raw }
    fixed:     { type: str, produced_by: n_edit }
    filled:    { type: str, produced_by: n_fill }
nodes:
  - id: n_raw
    type: GEN-RAW
    owner: model
    reads: [task]
    writes: [draft]
    doc: "Draft the script."
  - id: n_edit
    type: GEN-EDIT
    owner: model
    reads: [draft]
    writes: [fixed]
    doc: "Fix the script."
  - id: n_fill
    type: GEN-FILL
    owner: model
    reads: [fixed]
    writes: [filled]
    doc: "Fill the script."
  - id: done
    type: TERMINAL
edges:
  - {from: n_raw,  to: n_edit, modality: mandatory}
  - {from: n_edit, to: n_fill, modality: mandatory}
  - {from: n_fill, to: done,   modality: mandatory}
""";
    src = transpile_ir(ir, "fencetest");
    for c in ["self.draft = str(_strip_fences(", "self.fixed = str(_strip_fences(",
              "self.filled = str(_strip_fences("] {
        assert c in src, "unfenced assignment missing: " + c;
    }
}

test "the in-process runner is emitted as a fenced python block" {
    # Emitted bare, `class _SigilProc:` is parsed as Jac and the whole module
    # fails jac check with "Expected '-->', got 'NAME'" — the artifact never
    # builds. Nothing tested the EMITTED module, only the helper text.
    ir = """
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
walker:
  name: A
  carries:
    task: { type: str, role: input }
    r:    { type: str, produced_by: n }
nodes:
  - id: n
    type: ACT
    owner: code
    reads: [task]
    writes: [r]
    tool: t
  - id: done
    type: TERMINAL
edges:
  - {from: n, to: done, modality: mandatory}
tools:
  t:
    sig: (task) -> str
    body: |
      def t(task: str) -> str:
          import subprocess, sys
          return subprocess.run([sys.executable, "s.py", task]).returncode
""";
    src = transpile_ir(ir, "runpytest");
    assert "_sigil_run_py([sys.executable" in src, "the tool call was not rewritten";
    assert "def _sigil_run_py(" in src, "the runner was not emitted";
    # no inline-python fence may survive lowering: jac >= 0.40 reads one as Jac
    # (pyembed.embed_py_blocks turns every block into an embedded source)
    assert "::py::" not in [ln.strip() for ln in src.splitlines()], "an inline ::py:: fence survived lowering";
}

# A record-shaped slot typed list[str] hands each record back as a JSON-object
# string; consumers .get() from it. hackernews_topic_log's verify_metadata died
# with "'str' object has no attribute 'get'" on exactly that.
test "_record_items turns JSON-object strings back into records, and nothing else" {
    import os;
    import re;
    import json;
    asset = "";
    with open(os.path.join(os.path.dirname(__file__), "assets", "osp_runtime.py.txt")) as f {
        asset = str(f.read());
    }
    m = re.search(r"def _record_items\(.*?(?=\ndef )", asset, re.S);
    assert m, "_record_items must ship in the runtime asset";
    flags: dict[str, any] = {"on": True};
    ns: dict[str, any] = {"_json": json, "_sigil_on": lambda (name: str) -> bool { return bool(flags["on"]); }};
    exec(str(m.group(0)), ns);
    fn = ns["_record_items"];
    got = fn(['{"hn_id": "1", "established": true}', "plain text", '```json\n{"hn_id": "2"}\n```', "{not json}"]);
    assert got[0] == {"hn_id": "1", "established": True};
    assert got[1] == "plain text";
    assert got[2] == {"hn_id": "2"};
    assert got[3] == "{not json}";
    assert fn("not a list") == "not a list";
    flags["on"] = False;
    assert fn(['{"a": 1}']) == ['{"a": 1}'];          # SIGIL_RECORD_ITEMS=0
    # and the lowering wraps every list slot with it
}
