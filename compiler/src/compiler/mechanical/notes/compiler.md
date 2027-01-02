# compiler

## GEN_TYPES

The instructions that lower to a `by llm()` slot: the four semantic opcodes, and
DELEGATE, which is the same slot with a tool surface (paper Table 3).

## GUARD_SENTINELS

guard values that mean "unconditional" — never lower as a literal condition

## GUARD_PATH

The left side of a guard: a carry, then any mix of `.field`, `['key']` /
`["key"]` / `[0]` and `.get('key')`. A dict carry is read by key in the IR as
often as an obj carry by field, and a guard on `ctx['has_topic']` that the
lowerer could not parse became `True` — on BOTH arms of the route, so every
run took the first one (caught live: a topic logger that always asked for its
topic, given one, and never searched).

## SLOT_ARITY_CAP

Max carries handed to a by-llm slot. ONE constant on purpose: the slot's
declared arity and every call site that invokes it must agree, and when this
was duplicated as a bare `[:6]` in seven places, raising one emitted an
8-param slot called with 6 arguments. It also has to be generous enough not
to silently drop declared reads — a verification-gate repair reads the
attempt plus one verdict per check and blows straight past six.

## PROSE_BUDGET

Per-slot output budget. An uncapped slot has no reason to stop: measured on the
compliance suite, slots ran to 30-70k characters and a weak model's graph
stalled part-way through -- the nodes downstream never fired at all, and the
cell scored as non-compliance rather than as the stall it was. Capping the
slots took those cells to 100. The budget is derived from the slot's DECLARED
output type, which is the mechanical form of "answer only this".

TRUNCATION IS THE COST, and it is worth stating plainly: byllm surfaces
`finish_reason == "length"` as an error only for TOOL CALLS (it retries them);
a truncated plain-text answer comes back as ordinary content. So a budget that
is too small silently shortens a deliverable. Hence two rules here:
- types that BOUND their own output (enum, bool, int, float) get tight caps
they cannot legitimately exceed -- pure protection, no truncation risk;
- prose gets PROSE_BUDGET, the value measured sufficient on the suite, not a
value chosen to be tidy. Raise it before suspecting the model.

## BUDGET_BY_KIND

Scalars/enums used to get 8/16/32 tokens. A reasoning runtime (glm-5.2) spends
its first tokens thinking and the budget was gone before the answer: 17 typed-
output failures across the glm arm (8 float, 3 bool, 3 dict, 2 int, 1 list).
Measured: bool/int/float/list all answer at 64; 96 leaves headroom and costs
nothing on a non-reasoning model (it stops at the value anyway).

