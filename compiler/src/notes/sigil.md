# sigil

## version

The version this build carries: [project] version of the repo's jac.toml, which
the build embeds (JAC_TOML), so a moved binary still knows it.

## _read

The input file as text. A file that is not UTF-8 raises UnicodeDecodeError with the
path in its reason, so main can name the file: the file is what is wrong, so that
exits 1, like any other AG-IR that fails. A file that cannot be opened (missing, a
directory, no permission) raises the OSError open gave, which carries the path:
that is a bad argument, so main exits 2.

## main

Exit status: 0 ok, 1 the AG-IR failed (or is not UTF-8 text), 2 the command line
was wrong. An input file that is missing or cannot be read is part of the command
line (the guide says so), so every OSError is a 2 with the path and the reason, not
a traceback. UnicodeDecodeError is a ValueError, so it is caught before ValueError
(the unknown options and missing values `_parse` raises, which are 2).

## _parse

argv after the verb -> (positional args, {flag: [values]}). Flags in `multi` may
repeat; flags in `bare` take no value.

## cmd_check

`--gate` runs the gate alone (gate_verdict): no structure pass and no target, so
every one of its checks reports even when another fails. With `--json` it prints
the whole verdict, the lowered module and the carry types G4 would declare
included. This is how the Sigil agent gates a candidate during a lift, which is
why the agent keeps no copy of COMPILE or G4. `--no-typecheck` skips `jac check`
(the verdict then says `typechecked: false`); it means nothing without `--gate`
and is refused there.

`--require-typecheck` turns a check or gate that passed without a type-check (no
jac to check with) into a failure, for a pipeline that installed jac on purpose and
must not pass quietly when it is not found. Without it the check passes and the
gate line says the type-check did not run, as the guide documents. With `--gate` it
contradicts `--no-typecheck`, and the two together are refused.

## cmd_lower

one runnable file, not a package: <dir>/<name>.jac, executable. An -o
that already names a .jac file is that file, as in `sigil lower`.

`--module` writes the Jac module alone (jac_module): the program before eject adds
its entry point and MCP server. The Sigil agent asks for this form when it needs
the module to run in its own process; the program it hands a person (`compile -e`)
is this verb without `--module`.

A refusal names the lowering frame that raised (`[at <file>:<line> in <frame>]`):
what a person, or the Sigil agent's repair pass, needs to find the section of the
AG-IR that is wrong.

## AGENT_VERBS

The Sigil agent's commands. Until the compiler took the name, the agent's command
was `sigil`, so these are what a person with the old habit types here.

## agent_hint

For a verb that belongs to the agent: where it went, and how to get the agent.
Empty for anything else, which is an unknown command as before.

## skill_text

The skill file for this build (src/compiler/skill/SKILL.md, embedded as SKILL_MD):
what a coding agent reads to write an AG-IR and drive this compiler. It ships inside
the compiler so the instructions always describe the version that is installed.
