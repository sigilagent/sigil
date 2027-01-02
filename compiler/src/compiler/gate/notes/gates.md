# gates

absolute import (main.jac style): a parent-relative `..mechanical` breaks under
`jac test`, which roots the package at the module's own directory.

---------------------------------------------------------------------------
G4 — typed-dataflow unification (mechanical on the FINAL IR).

The carry table declares one type per lane; the producing slot's return
schema and every consuming tool's contract both derive from it. Nothing
audited that triangle: a fresh compile shipped a model slot returning `str`
into a tool body demanding `list` — green through every gate, TypeError at
runtime. Worse, an untyped carry lowers the walker field to `any`, so the
COMPILE jac-check is structurally BLIND to the mismatch. The demand a tool body
states is ground truth (its code is frozen); the carry type must match it.

Evidence read per tool param, mirroring the _bind_args join (name first,
then positional over the node's reads):
- a param annotation            def f(headers: list) / (rows: list[str])
- a guard-clause isinstance     if not isinstance(x, list): raise ...
- an assert isinstance          assert isinstance(x, dict)
refined to list[T] when the same guard runs all(isinstance(h, T) for h in x).
---------------------------------------------------------------------------

---------------------------------------------------------------------------
COMPILE — the compile oracle
---------------------------------------------------------------------------

## gate_enabled

A gate's ID, its group (G4 for G4_REACH) and any ID it carried before the
renumbering all name it, so SIGIL_GATE_G9=0 still turns off G4.

## DET_MAX_MANDATES

G2_OVERLOAD (determinization). One AG-IR node lowers to exactly ONE `by llm` slot
(compiler.jac emits a single `def <slot>(...) -> <ret> by llm`), so a node
citing N mandates asks one prompt to satisfy all N. Nothing in that slot's
output can be attributed back to an individual mandate, so every one of them
falls to the judge instead of being certified per-mandate — the shared-slot
miss class. Decomposition is the fix: one node per independently-checkable
mandate, and an owner=code gate wherever the obligation is mechanical.

## _model_owned

The node's owner, derived from its opcode as the agent derives it: the semantic
opcodes and DELEGATE run on the model, and so does an opcode the AIS does not
name, which reads as GENERATE, the loosest semantic instruction.

## det_overloaded

Counted per NODE, on the AG-IR as written: a mega-slot node has a dedicated
slot def, so a per-rule coverage count sees each of its mandates as slotted and
misses exactly the case this gate exists to catch.

## _ty_base

IR type string -> comparable base kind ("" when unknown/custom).

custom obj/enum types: out of scope, never flagged

## _ann_type

ast annotation / type expression -> IR type string ("" when unmappable).

## _g9_refine_list

`all(isinstance(h, T) for h in <param>)` anywhere in the guard test
refines a bare `list` demand to list[T].

## _g9_guard_demands

[[param, type], ...] from guard clauses that RAISE (or assert) on an
isinstance failure — the only isinstance shape that is a demand rather
than a coercion branch (`if isinstance(x, str): x = json.loads(x)`
ACCEPTS str and must not be read as demanding it).

in an if-raise the demand is the NEGATED isinstance; in an
assert it is the bare one.

## _g9_tool_params

The tool's entry-function params as [[name, demanded_type], ...] —
annotation first, guard/assert demand as fallback. "" when untyped.

## _g9_tool_for

[tool_name, tool_def] bound to this node (serves / explicit / 1:1 name),
mirroring the mechanical half's _node_tool join; [] when none.

## _g9_evidence

[carries, producers, demands] where demands: carry -> [[tool, param, type], ...]

positional fallback mirrors _bind_args: the index runs over ALL of
the node's reads (not just carry lanes), advancing once per param.

## gate_type_unification

demands must agree among themselves before they can bind the carry

prefer the most refined spelling (list[str] over list)

a model-written carry consumed by embodied code with NO stated
demand: the slot's return schema has nothing to derive from.

-- IO provenance: an embodied ACT's reads must be produced, not seeded --
(caught live: a relearned agent ran green to TERMINAL while writing its
input file from a carry nothing produced — the carry held its task-string
seed, so the "artifact" was the task echoed into the input path.)

_write_artifact fallback

-- every node must be reachable from the entry --
`edges` is the walker's itinerary: a node no edge path reaches is authored,
lowered, counted as a realization by the faithfulness closure, and then
never executed. Measured on a 33-skill sweep: mcp-builder authored 37
nodes and 6 edges, so 30 nodes — every MCP mandate the judge scored as
MISSED — sat unreachable while a 7-node fragment ran to TERMINAL and
reported success. Graphs carrying unreachable nodes averaged AMC2 52
against 62 for fully reachable ones.

## autofix_carry_types

The half of G4 that needs no model. For each carry, the demands are the types its
consuming code tools declare for the parameter it binds to (`_g9_evidence`). When
they all fall in one class (scalar, list or dict), the carry takes the longest
spelling among them (`list[str]` over `list`) as its declared type. It does
nothing when the declaration is already in that class (the author's spelling
stands), when the tools disagree, or when the declaration is a custom type (an
`obj` or an enum: `_ty_base` gives ""). It returns the text unchanged with no
fixes, or the re-serialised text and one line per carry it changed. It never
judges its own patch: the caller gates the patched text again, and a patch the
gate rejects is not kept. The Sigil agent's lift is that caller; it gets this
through `sigil check --gate --json`.

## _diagnostic

`jac check` prints every diagnostic, errors first-come-first-served among
warnings, and a long module can push the real errors far above the end of
the output. Tailing it therefore hands the repair loop a diagnostic that
need not contain a single error — the repair then "fixes" a warning and
the gate fails again identically. Keep the ERROR blocks instead, and only
fall back to the tail when there are none (a FAILED with no error[E…]).

## compile_gate

COMPILE: the AG-IR must lower mechanically and type-check with zero errors.

The mechanical half is permissive: unparseable/empty IR still lowers to a
bare module whose run() returns "". That is a SILENT SUCCESS — fail loud
instead (the same choice sigil's _lower makes): require ≥1 lowered node.

A tool whose body did not parse lowers to a stub that raises SyntaxError —
valid Python, so `jac check` below passes and the skill would ship FAITHFUL
and die on first use. Reject it here, naming the tool and the line.

A checker that exits non-zero with no diagnostic did not type-check anything: it
crashed, or is not jac at all (`SIGIL_JAC=/bin/false`). Counting that as a pass
would print `gate: ok` for a module nobody checked, so it fails, and says the
type-check could not run. A checker that cannot be started at all (a SIGIL_JAC
that is not there) raises from subprocess.run and fails the same way.

