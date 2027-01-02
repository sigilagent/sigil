# sigil_suite

## _run

Run sigil's main() on an argv; returns (exit status, stdout, stderr).

## test_lower_target_jac_writes_one_runnable_jac

the same program the full CLI's `lower --target jac` writes

-o may also name the file, as it does for `sigil lower --target jac`

## test_structure_names_what_points_at_nothing

each of these lowers without complaint and then does the wrong thing

every form in the portable guard grammar (ais-spec §5.3) passes

and a guard outside it is refused, not passed on: the Jac backend would lower
these to something else without saying so (drop the `and`, or branch always)

an unparseable document is COMPILE's to report, not this pass's

## test_the_skill_file_ships_and_its_example_passes

the complete example is the fenced block that carries the frontmatter

and it is the example the repo ships, minus that file's leading comment

## HOSTILE_TOOLS

A tool body is parsed and type-checked, never run. This one would leave a file behind
if sigil imported it (the top-level line), evaluated its `def` (the default
argument) or called it.

## test_every_conformance_program_passes_sigil

The conformance programs are what the suite says every backend must run the same.
The checker has to accept them: a program it refuses is either not portable (fix the
case) or the checker is wrong (fix the checker).

## RECOVER_BASE

ESCALATE and `recover:` (ais-spec §4.6, §10.6) each have rules the lowering cannot
enforce by itself: a program that breaks one lowers and runs, and does the wrong
thing. The checker names each one before the gate.
