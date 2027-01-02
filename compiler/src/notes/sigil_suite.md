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

## test_lower_module_writes_the_jac_module_alone

the module the program is made from, byte for byte: no shebang, no MCP server; a refusal exits 1 and names the frame that raised

## test_a_css_at_rule_body_is_an_asset

The back-end's own internals from here on. They were tested in the Sigil agent,
while it kept a copy of this back-end.

an at-rule body rides along as a string

## test_a_decorated_body_that_does_not_parse

genuinely unparseable, and genuinely Python

## test_a_bare_string_in_a_sequence_section

the mapping form is untouched

## test_guard_paths_take_subscripts_and_get

the shapes that already worked are unchanged

## test_a_sys_executable_subprocess_is_rewritten

Under jac, sys.executable IS the jac binary, and its child cannot see the
artifact-local .jac/pydeps the preflight installed into (jac ignores
PYTHONPATH). court-form-filling failed 12/12 calls with No module named
'pypdf' while pypdf was in the manifest and importable in the parent.

Everything else survives verbatim: kwargs, the result surface, the return. An
aliased import is the same call. A real binary is a real subprocess and is not
rewritten.

## test_check_gate_reports_every_gate_on_its_own

TY_CONFLICT is the Sigil agent's own G4 fixture: a model slot typed `str` feeding a
tool that raises unless it is handed a `list[str]`. With seven mandates traced to
that slot it fails G4 and G2_OVERLOAD at once, and the verdict must name both, with
COMPILE still passing: a lift repairs from this verdict and needs every problem in
it. The carry type G4 proposes must then clear G4 and reach the lowered slot's
return type.

## test_diagnostic_keeps_the_error_blocks

A long module can push every error far above the end of `jac check`'s output, so
tailing it hands the repair loop a diagnostic with no error in it: the repair then
"fixes" a warning and the gate fails again the same way. The error blocks are kept
whole, within the budget, and what does not fit is counted.

## test_embed_py_blocks_reads_back_byte_for_byte

The pass that turns `::py::` blocks into embedded sources (pyembed) must give back
each block exactly, whatever quotes it holds, line for line; leave a module with no
block alone; and on a second run over a grown module embed the new block without
touching the first, each source named by its own hash.

## test_embed_py_blocks_binds_what_jac_does_not_own

Each name a block defines is bound for the type checker, except a name the Jac
half declares or imports, or a Jac keyword: rebinding one of those would shadow it.

## _failing_jac

A stand-in for jac that exits `rc` and prints nothing: what a crashed or wrong
type-checker looks like to the gate. A `.cmd` on Windows, a shell script elsewhere.

## test_require_typecheck_fails_a_check_with_no_jac

PATH and HOME point at an empty directory, so no jac can be found: neither on PATH
nor at ~/.local/bin/jac.

## test_an_input_file_that_cannot_be_read_exits_2

The permission case is skipped where the file stays readable after `chmod 0` (root),
and on Windows, which has no such mode.
