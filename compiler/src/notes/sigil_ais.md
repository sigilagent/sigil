# sigil_ais

---------------------------------------------------------------------------
section helpers — every mapping section comes in three spellings (spec §8.1)
---------------------------------------------------------------------------

---------------------------------------------------------------------------
the rewrite
---------------------------------------------------------------------------

## AIS_MODEL_OPS

Instructions the model executes: their result (semantic) or their internal
orchestration (delegated) is left to it. Everything else runs as code.

## LEGACY_OPCODES

Earlier Sigil mnemonics -> the paper's. CALL is absent on purpose: the legacy CALL
was a model sub-agent, which the paper calls DELEGATE, while the paper's CALL
invokes a named procedure. Which one a document means is decided by whether it
names a `procedure` (see canonicalize_ais).

## PSEUDO_TOOLS

Pseudo-tool names an authored `autonomy.tools` list sometimes carries to mean
"may read" — never a real binding.

## canonical_opcode

Any spelling of an opcode -> the paper's mnemonic. Unknown stays as written
(upper-cased), so the validator can report it rather than have it vanish.

## canonical_surface

A tool's surface: OBSERVE for reads; ACT, or ACT·artifact, for effects.

## real_tools

The binding names in an `autonomy.tools` list, pseudo-tools dropped.

## _section_items

[name, spec] pairs for any spelling; entries with no recoverable name are
skipped here (the compiler's own reader reports them with a shape message).

## _section_put

Add `name: spec` to owner[key] in whichever spelling that section uses.

## _fresh

A name not in `taken` (compared by its CamelCase form too, since node ids
become archetype names and `a_b` and `a__b` both camel to `AB`).

## _tool_bound

The three binding mechanisms of spec §5.4: the instruction's `tool`, a tool
whose `serves` lists it, a tool named like it.

## _semantic_for_result

The tightest semantic opcode the node's result type admits (spec §4.1).

## _split_choice

A model-chosen branch -> SELECT over the successors, then a code BRANCH.
Returns the instructions to insert after `n` (which keeps its id, so every
edge INTO the region still lands on it).

the node keeps its own work (a semantic step) and hands the choice on

## _splice_out

Remove a no-op instruction, joining its predecessors to its successors.
False when it cannot be removed without changing the entry point.

the entry moves to the single successor

Knowledge resident here would otherwise reach no instruction at all.

## canonicalize_ais

Rewrite `ir` in place into the paper's AIS. Idempotent: a canonical document
passes through unchanged. Returns one note per structural rewrite (renames
are silent — they change no behavior).

1. names

a legacy CALL: a sub-agent over the caller's carries

a semantic step with a tool surface is a delegated subtask (paper
Table 3: DELEGATE lowers to by llm(tools=[...]))

2. units — the opcode decides; legacy model-owned executable/control forms
are rewritten into the composition they always meant

running an authored program is execution

the productive work is a semantic step; the repetition is control

BRANCH

an entry with several successors cannot be spliced; it stays as an
unconditional control step
