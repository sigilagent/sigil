# check

## jac_parse_error

"" when jac parses `src` (`jac check --parse_only`), else what it reported.
`check_report` runs it on the ejected program, which the gate never sees: the
gate type-checks the module, and eject adds the header, the MCP server and the
`with entry` shim around it. "" too when there is no jac to parse with; the
gate's report already says the type-check did not run.

## jac_available

True when COMPILE can type-check here: an installed jac, or the runtime this
process itself runs on (src/compiler/mechanical/jacbin.jac).

## gate_verdict

The compile oracle on one text, with every part of it. COMPILE, G4 and
G2_OVERLOAD each run whatever the others found, so a caller that repairs an AG-IR
sees every problem at once instead of the first. One that raises is reported as
an issue of its gate, never as a pass. `carry_types` is what autofix_carry_types
would make of the text (`agir` is the text itself when it changes nothing).
`module` is the lowered Jac module COMPILE judged, "" when lowering raised.
`report` is the text gate_report prints: COMPILE's failure first, then G4's, then
G2_OVERLOAD's. `sigil check --gate --json` prints the whole verdict; the Sigil
agent's lift reads its COMPILE, G4 and carry-type results from there, so the agent
keeps no copy of these gates.

## gate_report

The compile oracle on one text: {ok, report}, from gate_verdict. `sigil check` prints this report
as its gate pass; the Sigil agent's `gate` verb runs the same three checks, so an
AG-IR judged by either is judged the same way.

## all_targets

Every target an AG-IR lowers to: Sigil's own Jac/OSP back-end, then the agent
frameworks. "jac" is not in mechanical/targets.jac because it is not a Python
package on someone else's framework; it is compiler.jac's output, the module the
gate type-checks, with a CLI entry added.

## lower_jac

AG-IR text -> one runnable Jac program (`./<name>.jac "<task>"`). The same two
calls `sigil lower --target jac` makes, and the Sigil agent's `compile -e`.

## jac_module

AG-IR text -> the lowered Jac module alone, before eject adds the header, the MCP
server and the `with entry` shim. `sigil lower --target jac --module` writes it.
The Sigil agent asks for this form: it keeps the module, runs it in its own
process and gates it (the gate reads the module's text), and ejects it itself.

## guard_subject

The portable guard grammar (ais-spec §5.3): a carry, a negated carry, a carry
compared with one value, or a carry's membership in a set. Returns the carry the
guard tests ("" when the text is not in the grammar).

This is deliberately narrower than Python. The agent-framework backends evaluate a
guard as an expression and would accept more, but the Jac backend translates it, and
what it cannot translate it does not reject: `a > 0 and b` loses the `and b`,
`len(x) > 3` and `0 == n` become an unconditional branch. A guard outside the
grammar therefore means different things on different backends, so it is not
checked for names, it is refused.

## structure

Names in an AG-IR that point at nothing. Every one of these LOWERS: an edge to a
missing node is dropped, an undeclared carry is created empty, a guard over an
undeclared name tests a value nothing ever sets. The program runs and does the
wrong thing, which is why an author (a person, or a coding agent with no lift
behind it) needs them named before the gate. Returns one message per problem.

ESCALATE and `recover:` are written briefly and mean a small graph (ais-spec §4.6,
§10.6): their own rules are checked on the document as written, and every name
below against the program the backends lower, where `approve__status` and
`fetch__ok` are declared carries a guard may read.

empty or unparseable: COMPILE says so

## check_report

structure, then gate_report, then the targets. `targets` names the ones to try;
empty means all of them (all_targets()). A target passes when it lowers the text and the
Python it emits parses. Returns {ok, report, typechecked, structure: [message],
targets: [{target, ok, deviations, error}]}. The report is what failed first:
the structure problems, or the gate's verdict followed by one line per target.

the gate above already type-checked this lowering; what is left to
prove is that the runnable program can be assembled from it, and that jac
parses that program as it will be written (jac_parse_error)