one member name (+ a reasoning model's preamble)

a filled schema

## _user_slot_budget

SIGIL_SLOT_BUDGET=<n> is a cap the user chose. run() hands it to the runtime's
_sigil_note_caps, so the reasoning-token floor (_think_kwargs) stops at it instead
of raising the user's own cap to SIGIL_REASONING_MIN_TOKENS.

## _slot_budget

0 means "no cap" to byllm's filter_params, and is how the operator turns
the whole feature off without the emitter growing a second code path.

a dict return is a filled schema, the same shape of answer as an object --
bounded by its keys, not open prose.

prose (str, or anything that fell back to it)

## _FALLBACKS

Embodiment-ladder rung-3 fallbacks recorded during a transpile: tools with no
runnable body that were lowered to the scoped GENERATE author-run envelope instead
of a silent `pass`. Reset per _transpile; reported by _main (loud, not silent).

## _INTERMEDIATES

Carries written by one node and READ by another: scratch files on the way to
the deliverable, never the deliverable itself. Reset per transpile, like
_FALLBACKS, and consulted by _bind_args before it mines a name out of the task.

## BIND

binding convention: agent.ir tool-body bare-names -> OpArgs accessors (pdf §tools)

## _list

---------------------------------------------------------------------------
coercion + string helpers — keep everything `any` to dodge dict/list generics
---------------------------------------------------------------------------

## _aslist

normalize a value (None | str | list) to a list[str]

## _NAME_KEYS

Every mapping section of an AG-IR — `types`, `tools`, `knowledge`, the walker's
`carries`, a type's `fields` — reaches the emitters through here, as [name, spec].

The contract asks for a mapping (`upcase: {sig: ...}`), but YAML makes a sequence
of dicts just as natural and an authoring model reaches for `- name: upcase` often
enough that it was the single most common way a compile died: `dd[k]` indexed a
list with a dict, and the TypeError named no section, so the repair loop re-authored
the same shape three times and gave up. All three spellings lower the same way now:

tools: {upcase: {sig: ...}}          # the contract
tools: [{name: upcase, sig: ...}]    # sequence, name inline
tools: [{upcase: {sig: ...}}]        # sequence of single-entry mappings

## _items

`- upcase: {...}` — one entry whose value is the spec itself

Fail with the shape problem, not a TypeError 40 frames down: this
message is what the repair pass gets handed, so it has to say what
to change.

## _toolfn_prefix

an IR tool named `_progress` must not become `__progress` — a double
leading underscore triggers python name-mangling inside the walker class

## _arch

Node archetype name from a node id. Must not collide with a TYPE name
(an `obj`/`enum`), or `node X {}` clashes with `obj X {}` (E0077). e.g.
mcp-builder has node id `plan` AND type `Plan`.

## _slot_name

A cognitive slot is named after its node; if that collides with a walker carry
of the same name, prefix it so the module def and the field don't shadow.

## _spawn_worker

SPAWN worker-slot name (the by-llm slot one sibling walker runs). Derived from
the node id only, so _emit_slots and _emit_walker agree without threading state.

## _block_lit

a leading/trailing quote in the content abuts the triple-quote delimiter
(\"\"\"\" -> unterminated string) — pad with a newline, harmless for sems/knowledge

## _jac_type

IR type string -> [jac_type, default_expr]. Honors B.2 (no `T|None`; sentinels).

Only enum and object types are DECLARED in the emitted module (see the
type-emission pass). Any other kind names an external Python class the
IR merely refers to — typing a carry with it emitted
has doc_in: DocxDocument = DocxDocument();
against a name that exists nowhere in the module, so the walker died at
instantiation with NameError and every cell scored 0 (offer-letter/docx,
observed live). An undeclared type is `any`, exactly as an unknown one.

jac >=0.37 rejects a bare generic (E1036): the emitted artifact names
its element types, `any` where the IR left them open

## _bind_arg

CHANGE (binding layer): fuzzy-match a tool param to an OpArgs field or a command
literal, so pipeline/command dispatch threads real data instead of None.

a bare `path` is role-ambiguous: a SENSE tool's path is an INPUT (prefer
an explicit OpArgs input, else the task-named source via _inname — the
dispatcher used to bind None here and the tool's own guard killed the
run); an ACT tool's path is its DESTINATION, same as the output family.

strip a trailing _<ext>/_dir/_path and retry against the fields/BIND.

## _bind_carry_arg

Bind a tool param to a WALKER-CARRY expression for faithful node-level dispatch:
carry of that name        -> self.<carry>
field of an object carry  -> self.<carry>.<field>   (e.g. width -> self.spec.width)
field of the OpArgs carry  -> self.args.<field>
otherwise                 -> None
This threads real data (frames, builder, spec.width, …) node-to-node instead of
routing everything through the args-only dispatcher (which passes None for data).

## _terminal_report

Standard: a TERMINAL node serializes the produced carries into `report`, never a
constant. Build `f"<name>[{enum}] k=v ..."` over the enum/op carry + deliverable
carries (writes of ACT·artifact nodes, plus common output names).

"summary" earns its slot the hard way: it is what LIFT names the final
digest/answer carry when nothing is literally called "result" (caught live:
hackernews' summary was built one node before TERMINAL and never reported).

Surface each delivered carry's CONTENT (via _artifact_text), not its file path —
delivery ops return the path of what the script wrote; the caller wants the answer.
...and the run's own ASSESSMENT text: the review/validation/notes carries a pipeline
produces near its end. A report that lists only file paths hid the substance —
citation-management's validation JSON and review notes said which records failed to
resolve, but the caller saw "report_file=" and nothing else. Latest-produced first, 3 max.

NEVER a bare constant (standard 3T): serialize the produced carries so
the report carries evidence of what the run actually made. Empty-handed
runs then LOOK empty-handed instead of reporting "done".

WHICH produced carries is the trap. prod[:5] took the FIRST five in
carry-table order — pipeline order — so the report was all early
plumbing (ledger paths, fetch URLs) and never the answer, which a
pipeline produces LAST (caught live: hackernews' n_done reported
ledger_path/seen_ids while self.summary sat unread one field away;
the grounded eval graded that report 15/100, correctly). The
deliverables are the carries the pipeline does NOT consume: produced,
read by no node — sinks. Report sinks, latest producer first; only if
every produced carry is re-read, fall back to ALL produced, still
latest first — the terminal answer leads either way.

node id -> position, to order carries by producer

[order-key, tie-break, carry] — sortable without a lambda

the run's ASSESSMENT text first (review/validation/notes carries, latest 3, 1200
chars) — citation-management's report was five empty *_file sinks while its
validation JSON and review notes (which records failed to resolve) went unread

a sink that IS an assessment carry gets the assessment budget, not a 300-char stub

## _serving_tool

Find the tool (by surface prefix) whose `serves` lists this node -> [name, params].

## _node_tool

Resolve the tool bound to a node (any surface): the node's explicit `tool:`, else a
tool whose `serves` lists this node id. Returns [name, params, surface] or [].

a node's `tool:` may be a list (multi-tool node) -> not hashable for `in tools`;
collapse to the first named tool, and only probe dict membership with a str.

tool whose `serves` lists this node

tool whose NAME matches the node id (common 1:1 convention, e.g. node
`aggregate` <-> tool `aggregate`)

## _code_written_carries

Carries that some CODE-owned or tool-bound node writes — live objects
(workbook, builder, frames) flow through these. A model slot's TEXT return
must never clobber one: the slot still runs (its advice rides the trace),
but the carry keeps the code-produced value (caught live: xlsx's
enforce_template_matching slot overwrote the openpyxl Workbook with prose —
`'str' object has no attribute 'save'` at the save node, 9/9 cells).

## _multi_writes

Standard write-assignment for a code-tool dispatch whose ::py:: return is Unknown:
str carry -> str-wrap, list carry -> list(), any -> direct, typed obj/enum -> run
but keep default (a mechanical py return can't be assigned to a typed obj).
A MODEL node that writes SEVERAL carries returns a typed OBJECT with one field per
carry — never a single str. The str-slot lowering handed the model's whole reply
("fill two fields: state_code, nws_url" -> a JSON blob) to the first carry and left
the rest empty via _unwrap(str, key, i>0) == "" (nws-flood-thresholds: http_get got a
non-URL, the table came out header-only; 46 of 209 artifacts, 34 tasks).

## _record_fields_for

The record fields of carry `w` written by model node `n`, or [] — only when
`w` is the node's ONE untyped list write (the prose can't say which of two
lists its field list describes). The carry's own doc wins over the node's.

## _single_record_item

The generated record element type of a SINGLE-write model slot, or "". The
slot-emission pass declares it and the walker pass converts its elements back
to dicts; both ask here so they cannot disagree about which slots qualify.

## _emit_record_obj

Declare the record obj for a slot's list carry; returns the element type name.

## _list_inner_declared

`Name` when a declared type string is `list[Name]` and Name is a declared enum or
object, else "".

## _assign_carry

_as_list_carry, not list(): list() of a STRING is its characters, so a slot or
tool that handed back its list as JSON text became ['[', '{', '"', ...] and
the first consumer's .get() died (hackernews_chat_summary, caught live).

a list OF a declared type: each element goes through that type's coercion
(§7.7), so a tool's list of mappings becomes a list of the objs every other
reader of the carry expects

A verification gate's verdict is `bool`. Without this the check RUNS and its
answer is thrown away — the carry keeps its default, so nothing downstream
(a guard edge, the TERMINAL report) can ever see a failed check. `bool()` is
total, so it coerces the Unknown ::py:: return without risking a raise the
way int()/float() would on a None; those stay conservative below.

A dict carry is the same class as bool above, only worse when dropped: "carry
keeps default" left `inputs`={} forever, so EVERY downstream node ran on empty
input and the LLM slots hallucinated ungrounded prose (synthesize_requirement,
observed live). _as_dict is total: real mapping, or a JSON-object string,
otherwise the carry keeps its default — never a raise, never garbage.
`dict(...)` wraps the helper the same way the str/list/bool arms wrap theirs: a
py-block return is Unknown to the checker, and Unknown -> dict is E1001 (caught by
`jac check` on the regenerated artifact). The extra call is a shallow copy.

int/float: same family as bool/dict above. Left unassigned, a counter carry keeps
its default forever, so a route guarded on `rounds < N` either never fires or
never stops. _as_num is total (parses a number out of an Unknown py return,
else keeps the default) and the builtin wrap gives the checker a known type.

float() is NOT the same as int() here: `int` accepts an Unknown argument but
`float`'s signature is `str | Buffer | SupportsFloat | SupportsIndex`, and a
py-block return is Unknown to the checker — so the bare wrap that works for
int raises E1053 ("Cannot assign <Unknown> to parameter 'x'") and the whole
artifact comes out `uncompilable`. Annotating the helper does not help; jac
does not read annotations inside `::py::`. `str()` takes any object and
yields a type float() accepts, and _as_num is total — it returns a real
number or the carry's own float default — so the round-trip always parses.
Latent since the arm was written: mesh-analysis was the first skill with a
float carry, and it failed COMPILE on this line alone.

A declared enum or object: the last arm of the same family. A code tool that
classified or built a record had its answer thrown away here, so the carry
kept its default and a guard on it took the default member's branch. The
coercion is the type's own (_emit_types): the member or obj itself, a member's
name, or a mapping of fields (ais-spec §7.7); anything else keeps the carry.

When the object type has a field named like the carry (carry `items`, type
`{items: list[Item]}`), a tool's `{"items": [...]}` is both the explicit
`{carry: value}` wrapper and the object itself. _unwrap_typed is told so
(its `own_field`) and opens the wrapper only when what it holds could be the
object; otherwise the list was unwrapped, fit nothing, and was dropped.

## _assign_writes

`split` (a `recover:` region's instruction): the call is assigned to `_rw` on a
line of its own and every write is fitted from `_rw`, so the outcome wrapper in
_emit_walker can put only the call inside its try.

Assign a TOOL call's return across the node's write carries. LIFT-authored
bodies conventionally return {"carry_name": value, ...}; older bodies return
the bare value; a sig like `-> (report, status)` returns a tuple positionally
over `writes`. Assigning only writes[0] the stringified whole return — the old
behavior — left every carry after the first at its default forever, so a
verdict carry never fired its guard and the walker stalled mid-graph. The
runtime `_unwrap` resolves each carry from whichever shape came back.

## _llm_trace_in

Bind a tool's params to carry expressions. Hybrid: by-NAME/field first (so a
param `width` binds to `self.spec.width`), else POSITIONAL to the node's `reads`
(so a param `gif_path` binds to reads[0]=`artifact` -> `self.artifact`). This
handles both the "fields of a spec" and "renamed positional" tool conventions.
Announce a `by llm` slot before it runs: the slot's name and the carries it was
handed. Paired with a `_tui_llm_out(...)` on the value it produced.

## _EDIT_STOP

EDIT MODE. A MUTATE step REVISES a document it already holds; lowered as a
whole-text slot, its output scales with the document instead of the change —
restclient-migration's rewrite_calls re-emitted an entire Java class and hit its
2500-token cap. Returns the carry it revises (the edit source), or "" when the
step is not a single-output text revision. The source is the output itself for
an in-place repair (fix_errors: script -> script); otherwise the ONE text input
(not the task, not a path) that shares a meaningful name token with the output
or with the step itself: source_java -> migrated_java (java), pom_xml ->
edited_pom (pom), adapter_source for refactor_adapter_class (adapter). Generic
words never count, and anything but exactly one match keeps the whole-text
lowering — a MUTATE that condenses findings into a summary is not a revision.

## EDIT_MODE_MIN_CHARS

Edit mode only pays when the document is large and the change small: a
SEARCH/REPLACE block repeats the old text AND the new one. Measured on SkillsBench
(glm-5.2): pom.xml (the one large source) went 692 -> 326 output tokens, while two
small Java classes went 577 -> 1069 (edits longer than the file) and 397 ->
876 + 410 (edits failed to apply, then the fallback rewrite ran too). Below this
size the step uses the whole-text slot directly.

## _edit_mode_sem

The edit-mode instruction appended to a MUTATE slot's own prompt.

## _extractor_writes

A model step that only FILLS fields from the request sentence — EXTRACT /
SELECT reading nothing but `task`, writing plain-str values — re-derives
values the caller very often already holds. The travel skills asked the model
to pull "Cleveland" back out of "Find pet-friendly accommodations in
Cleveland": 15 of the 21 slot calls in one SkillsBench cell were such
extractions, each a full model round-trip for a string the caller had typed.
Returns the step's writes when it is such an extractor, else [].
Deliberately narrow: GENERATE (drafting content) is never bypassable, a
non-str value cannot tell "supplied 0/False" from "not supplied", and paths,
documents and collection specs keep their own input rules (inputs / SEED FILES).

## _CODE_CARRY_SUFFIXES

A carry another node READS is an intermediate — the build script on the way to
the workbook, the field values on the way to the filled form — so its filename
must be derived, never mined from the task. Mining it handed `script_file` the
name `gdp_modified.xlsx` (the only filename the task mentioned), so the xlsx
skill wrote its own Python source over the deliverable and every downstream
check died in `load_workbook`. `_consumed_downstream` in autofix.jac guards the
caller-supplied-path twin of this; this is the lowering-time half.
A carry whose CONTENT is generated code is a script on the way to the
deliverable, whatever the graph says about who reads it. xlsx's `repair_file`
is written by write_file from `repair_code` and then read by nobody — the IR
never wires up a node to run it — so the reads-based rule below cannot see it
is scratch, and _outname handed it the only filename the task mentioned.

## _intermediate_carries

A RETURN node reads the deliverable to REPORT it — that is not
consumption, and treating it as such made the deliverable itself
look like scratch (caught by compiler.test: `exported` is read by
`done`, and the export lost the filename the task asked for).

## _out_path_name

A carry whose NAME says it is the destination (`output_path`, `out_file`,
`dest_path`, `target_path`...) is an input the caller hands the write, never a
source: the MCP schema documents it as "where to WRITE the deliverable". The
declared-input skip below exists for the opposite case (docx's `template_file`),
so it must not swallow these (caught live: react's write_report read
[report_md, output_path] and still lowered to `_outname(self.task, ...)`, so
`--output_path=` was accepted, echoed as bound, and ignored).

## _bind_args

ROLE binding for write tools, BEFORE the positional fallback: a
`content` param takes the node's first NON-pathish read carry; a
`path` param takes a pathish read carry if one exists. The blind
positional fallback used to hand reads[0] (the content) to `path`
and leave `content` None — every write became a 0-byte file named
after its own content (caught live: algorithmic-art / brand-guidelines).

never the carry a SOURCE param of this same call already took, and
never a declared input when this call WRITES: the destination would
then be the file the tool is reading, so the artifact overwrites its
own input in place and the deliverable is never created (caught
live: offer-letter/docx bound `path` to `template_file` and produced
no output file at all, 0/4 while the tool reported success).

an output-named input IS the destination of a deliverable write; an
intermediate keeps its derived name (never the caller's deliverable path)

positional fallback — but never hand a NON-pathish read (content) to a
path param; that is exactly the misbinding the role pass exists to stop

An ACT tool that takes a DESTINATION has no carry to bind it to: the IR
names deliverables in prose, not in the dataflow. Binding None hands the
tool a null path, which raises inside the generated module. Resolve it
the way the no-tool ACT fallback below already does — the filename the
task asks for, else a deterministic name off the carry being written.

scratch on the way to the deliverable: a fixed derived name, so
it can never collide with the file the task actually asks for

The SENSE twin — the read side of the same hole (caught live: the
first node lowered to _read_input_csv(None) and the tool's own guard
killed the run). The input filename lives only in the task string;
_inname prefers read-verb filenames, so "clean data.csv and save as
out.csv" binds data.csv here while the ACT rung above binds out.csv.

A CALLER-SUPPLIED location wins over both prose rungs above. `_inname` /
`_outname` mine the filename out of the task sentence, which is the only
way in when the walker declares no input for it — and that is precisely
how a compiled skill ends up opening whatever file the phrasing happened
to mention first. When the bound carry IS a declared input, the flag the
caller passed (`--input_path=…`, the MCP schema property) decides, and
the prose extraction stays as the fallback for an unnamed call.

A carry this node READS is a SOURCE, even on a call that writes.
Widening is_path_param to match `*_file` made the destination
fallback fire on `template_file` too, so docx's template got the
deliverable's name — the exact misbinding compiler.test guards.

the CONTENT being written is CODE (repair_code, build_script, planner_src):
its destination is a script file with a derived name, never the caller's
path input — xlsx wrote its build script INTO the workbook it was handed
(`(self.path or "script_file.out")`, path being a READ of that node too:
the in-place workbook is the input AND the deliverable, the script is neither)

same rule on the caller-supplied rung: an intermediate falls
back to its derived name, never to a filename in the task

## _dispatcher_lines

---------------------------------------------------------------------------
section emitters
---------------------------------------------------------------------------

CHANGE 2 — operation = ordered pipeline. Group tools by served op (preserving IR
order = pipeline order). A single-tool op is a direct return; a multi-tool op runs
its steps in sequence over the shared workspace and returns the last. (Was: one
`if op==X: return tool()` per (tool,op) pair -> duplicate keys, only the first ran.)

unknown op -> no-op, never raise (grounding: a missing branch must not crash the walker)

## _looks_python

plainly-Python opener: tells "unparseable Python" (a compiler bug) apart
from a genuine non-Python asset body (CSS/JSON/template).

A DECORATOR opens a Python body too — but so does a CSS at-rule, and
`@media` / `@tailwind` / `@import` / `@font-face` are how real stylesheet
bodies begin. Treating a bare "@" as Python sent every one of them to the
SyntaxError branch below instead of riding along as a string asset, which
is exactly what the CSS/JSON/template branch exists for. A decorator has a
def or a class under it; a stylesheet never does.

## _delegating_call

A tool `body` arrives in one of two shapes: bare statements (what the authoring
contract asks for), or a COMPLETE `def` — LIFT emits the latter whenever the
skill's snippet is itself a function. Indenting a complete def into the wrapper
nests it and never calls it, so the tool silently returns None. `jac check`
still passes (a nested def is valid Python), so COMPILE cannot catch it. Normalize
the second shape by appending an explicit delegating call: the wrapper's params
are forwarded to the inner def by NAME (as keywords). An inner param the wrapper
does not have is OMITTED when the def gives it a default, so that default holds;
only a required one passes None (same contract as the wrapper's `=None` defaults).
Passing None positionally for a DEFAULTED param overrode the default: xlsx's
`recalc_workbook(xlsx_file, timeout=30)` was called as (xlsx_file, None), soffice
ran as `timeout None soffice ...`, exited 125 in 0.1s, the body reported "macro
not configured", and the fix loop around it spun until the harness killed it
(weighted-gdp-calc, jac arm: 45 rounds, 15 min, no deliverable).

the LAST len(defaults) positional params carry defaults

body already returns at top level

imports / docstrings ride along

real top-level work: body is statements

Several defs is the norm, not an error: LIFT authors an entry def (its
convention names it `run`) plus helpers above it. Bailing here left the
wrapper defining the function and returning None — every multi-def code
tool silently produced nothing. Prefer `run`, else the LAST def (helpers
are authored above their caller).

positional-only: cannot be named, so keep the positional slot. `inner` is
`args.args`, which already excludes the positional-only params; slicing
`len(posonly)` off it again dropped a regular param (`def f(a, /, b, c)` was called
as `f(a, c=c)`, a TypeError for the missing `b`). The defaults count over
posonly + args together, so the required set is computed over both. A defaulted
positional-only param the wrapper has is passed positionally, up to the first one
that is None: a slot cannot be skipped, so the rest take the def's defaults.

else: defaulted and not supplied -> omitted, the def's default holds

A defaulted param the wrapper DOES have is forwarded only when its value is not
None. Every wrapper param defaults to None and the walker passes None for a param
no carry binds (§7.7: a tool receives null exactly when it is unbound), so
forwarding it by name overrode the def's default all the same: sig `(text,
timeout)` with `def upcase(text, timeout=30)` ran with timeout=None. The value
None is therefore read as "unbound" for a param the def defaults; a required param
is forwarded as it is.

## _strip_main_guard

LIFT sometimes authors a tool body as a STANDALONE script: a `def tool(...)`
plus an `if __name__ == "__main__":` harness that reads JSON off stdin and prints
the result. That harness is for running the tool as a subprocess. Inlined into
the ejected module as `_name__impl`, the guard is live — the ejected artifact IS
`__main__` — so it fires, reads empty stdin, and raises JSONDecodeError before the
real work runs. The guard is dead weight in-process; strip it, then the leftover
single def delegates cleanly (see _delegating_call).

drop the guard line and everything indented beneath it

## _rewrite_exec_subprocess

Point a `subprocess.run([sys.executable, ...])` at the in-process runner.
Only the CALLEE changes; every argument, keyword and the result's
.returncode/.stdout/.stderr surface stay exactly as the tool wrote them,
so this is invisible to the body around it. See envbind.runpy_src for why
the spawned interpreter cannot see the artifact's own dependencies.

## _indent_py

Indent a Python tool body to nest it inside its `__impl` wrapper WITHOUT touching
the interior of a multi-line string literal. Blindly prefixing every line put four
spaces inside the `src = '''import numpy...'''` block of a code-EMITTING tool, so
the string the tool returned was valid on its first line and indented on every line
after it — `exec()` of that carry died with "IndentationError: unexpected indent
(<string>, line 2)". Both runtimes, identically (live: drone-planning-control's
planner_src AND controller_src; the files the same tool wrote to disk were fine,
which is why it read as a model failure). Only strings span lines in Python — every
other construct is tokenised per line — so any token whose end line is past its
start line marks interior lines that must be emitted verbatim.

## _py_parse_error

line numbers are the body's own: the wrapper def above is line 1

## _body_lines

executable=bash: shell=True would otherwise hand a bash-drafted
script to dash, which fails on the first "(" with exit 2

A body that is plainly Python but does not parse must NOT be degraded
into a stub that returns its own source: the caller then uses that
source text as a value (observed live -- 172 chars of source passed to
open(), ENAMETOOLONG), and `jac check` passes because the stub is
itself valid Python. Fail loudly so the repair loop can see it.
The parse error rides in the message so `unparseable_tools` can hand
the compile gate (and its repair loop) the exact line to fix.

## _cmd_prefix

Rung-2: extract the FIXED prefix of a bundle command (executable + script/module),
stopping at the first `.py` script or `-m <module>`; the tool's params become the
trailing args. First line only, inline `#` comment stripped.

No script/module -> a plain CLI invocation. Keep EVERY token, not just the
executable: a fixed command like `git log --oneline -10` on a param-less
tool has no other way to carry its args — truncating to `git` ran the bare
binary (usage text, exit 1) and the whole downstream graph chewed on it.
Params still append after the fixed tokens at run time (see _run_cmd).

## _is_live_tool

Rung-0: does this tool read/write the outside world at runtime (unscriptable)?

## _normalize_builtins

RUNG -1 normalization, done ONCE on the shared IR before any codegen. A tool
named after a builtin, carrying no body/command of its own, is the compiler's
to embody — and its CANONICAL sig must reach the NODE binding site, not just
the wrapper. Splicing sig+body only onto a local copy inside _emit_tools left
_node_tool reading the author's empty sig, so a builtin bound to a node lowered
to a ZERO-ARG call: `_write_file()` -> "[write_file: no path given]", a silent
no-op with a green compile (caught by real-run verification of the cookbook).

## _emit_tools

RUNG -1, the standard library: a tool named after a builtin, carrying no
body of its own, is the compiler's to embody. Its CANONICAL sig wins over
whatever the author wrote, so the inlined body's parameter names always
match the wrapper generated around them.

EMBODIMENT LADDER (never a silent `pass`): rung 2 command -> rung 1 writer
-> rung 0 live-tool -> rung 3 scoped author.

author-run detection from the RAW command: `<runner> <bare-file.(js|py)>` (2 toks,
second is a bare script filename) -> the tool receives program CONTENT, not a path.

CHANGE 3 author-run: write the program CONTENT to the target, then run it
(returns {ok,error,out} for an author-loop). Fixes `node program.js` where
the arg was content, not a path.

RUNG 2: synthesize the bundle-command as a deterministic subprocess call.
Args go as (raw-name, value) pairs so _run_cmd can substitute each value
into its `{name}` placeholder in the command text (shell-quoted); values
without a placeholder append at the end as before.

RUNG 0: live-integration tool -> real fetch or honest sentinel, never scripted.

EMBODIMENT LADDER rung 3: no runnable body -> a SCOPED GENERATE author-run
envelope (never a silent `pass`). Context = tool doc + bound inputs; the
runner authors a script for this job, runs it, verifies, re-authors on fail.

Default every param to None: byLLM/LLMs sometimes emit a tool call with
missing args; a required positional would raise TypeError ("missing
argument") and the model retries blindly. With defaults, the body's own
guards return a helpful message instead, so the model self-corrects.

The tool is emitted as an impl plus a thin traced wrapper. Every caller
(walker node, dispatcher, ReAct wrapper) hits the wrapper, so a run shows
the call and its return — what was handed in, what came back, how long —
instead of a node name with opaque work behind it.

The tool boundary (ais-spec §7.7): a declared object reaches the body as a
mapping and a declared enum as its member's name, whatever this backend
holds in the carry; the result converts back. The wrapper is the one
place every call passes through, so it is the one place that converts.

A py-block delimiter is NOT line-anchored: ANY occurrence of the marker inside
the emitted python — a LIFT-authored tool body, a docstring, even a comment —
closes the block early, so the rest of the module (the MCP shim, the entry
point) gets parsed as Jac and the artifact dies with a syntax error nowhere
near the cause (hit live while editing the runtime; a Jac-authoring skill whose
body quotes the marker would hit it the same way). Neutralize every occurrence
inside the block, keeping only the two delimiters this function just emitted.

## _seal_py_block

Keep exactly the outermost pair of py delimiters; defuse any marker between them.

## _emit_tool_wrappers

Typed Jac wrappers + `sem` for the autonomy (ReAct) tools a GEN slot exposes.
byLLM builds the tool schema from these — a bare ::py:: impl with =None params
and no docstring yields a weak/optional schema, so the model fumbles (empty
{} calls, or guessing the arg key like `code`). A typed REQUIRED param + a sem
description makes the call deterministic. The wrapper just forwards to the impl.

## _emit_types

obj fields feed byLLM structured output — it cannot generate a
schema for `any` (typing.Any). Demote to a typed str so EXTRACT
over this obj works (unions like "path|str|?" land here).

list[any]/dict[..,any] also break byLLM schema

The return half of the tool boundary (ais-spec §7.7). A tool body hands back
a declared enum as its member's name and a declared object as a mapping; the
walker holds the member and the obj. One typed coercion per declared type,
called by _assign_carry. Total like every other carry coercion here: a value
that does not fit leaves the carry as it was.

A field's value converts as the frameworks' _coerce converts it: a str field
takes a mapping or list as its JSON (_sigil_str; `str()` stored the Python
repr), a bool field reads "false" as false (_sigil_bool; `bool("false")` is
True). An obj of the type itself is not returned as it is: it is read back as
its fields (_sigil_obj_fields) and rebuilt. A tool that edits the record it was
handed and returns it hands back the carry's own object, so returning it
unchanged made the write carry the SAME object as the operand's carry, and any
edit the tool made with the wrong type (`rec["count"] = "7"`) stayed in an int
field until a guard compared it with a number and raised.

a list of a declared type inside the object: fit each element

## _render_val

Gather the knowledge items RESIDENT on a node and fold their doc + code
pattern into the slot prompt, so the GENERATE author actually SEES the owned
helpers / scaffolds (e.g. `from core.gif_builder import GIFBuilder`) and imports
them instead of reinventing them. This is the "knowledge sits on the node" half.
Render any knowledge value (str / list / dict) to text so NOTHING is truncated.

## _render_knowledge

Render a full knowledge entry — doc + EVERY content sub-field (pattern, value,
items, rules, presets, axes, must_be, constraints, dimensions, …). The previous
version emitted only doc + one code field, truncating the real payload to headers
/ line-pointers (the #3 grounding gap).

## _slot_args

Build a slot's call-args. Slot params are demoted `any`->`str` (byLLM can't
schematize Any), but the walker carry `has` stays `any`; so a scalar-`any` carry
passed straight in fails Jac's checker (E1053 Any->str). Cast those at the call.

cast on the JAC-MAPPED type (what the carry `has` becomes): anything that
lowers to `any` (bare `any`, unions like `path | str`, etc.) is demoted to a
`str` slot param, so the `any` carry needs a str() cast at the call.

str inputs to a MODEL slot are capped (see _cap_in): a whole data file
routed into a decision slot blew the context window (exoplanet,
light-curve CSV into a SELECT). Code nodes take the full carry.
a list/dict carry is capped the same way, shape preserved: a whole light
curve as {"time": [...], "flux": [...]} went into a decision slot verbatim
(801k tokens on a 128k model; exoplanet gpt4o 3/4, every tool errored).
Tested BEFORE the `any` arm: `list[any]` / `dict[str, any]` are containers,
not `any` (they contain the substring since jac 0.37 forbade bare generics)

## _schematizable

byLLM cannot schematize a bare `dict`/`list` ("Untyped dict is not supported for
schema generation"), so a slot returning one must be widened to a parameterized
form before it can be emitted at all.

`dict[str, any]` is what _jac_type emits for an untyped dict carry; byLLM
cannot schematize `any` values either, so it narrows exactly as bare `dict` did

## _consumer_hint

A tool body annotates the params it needs — `def render(header_fields: dict)`.
When a GEN slot writes an UNTYPED carry that such a tool consumes, coercing the
slot to `str` hands the tool a string it will immediately `.get()` on: a runtime
failure baked into the contract, identical on every model. Adopt the consumer's
annotation instead. Matching is by param name, the same join `_bind_carry_arg`
already uses to thread carries into tools.

## _guard_literals

Guard-literal map: carry -> the string literals its route guards test with
==. A str discriminator produced by a slot is otherwise UNCONSTRAINED — the
model can answer outside the guard set and the route dead-ends (caught live:
xlsx's tool_choice slot said "spreadsheet_primary_io"; guards knew "pandas"/
"openpyxl"; 8/9 cells silently no-opped). The slot's sem gets the value set.

## _is_deliverable_node

Is this node the one whose output IS the user-facing deliverable? (its written
carry is read by an ACT/file-writing node, or by the terminal report). Those
slots legitimately own the task's output checklist; procedural steps do not.

a slot that nothing downstream consumes except the final report is a deliverable too

## _emit_slots

SPAWN fans out to sibling walkers; each runs ONE worker slot over its
sub-task string. Emit that worker here (its own scoped by-llm cognition,
optionally with the node's autonomy tools).

A fan-out worker is prose like any other slot, and is the one most
likely to ramble: it runs unattended, N at a time, and nothing
downstream reads it but the join. Budget it the same way.

Emit a by-llm slot for every node the walker invokes as cognition: the
semantic instructions and DELEGATE. The reader has already rewritten the
legacy model-owned OBSERVE/ACT/LOOP/BRANCH forms into these (sigil_ais),
so the opcode alone decides.

A DELEGATE lifted from a legacy CALL keeps that form's contract: it
always has context (`task` when it reads nothing) and returns text.

Cap the slot's arity so byLLM's schema stays manageable — but 6 was low
enough to silently drop real inputs: a verification-gate repair reads the
attempt + one verdict per check and blows past it, losing the tail with no
diagnostic. Losing a declared read makes the slot unable to do its job, so
keep the ceiling generous.

byLLM can't schematize Any

byLLM can't schematize Any in a slot return. Before falling back to str,
let the carry's CONSUMER decide: a tool that reads it as a dict must not
be handed a string.

Untyped fields follow the single-write slot's rules, never a
blanket `str`: a list stays a list (records get an element obj),
a dict stays a dict, and only a true `any` becomes text.

`*_skill_tools()`: the OTHER compiled skills Sigil says this run
may use (prelude helper; empty for an ejected artifact or any
harness that isn't Sigil). Appended ONLY to a slot that already
has tools — handing tools to a slot that had none would turn a
single typed generation into a ReAct loop with a finish_tool,
which is a different program than the IR asked for.
SPLAT, not `+`: the helper lives in the module's ::py:: prelude,
so its return type is Unknown to the checker and `list + Unknown`
is a type error — which COMPILE, the compile oracle, would fail on.

`tools` already arrives as a complete "(tools=[...])" or "". Options are
merged rather than appended so a slot can carry both.

TASK-SCOPE (bench finding, data-privacy-expert t2): a procedural slot
that reads the raw `task` also sees the task's OUTPUT-FORMAT checklist
("Required content: these literal strings MUST appear in your output…").
That stronger-worded directive hijacked `contain_breach` /
`preserve_evidence` into emitting the notification deliverable instead of
their own step (judge: MISSED). A step slot is told, explicitly, that the
task is context for THIS step only and the deliverable checklist is not
its job. Terminal/deliverable-producing slots (the ones whose write IS
the artifact) are left alone — for them the checklist is the point.

discriminator slot: its written carry feeds ==-literal route guards.
Constrain the answer to the guard set, or the route can dead-end.

EDIT MODE companion (see _edit_source): same inputs, returns only the
changed spans as SEARCH/REPLACE blocks; the node applies them and falls
back to the whole-text slot above when any block fails to apply.
_block_lit, not _q: the block format needs its newlines.

error escape hatch: a repair slot any script-running node falls back to when
the authored script crashes at runtime (see _exec_repair_lines).

## _join_cond

Use the guard's OWN field name (the IR guard names the routing field, e.g.
`mode in {...}`) so we route on the carry that actually exists.
A join's arrival term for a source that lives under a ROUTE: the label is the
edge's guard, or `__default__:<route>` for the route's unguarded (else) edge,
which holds exactly when none of the route's guarded edges does.

the i-th guarded edge of a BRANCH: its own guard, and none before it

## _guard_to_cond

The set form and the `==` form take their values from _guard_value, the same as
the general lowerer: quoting each raw token made `word in {'blue'}` compare with
"'blue'" and `n in {0, 1}` with "0". The `==` form returns early only when the
value is an enum member; any other value goes to _guard_expr.

A true/false RHS is a VERDICT, not an enum member. Quoting it compared a
bool carry to the string "true" — both branches dead, the walker stalled
at the route forever. Translate by the carry's declared type instead.

Not a verdict and not an enum member: this shape has nothing to add, and
quoting the right-hand side here turned `count == 0` into
`self.count == "0"`, an int compared with a string, false for every
value. The general lowerer below keeps a number a number.

Anything else — `budget < 3`, `errors != ""`, `n >= limit` — goes to the
general comparison lowerer rather than degrading to `True`. The two shapes
above are the ROUTE-specific ones (enum membership, enum equality); the
rest of the guard grammar is _guard_expr's job and it has always handled
it for non-ROUTE edges. Returning `True` here made an unsupported guard an
ALWAYS-TAKEN branch: a repair edge guarded on a round budget became
unbounded, and the give-up edge behind it became unreachable.

Delegate ONLY when the guard's subject is a real carry. A guard naming
nothing the walker holds ("more", "finished") is not lowerable at all:
`self.more` reads a field that does not exist, so BOTH branches go dead and
the route falls through instead of looping. Those keep the permissive
default they have always had — narrowing that is a separate change, and it
needs an issue channel to report the unlowerable guard rather than guess.

## _bool_guard

Shared true/false-RHS translation for both guard lowerers. Returns "" when the
guard isn't a boolean verdict; carries/types decide the shape: a bool carry
lowers to its truthy form, a str/any carry to a case-normalized compare (the
model may have stringified the verdict either way).

## _guard_path_type

The declared type of a guard's subject: the carry's type, then each `.field` step's
type through declared objects. "" when the path leaves what is declared (a
subscript, a method call, an `any` carry), so callers fall back to the old
type-blind reading.

## _guard_value

One value of a guard (the right of a comparison, or one member of a set) as a Jac
expression that compares the way the frameworks' eval of the guard does (ais-spec
§5.3, agir_core_runtime `_guard_holds`):

- a quoted string is that string, unless the subject is an enum carry or field and
  the text names a member: then it is the member (`kind == 'beta'`, `rec.kind ==
  'beta'`), since a Jac enum carry holds the member, not its name;
- a number stays a number (`n in {0, 1}` compared an int with "0" before);
- `Type.member` against a declared enum is that member (spelling matched as the
  frameworks do, case-insensitively); against a subject of another declared type it
  is the member's name as a string, which is what the frameworks compare;
- a word naming a carry is the carry's value (frameworks look state up first);
- a bare word is a member only when the subject's type is an enum that has it, or
  the subject's type is unknown and some enum has it; a str carry compared with a
  word that happens to be a member (`tag == beta`) compares with the string.

## _guard_set

The members of `x in {a, b}` as _guard_value terms, split on the commas between
values only, so a quoted value may hold a comma (`pair in {'a,b', c}` is two values).

## _guard_expr

General guard -> Jac boolean expression. Handles enum-in, comparisons over carry
paths (`spec.optimize_for_size == true`, `recalc.status == "errors_found"`,
`build_attempts < 2`), and bare/negated carries. Falls back to True (advance) so
an unparseable guard never breaks compilation.

Take only the leading token of the RHS — IR guards often carry an inline
parenthetical/prose comment, e.g. `pages > 1 (user requested more)`. Keep
`1`, drop the rest, so a numeric/enum RHS doesn't get quoted as a string.

true/false RHS — bare OR quoted — is a verdict: translate by carry type
(see _bool_guard) so a bool carry never gets compared to a string.

Every other value, and every member of a set, is _guard_value's: a quoted
member name against an ENUM carry is the member, not a string (`kind !=
'alpha'` compared a member with a str and was true for every value), and a
value naming a CARRY compares against the carry's VALUE, not the quoted name
(caught live: `input_tokens_estimate > context_window` lowered to `>
"context_window"`, an int>str TypeError that killed all 9 claude-api cells).

## _loop_cap

A LOOP's declared cap, under any of the names the readers accept (the same list
the agent-framework lowerings use), or 0 when it declares none.

## _loop_exits

A LOOP's exits: its out-edges whose target cannot reach the LOOP again. That is
the frameworks' definition (agir_core_runtime `sigil_decide`'s `advance`), so
every backend leaves by the same edges. The DFS back-edge reading it replaces
called whichever edge the walk happened to meet first "forward".

## _loop_exit_flow

Where a LOOP goes when its cap is reached: by the exit whose guard holds, in
edge order, else the exit with no guard, else the first exit. Taking the first
exit whatever its guard sent a loop that gave up down its success edge
(loop_cap_forward_guards). One line of Jac, "" when the LOOP has no exit.

## _emit_flow

Emit OSP control flow for a node from its out-edges + guards. Guarded edges ->
if/elif conditional visits; a total else advances to a forward default; unguarded
self-loops are never followed unconditionally (would be an infinite loop).

FAN-OUT: several unguarded forward edges (a SPAWN's parallel checks). Visit
EVERY one — taking only the first left the siblings unreachable, so the
carries they produce kept their defaults and any downstream gate reading
them could never pass. The visit queue is breadth-first, so all of these
run before the node they converge on.

no guards: advance to the forward target (avoids following any self-loop)

## _exec_repair_lines

Error escape hatch: run the authored script, and on failure hand the error back
to the model (repair_script, by llm) to fix THAT step, retry (bounded), then
resume. Returns the walker lines that replace a bare `_exec_script(...)` call.

## _emit_walker

Only `task` is provided by the harness (run(task, model, skill)); it is the
one no-default field and must come first (Jac E2004). EVERY other carry —
even role:input ones — gets a default so `Agent(task=task)` constructs.

Auto-declare route fields named in guards but not carried (IR gaps, e.g.
gh-issues routes on `mode` which it never lists as a carry). Keeps it
compiling; the field defaults to None so an undefined route falls through.

bare-word (or negated bare-word) guards route on a flag carry the IR
forgot to declare: `guard: accepted` -> self.accepted

`report` is a jac keyword (it is in RESERVED above, and a `report` statement
is real syntax), so the field name needs the backtick escape. Every other
`has` here goes through _safe(), which renames a reserved carry to `name_`;
this one is hardcoded and so escaped in place instead — renaming it would
move `agent.report`, the artifact's whole output surface. A leading backtick
only, never a closing one. References stay bare: after a dot no escape is
needed, so `self.report` and `agent.report` are unchanged.

jac accepted the bare name through 0.36 and began rejecting it in 0.37
(error[E0013]), which broke EVERY emitted artifact at once — the corpus
compiled clean on the pinned toolchain and not at all on the next one. The
escape is valid on 0.34.5, 0.36.1 and 0.37.10 alike, so this is safe to
carry now rather than at migration time.

DAG JOINS: a node with several MANDATORY in-edges (no route alternative among
them, no loop through it) executes ONCE, on its LAST arrival. jac's visit queue
reaches it once per incoming path, and every early visit ran the node on inputs
the other branch had not produced yet, then re-visited everything downstream —
citation-management (42 nodes, 48 edges) made 122 visits and every report came
out empty. A TERMINAL join likewise disengaged on its FIRST arrival, dropping
the still-queued branch. 28 of 209 SkillsBench artifacts carry such joins.

Guard CONTEXT of every node: the guard labels on each path from the entry.
A join whose in-edges come from ALTERNATIVE branches (both arms of a ROUTE
merging at the TERMINAL) must NOT wait for every in-edge: only the arm that
ran ever arrives (caught live: citation-management's validation arm reached
`done` once, the gate wanted 4, the tool reported "INCOMPLETE ... no
deliverable" over a written report). The expected arrival count is therefore
emitted as a RUNTIME expression: one term per in-edge, `1` when the source
is unconditional, `(1 if <its guards> else 0)` when it lives under a route.

(from, to) -> guard label, "" when unconditional

route id -> guard labels of its guarded out-edges

A BRANCH, or a LOOP (a router with a cap), takes the FIRST guard that
holds (§4.4.1), so its i-th edge is taken only when its guard holds and no
earlier one does, and its default only when none does. A LOOP's default
exit counted as unconditional made the merge after the loop wait for an
arrival from the exit not taken, and the run ended without RETURN. Labelling
the edge with the bare guard counted an arrival for EVERY guard that
held: with overlapping guards (`n >= 10`, then `word == 'blue'`) the
merge after the branch waited for arrivals that could not come, never
ran, and the run ended INCOMPLETE.

node -> distinct guard-label sets seen on paths from the entry

join id -> arrival-count EXPRESSION (a literal when static)

per reachable in-edge: the guard labels its arrival depends on

optional and unconditioned: unknowable

unreachable from the entry: never arrives

every distinct route to the predecessor, not only the labels they share:
a predecessor two routes reach (an OR-merge itself) arrives when EITHER
holds. Their intersection is often empty, and an empty context read as
"always arrives" made a later merge wait for an arrival that never came
(an ESCALATE whose timeout and refusal both lead to `hold`, ais-spec §4.6).

[routes, the in-edge's own guard]

no cycle through the join: it must not be reachable from itself

past a handful of routes the disjunction grows with every branch on
the way (2^n through a chain of two-way branches): keep the labels all
routes share, as before

an upstream guard that does not translate is treated as unconditional
(the pre-context behaviour: the static count never looked upstream)

an in-edge guard we cannot express: no gate (as before)

[[sibling_walker_name, worker_slot_name], …] emitted after the main walker

early arrivals leave without running the body or visiting onward

live: mark current node

A DELEGATE lifted from a legacy CALL: the sub-agent slot over the
caller's carries, then — when the module authors a program — exec the
produced script into the target's artifact carry, as CALL always did.

MUST match the cap in _emit_slots: that one fixes the slot's declared
arity, this one the call site. Let them drift and the emitted program
calls an 8-param slot with 6 arguments.

same cleanup the single-write list slot gets: phantom
elements dropped, record objs/JSON strings back to dicts

EVERY model slot that produces text can wrap it in a markdown
fence, not just the raw ones. xlsx's `fix_errors` is a MUTATE
returning the corrected build script; unfenced only for GENERATE,
its ```python line 1 was written to _sigil_build_model_fixed.py
and executed, so 16 of 18 calls came back "REBUILD FAILED:
invalid syntax (<unknown>, line 1)" and the cell scored 0/8.
_strip_fences only fires when the WHOLE output is one fenced
block, so a document containing fenced examples is untouched.

A list-returning slot is where byLLM's JSON leakage shows up as a
phantom element ("" or '"},{"'), which every downstream count check
then reads as a real item. Strip contentless entries at the source.
list()-wrapped: the helper's ::py:: return is Unknown, which a
TYPED list carry (G4-unified) rejects at jac check.
…and a record the model handed back as a JSON-object STRING is
turned back into the dict its consumers .get() from (_record_items).

Bracket the model's turn so a run shows which slot ran, what it
read, and what it produced — the same visibility tools now get.

a GEN slot's TEXT must never clobber a code-produced OBJECT
carry (caught live: xlsx's SELECT enforce_template_matching
overwrote the openpyxl Workbook with prose — every save died)

EDIT MODE (see _edit_source): ask for the changed spans only,
apply them in code, and fall back to the whole-text slot when
any block fails to apply — the revision is never partial.

SIZE GATE (see EDIT_MODE_MIN_CHARS): edits only when the
document is big enough for them to be cheaper than a rewrite

an EMPTY text answer is retried once without thinking: glm-5.2 under
reasoning_effort=low returned "" for a whole solver script (exam-block:
empty model file -> "no JSON payload"); think=False returned it

MULTI-WRITE GEN slot: the IR may declare a model node that produces
SEVERAL carries (`writes: [selected_cluster, target_file]`), but only
writes[0] was ever assigned — every later carry kept its default
forever. Live consequence: migrate_residue's `target_file` stayed ""
and the apply_edits write it feeds became a silent no-op on an empty
path, so the agent "completed" a burn-down having edited nothing.
Resolve the rest from the slot's own return exactly as _assign_writes
does for a tool dispatch; _unwrap is total, so a carry that cannot be
recovered from the returned shape simply keeps its default.

author+execute fold: a GENERATE (or DELEGATE) that writes a `script` carry needs
the authored code RUN so the deliverable is produced.

Does the node own a run_*/exec autonomy tool?

Tool-owning author: byLLM lets the model EITHER return the
script as the slot value OR drive the run-tool with it (it
often does the former and calls the tool with empty args).
Feed the slot's authored script through the node's own
run-tool and capture its RESULT into the node's data carry
(e.g. frames), so the downstream assemble/emit nodes can
thread it into the deliverable — faithful node separation.

The run-tool's return is the by-llm loop's feedback (a
status string), and the model's final message often
isn't the script. Prefer the data the tool STASHED
during the loop; fall back to re-deriving from the
final authored script.

No run-tool: run the script directly (e.g. xlsx author_create).

ESCALATE (ais-spec §4.6): ask a person through the runtime's channel. The
status is always written; the answer only when the reply is an allowed one.

A code ROUTE usually DECIDES before it branches: its tool folds the
carries it reads into the verdict its guards test (six check_*_ok
flags -> all_checks_passed). Emitting only the branch left that carry
at its `False` default forever, so the guard could never go true and
the route looped through its repair edge until the step budget blew.

a MULTI-branch route whose discriminator matched none of its
guards is a real dead-end -> the walk used to END SILENTLY with
ok=True (caught live: xlsx's tool_choice slot answered outside
the guard set, 8/9 cells no-opped). Abort loudly, naming the node.

a recovery region's check (ais-spec §10.6): no success, no attempt
left, no escalation left that could say retry

a SINGLE guarded edge that is MANDATORY: the guard is a
precondition on a transition that must happen anyway (caught
live: canvas-design's `begin_aspects == true` on a mandatory
edge, where begin_aspects is never produced). Raising here
killed the whole aspect sequence; take the edge instead.

a writes-less ACT's write TARGET HINT names its deliverable for
the _outname extension match. The generic "artifact" told _outname
nothing — every export of a multi-file skill landed on the task's
FIRST filename (caught live: the HTML artifact wrote philosophy.md,
then the philosophy write clobbered it). Derive the hint from the
node's primary read carry (html_artifact -> ext hint html -> the
task's sketch.html). Hint only — tgt5 keeps gating typing/dispatch.

::py:: dispatcher returns are Unknown: assign only to str (str-wrapped)
or `any` carries; for a typed obj/list carry, run the tool but leave the
carry at its default (a mechanical transpile can't type the py return).

run the authored script with the error escape hatch (repair + retry)

(an ACT authored model-owned reached its bound tool directly, and
still does now that the reader re-owns it to code)

Standard node-level dispatch: a tool bound to this node (its `tool:` or
a tool whose `serves` lists it) -> call it with carry-threaded args
(frames, builder, spec.width, …), realizing the IR's node separation.

ACT with no tool but a str content carry it reads -> write it to a
deterministic run-dir file (app-controlled path). Applies regardless
of surface annotation: an ACT holding authored content must never
lower to a comment-only no-op (standard gap #1) — the superpowers
sweep showed deliverables dying in carries exactly here.

the caller's destination (an output-named input this node reads) wins,
the task-mined filename stays the fallback - same rule as _bind_args

CALL invokes another named procedure (paper Table 3): a tool of this
module is called directly; any other name is a separately compiled
skill, run through the host's skill registry. Either way the result
is a value the program can branch on, never an exception.

bounded revise/retry: author/produce, then advance (the back-edge guard
is lowered with the edges in Stage D). Emit the productive call.

Fork one sibling walker per sub-task, run them CONCURRENTLY via Jac's
flow/wait over `root spawn` (the sigil_subagents mechanism), then join
and aggregate their results into the write carry. Real parallelism for
I/O-bound worker cognition; N workers finish in ~1x wall-clock, not Nx.

name is already CamelCase

Fan-out source: a list-typed read carry (data-parallel) > a literal
concurrency.spawn list (fixed branches) > the task itself (degenerate).

a CODE node served by an ACT-surface tool is a WRITE: its path
param must resolve write-side (_outname), not read-side. The
untagged call bound `path` via _inname, which by design skips
save-claimed filenames — save_workbook got path="" and every
xlsx cell died at .save (caught live). The write-target hint
comes from writes[0], else the primary read carry.

inline single-expression CODE bodies (e.g. a dict lookup) as an assign

a `recover:` region's instruction (ais-spec §10.6): its attempt reports its
outcome into two carries instead of raising, and the region's check routes on it.
Only the CALL is inside the try (up to the `_rw = ...` line _assign_writes emits in
split mode). Fitting the return to its carries comes after, on success, in a try of
its own: an instruction fails when its code raises (§10.6), and a return that does
not fit its carry is a result, not a failure; the carry keeps its value (§7.7).
With the fitting inside the try, a misfitting return started a repair on Jac and
counted as success on the frameworks (conformance: recover_misfit).

EXTRACTOR GUARD (pairs with EXTRACTOR VALUES at spawn): when the caller
supplied every value this task-only extraction step produces, skip the
model call. Only a flow-free body is wrapped, so the walk continues
exactly as authored whether or not the step ran.

Nodes that didn't emit their own flow (everything but ROUTE/TERMINAL) get
guard-aware OSP flow: guarded edges -> conditional visits, total else, and
no unconditional self-loop.

A LOOP's cap (ais-spec §4.4.2): "control advances when the verdict passes
or the cap is reached". Without this the back edge was taken for as long
as the verdict failed, so a model that never repaired its answer spun the
walker to the step budget (256 visits, each a model call) and the run
ABORTED where the program said to stop after `cap` tries and go on.

Sibling walkers for every SPAWN node: a focused worker spawned on `root`,
runs its worker slot over one sub-task, exposes `result`/`ok` to the join.

## INPUT_FROM_TASK

An input the caller did not pass, read out of the task. Emitted once, ahead
of run(), into any module whose entry reads a raw-`str` input besides `task`.
The model returns the value as the task states it (the topic in "find posts
about agentic AI", or the content a note-taking skill should save); nothing
back, or SIGIL_INPUT_EXTRACT=0, leaves the old answer: the task text itself.

## _emit_run

_run_reset() FIRST: under `--mcp` the program is one long-lived process and
run() is called once per tools/call; every run-scoped runtime global (step
budget, input/dest/written path registries, task text, join arrivals) must
start over here, BEFORE the input registry below records this call's paths.
Then _sigil_note_caps records the token caps the user set for this run (the
Model's own call_params, jac.toml, SIGIL_SLOT_BUDGET at compile time): the
reasoning-token floor never raises one of those.

environment binding (SkillRT AOT pass 2): probe the manifest BEFORE
the walker runs — a missing dep fails loud here, not mid-graph

`task` is not always the only input the IR declares. A carry marked
`role: input` that no node produces can ONLY come from the invocation —
if we bind just `task`, that field keeps its "" default and the first
node reading it dies on empty input. (Same class as #85: the lowering
dropping IR data on the way to the walker.) Bind every such string
input to the task text, which is what the invocation actually carries.

Entry-node reads gate the task-text fallback below: the invocation text is
what the ENTRY node grounds from, so only an input the entry node consumes
may inherit it. A later node's input (a reviewer decision, an audience) is
runtime-supplied — binding the task there clobbered `reviewer_decision`
with the task string, so a task phrased "approve …" would have silently
satisfied the human-review gate (observed live, synthesize_requirement).

…and what each one MEANS. The MCP schema described every input as
"Exact value for input 'x'", so the model matched on the name alone and
fed `network_path` the maths write-up while network.json sat beside it
(energy-ac, 32 calls, 0/24). The carry's own doc is the description.

how many caller inputs name a FILE — decides whether a prose-extracted
filename is an unambiguous fallback or a coin flip between two of them

A non-`str` role:input used to be dropped here entirely -- it never
reached _EJ_PARAM_KEYS nor the spawn kwargs, so it kept its type
default and the walker ran on [] / {} / 0. Empty-input checks then
pass vacuously, so the artifact reports success having done nothing.
The MCP inputSchema types every key as a string, so bind by decoding.

_safe the carry name: an autofix-minted lane can be path-shaped
(e.g. './canvas-fonts'), and the `has` decl is already _safe'd — the
spawn kwarg MUST match it or the module is a syntax error (caught
live: canvas-design's minted font-dir carry broke its whole compile).
Direct args (#argparse): a caller-supplied `--<carry>=<value>` binds
the input verbatim; the task text remains the fallback. This removes
the lossy NL round-trip for callers that already hold the values.

The task-text fallback (#85) is ONLY for the raw-`str` input the entry
node reads — the subject of the invocation. A `path`-typed input is
never the task prose (it lowered `target_dir` = the whole sentence,
observed live, migrate_residue), and a non-entry input is not either.
…and for an input that names a FILE, the fallback is the filename the
task mentions, never the sentence itself. The type is the author's
word and a lift that types `data_file` as `str` still means a path:
handing it the whole prompt made the artifact call open() on it —
"[Errno 36] File name too long" before the first slot (caught live:
offer-letter-generator/docx). `_inname` extracts the filename, but
only when there is exactly ONE such input to extract for: with two
(a template AND its data) it would hand both the same file, turning
"no input" into "wrong input", which the graph cannot tell from
success. Two locations must be named by the caller — which is what
the flags and the MCP schema are for.

absent -> the task-named file whose extension matches the param
(draft_bib <- test.bib), else the input's value as the task
states it (_input_or_task), else the task text. The task text
alone was right for a content input and wrong for a parameter:
hackernews_topic_log searched Algolia for the whole sentence
"Find recent Hacker News posts about the topic: agentic AI ..."
(0 hits; "agentic AI" alone has 73), so every run found nothing
and appended nothing, as designed.

a CONTENT input (anything not path-shaped: draft_bib, codebook_text,
csv_data) handed a PATH reads the file — callers do that as often
as they paste text (citation-check: draft_bib="/root/test.bib" ->
the parser saw one line of path and found 0 entries)

typed carry: decode the string param, falling back to the same
default the `has` declaration uses
_as_param is untyped python; cast to the DECLARED jac type or the
assignment to the walker carry is <Unknown> -> error[E1053]

float(<Unknown>) is the one cast jac's checker rejects
(E1053: the SupportsFloat union); route it through str()
exactly as the float carry-assignment arm does

EXTRACTOR VALUES (see _extractor_writes). Each plain value a
task-only EXTRACT/SELECT step produces becomes an OPTIONAL flag, so
a caller that already holds it (a city, a route) passes it instead of
paying a model round-trip to re-read it out of its own sentence. The
step is skipped (guard at emission) only when EVERY value it produces
was supplied. Unsupplied binds "" — never the task text — so the
extraction runs exactly as authored and nothing is fabricated.

SEED FILES for model-extracted collections. A model slot that reads
only `task` and writes a list/dict carry (station_ids, tickers, ...)
sees exactly what the caller typed into the task string. When the task
points at a FILE ("stations are in /root/data/x.txt") the caller has no
input to hand that file over, so the extractor invents or truncates —
observed live: flood-risk-analysis, usgs-data-download advertised
['output_path'] only and never saw michigan_stations.txt. Mint an
OPTIONAL `<carry>_path` input per such carry; when the caller supplies
it, the file's text rides into the task the extractor reads.

a model slot extracting a collection, OR a code parser (regex over the
task) producing a spec/ids/list carry — usgs-data-download's parse_task
scraped station ids from the task string while they lived in
/root/data/michigan_stations.txt (flood-risk-analysis: download_ok=False)

a str carry a MODEL drafts from the task whose name carries a document
extension (draft_bib, source_csv, spec_md): when the task names such a
file, the "draft" must be that file — citation-check's validator never
opened /root/test.bib; it validated entries the model made up from the prose

Record every INPUT path this run was handed (caller params + the
task-named input) so no write target can ever resolve onto one of them.
BEFORE the seeds: the registry scrapes the RAW task, and the seed default
below (_task_input_file) is defined as "the one registered input the task names".
An input that NAMES a destination is not a file the run was given to read.
The binder already treats `out_path` and `report_out_path` as where a write
goes (_out_path_name); this list only knew `output*` and `dest*`, so the
built-in write_file was handed `out_path`, found it registered as an input,
and wrote `<path>.out` instead of the file the caller asked for.

py-block returns are <Unknown> to jac's checker: wrap in str()
or `str + Unknown` is E1055 and the assignment is E1001

deliverable-format contract (after the input registry, so a .json the
task only READS does not trigger it; names no file, so the scrapes hold)

what this program IMPLEMENTS, for the tool contract: the LIFT's own
description of the compiled agent plus its step ids. A skill that covers
several procedures (pdf: extract/merge/split/forms) compiles to ONE; the
SKILL.md blurb ("comprehensive PDF toolkit") then over-claims and the caller
sends an extraction request to a form filler (flink-query 2/3).

## _widen_repair_reads

---------------------------------------------------------------------------
top-level
---------------------------------------------------------------------------
A repair node (MUTATE) rewrites a carry that another node already produced.
LIFT tends to wire it to read only the REJECTED attempt plus the gate's boolean
verdicts — which makes it repair blind: told THAT the column count is wrong but
never what the input was, it cannot know the answer, and a small model fills the
gap by inventing (`extra_column`, `placeholder_column`). The gate then rejects
that too and the route loops until the step budget blows.

Give the repair the same inputs the ORIGINAL producer had. Only carries are
added, never anything the repair itself writes, so this cannot introduce a
self-referential read.

FRONT, not back: slot params are capped, so the ground truth the repair
is derived from must not be the thing that falls off the end.

## _alias_when_guards

LIFT writes an edge condition as `when:` at least as often as `guard:`
(6 of the 8 conditional edges across 202 SkillsBench IRs). Every reader
here — _emit_flow, G-REACH, the autofixes — keys on `guard`, so a `when`
edge lowered as UNCONDITIONAL: the pdf skill's route_fillability visited
only its last target and every fillable form went down the flat-form
branch (0 of 155 fields filled, court-form-filling). One name, one key.

## _transpile

ESCALATE's status carry and every `recover:` region are defined by rewriting into
ordinary instructions (agir_expand.py, ais-spec §4.6, §10.6); every backend lowers
the same expanded document

`types` and `tools` are optional sections, and most programs declare no types.
Every emitter below indexes them, so an AG-IR that simply left `types:` out died
here with "TypeError: 'NoneType' object is not iterable" and the gate reported a
transpile failure for a well-formed document. Absent means empty.

builtin sig/body onto the shared IR, before node binding

embodiment-ladder fallbacks for THIS transpile

scratch carries for THIS transpile

Rung-3 authoring slot for un-embodied tools (see _scoped_author_run). Scoped:
it receives only the tool's job + inputs, and returns a runnable script.

## transpile_ir

The emitters write `::py::` blocks; embed_py_blocks turns them into the form
jac >= 0.40 accepts (see pyembed.jac). Last, so every emitter is covered.

## ir_input_shape

Detect an agent's INPUT SHAPE beyond the task text: does it expect an image
and/or an input file? Signals: image/file-loading tools (load_image, read_*),
and OpArgs/spec fields (image_path, input, inputs, file, source). Returns a list
of {kind: 'image'|'file', label, hint} the studio renders as capture widgets.

## ir_graph

Parse an IR into a plain node/edge graph (for the playground's visualizer).
Returns {ok, error, name, shape, nodes:[{id,type,owner,doc,surface}], edges:[...]}.

dataflow source: each carried datum + the node(s) that produce it

context/knowledge source: each static knowledge item + the nodes it sits on
+ its FULL embodied content (the SKILL.md know-how compiled into the IR).

tools — the deterministic surface; which node each serves + its signature
