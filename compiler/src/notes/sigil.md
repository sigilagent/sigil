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

## skill_text

The skill file for this build (src/compiler/skill/SKILL.md, embedded as SKILL_MD):
what a coding agent reads to write an AG-IR and drive this compiler. It ships inside
the compiler so the instructions always describe the version that is installed.
