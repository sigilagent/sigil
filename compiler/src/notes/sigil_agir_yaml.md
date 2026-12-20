# sigil_agir_yaml

---------------------------------------------------------------------------
Writing an AG-IR document — the inverse of load_agir.

Four modules grew the same parse -> mutate -> re-serialize idiom independently
(autofix._dump_ir, gates.autofix_carry_types, faith.fold_untraced_prohibitions,
assemble), so the frontmatter split-and-rejoin was written four times and could
drift four ways. It belongs next to the reader that defines what "parses".

The block-scalar presenter is not cosmetic. A tool body round-trips through
yaml.safe_dump as one escaped line ("def f(x):\n    return x\n"), and the AG-IR
is the artifact a human reads when a compile goes wrong — the provenance the
TaskGraph persists. Emitting multi-line strings as `|` blocks keeps an IR that
survived a pass looking like the IR the author wrote.
---------------------------------------------------------------------------

## _relax_line

An inline flow map whose values are bare words -> the same map, quoted.

Already-valid flow maps (quoted values, nested braces) must be left alone.

## quote_colon_scalars

Second-chance relaxer, run ONLY after yaml.safe_load has already failed: the
usual culprit is a PLAIN-scalar value that itself contains a colon — a lifted
format/doc line like `doc: Title : <title>`, which YAML reads as an illegal
nested mapping ("mapping values are not allowed here") and which otherwise
crashes the whole compile to an empty module. Quote such values and let the
caller retry. Because it fires only on failure, VALID IR is never reshaped.
Block-scalar bodies (`key: |` / `key: >`) are left untouched — their colons are
already legal YAML, and they only reach here when some OTHER line broke first.

indent of an open `key: |`/`>` block, else -1

a blank line or a deeper-indented line is block-scalar content

dedented back out of the block scalar

a key that OPENS a block scalar: `key: |`, `- key: >-`, `key: |2`, …

a mapping line `key: value` (incl. list item `- key: value`)

already safe: quoted / flow map|seq / anchor|alias|tag, or no inner
colon that YAML would misread (a colon must be followed by space/eol)

## split_document

-> [frontmatter_text, body_text]. Strips a markdown fence, then splits the
`--- … ---` frontmatter the authored form carries above the contract.

## load_agir

An AG-IR document -> its mapping, with `_frontmatter` attached. Never
raises: an undecodable document is an empty mapping, and the caller
decides what to say about it.

a colon-bearing plain scalar is the common break — quote and retry once

`when:` is `guard:` (LIFT emits both); every consumer keys on `guard`

The structural rewrites ride along for whoever wants to report them; keys
starting with `_` are never written back (dump_agir).

## _block_str

Multi-line -> literal block. PyYAML falls back to a quoted style on its own
when the scalar cannot be a block (trailing spaces on a line, stray \r), so
asking for '|' is safe rather than a correctness gamble.

## with entry

Registered on the subclass, never on yaml.SafeDumper itself: a global
representer would silently change every other safe_dump in the process.

## dump_agir

An AG-IR mapping -> its document text, `_frontmatter` re-emitted as the
`--- … ---` prelude the authored form carries. sort_keys=False is
load-bearing: key order IS the pipeline order the back-end lowers.

## strict_parses

Does the BODY of this document parse as strict YAML, with no relaxation?
The relaxer exists because authored YAML often does not — this is how a
caller finds out whether it is leaning on that safety net.
