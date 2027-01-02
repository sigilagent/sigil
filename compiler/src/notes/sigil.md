# sigil

## version

The version this build carries: [project] version of the repo's jac.toml, which
the build embeds (JAC_TOML), so a moved binary still knows it.

## _parse

argv after the verb -> (positional args, {flag: [values]}). Flags in `multi` may
repeat; flags in `bare` take no value.

## cmd_lower

one runnable file, not a package: <dir>/<name>.jac, executable. An -o
that already names a .jac file is that file, as in `sigil lower`.

`--module` writes the Jac module alone (jac_module): the program before eject adds
its entry point and MCP server. The Sigil agent asks for this form; it runs the
module in its own process, gates its text, and ejects it itself.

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
