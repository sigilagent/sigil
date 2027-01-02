# envbind

## PIP_MAP

import name -> pip distribution, where they differ (SkillRT's "system-aware
probing" table, seeded with the imports the skill corpus actually uses)

## _PROVIDED

modules the generated module's own runtime always provides — never manifest

## _SHELL_NOISE

shell tokens that are flow/coreutils noise, not bindable dependencies

JS/CSS/HTML tokens that surface when a shell-ish body embeds web content
(a first token like `const` is never a PATH binary anyone would bind)

python keywords/idioms: a python body that fails ast.parse (stray indent,
partial def) gets shell-classified, and its keywords must not surface as
"binaries" (caught live: canvas-design flagged 'def'/'from'/'with')

## _stdlib_names

sys.stdlib_module_names is py3.10+; the jac runtime is well past that.

## _body_imports

AST over the verbatim tool body. Bodies arrive as bare statements (often
with a top-level `return`) or as a complete def — parse the wrapped form
first (accepts both), fall back to a plain parse.

A code-EMITTING tool carries its product in a multi-line string literal and
exec()s it later, so the product's imports are invisible to a scan of the
body's own statements: drone-planning-control emitted a planner doing
`from scipy.interpolate import CubicSpline`, scipy never reached the
manifest, the preflight never bound it, and the exec died with
ModuleNotFoundError INSIDE the artifact's interpreter — while the task
image had scipy installed all along. Parse every multi-line string constant
that is itself valid Python and take its imports too.

the wrapped parse above indents the body, which also indents the
interior of a multi-line literal while its FIRST line stays flush —
textwrap.dedent then finds no common prefix. Re-dedent lines 2+.

a relative import can never resolve inside a lowered module —
surface its target name so the gate names the missing ship

## _command_bins

First token of each command line; skip comments, env-assignments,
heredoc bodies, continuation/flag lines and shell noise. Deliberately
conservative — a probe list full of coreutils (or of heredoc CONTENT
mistaken for commands) is worse than none (SkillRT: presence checks
must stay lightweight).

inside a `<<EOF` block: content, not commands

a PATH binary is lowercase alnum with dashes/underscores/plus and an
optional trailing version digit; dots / uppercase / punctuation mean
we drifted into file names, JS/CSS content, or prose. Single letters
are loop variables, never binaries.

## _looks_shell_body

a body that does not parse as python but has command-looking lines

## extract_manifest

The dependency manifest of a loaded AG-IR: every non-stdlib python
import in a tool body, every non-noise binary in a tool command,
each mapped to the tools that need it.

## _proc_io_tools

Tool bodies that read PROCESS-level IO instead of their params. A skill's
hook script lifted verbatim keeps its `json.load(sys.stdin)` / `sys.argv`
input plumbing — under any harness that owns argv/stdin the tool opens the
harness's flags as files or hangs on EOF (caught live: using-superpowers
crashed all cells with FileNotFoundError('--arm'); xlsx died at node 1 on
json.load of an EOF stdin). A compiled tool receives inputs via params only.

## _unguarded_read_tools

Tool bodies that OPEN an external artifact with no not-found route, and
tools that INVENT the path they hand downstream. Both turn a missing input
into a walker-killing exception instead of a branch (caught live:
brand-guidelines made 0 model calls in all 27 cells across 3 models —
find_deck_path fell back to the literal "presentation.pptx" and inspect_deck
opened it unguarded, so PackageNotFoundError killed every run before its
first slot, and the skill scored a legitimate-looking 0). A compiled tool
reports "absent" so the graph can route; it does not guess a filename.

opener(...) calls whose argument is an EXPRESSION over a param/carry, not a
literal the tool just wrote. Restricting the capture to a bare name missed
the commonest emitted shape — `Document(spec.get("template_path"))`, a path
threaded through the SENSE tool's return dict — so the read that actually
took the walker down was never flagged (caught live: offer-letter-generator,
PackageNotFoundError before the first slot in every cell). Leading `[A-Za-z_]`
keeps literals out: `open("out.html", "w")` is a write, not an external read.

any of these makes the read defensive enough to route or recover

## _fabricated_path_tools

A SENSE tool that RESOLVES a path must not manufacture one. Returning a
plausible literal when the lookup fails converts "no input" into "wrong
input", which the graph cannot distinguish from success.

a filename literal used as a fallback: `... else "x.ext"`, `or "x.ext"`,
or a default arg `= "x.ext"` — extension list kept to real artifacts

…and the same fabrication one level in: `template_path = <lookup> else
"template.docx"` inside a tool whose NAME and SIG say nothing about paths
(`load_template_data(task) -> dict`). Gating the whole check on "path" in
the name or signature is what let that shape through — the invented literal
is a defect wherever it is assigned, so the assignment target decides.

tools whose job is to produce a path downstream: by signature/name…

…or by what the body assigns

## _PATHISH_SFX

---------------------------------------------------------------------------
INPUT PROVENANCE — the location of an external artifact is an INPUT.
---------------------------------------------------------------------------
A tool that mines its file paths out of the task prose gives the caller no way
to NAME them: whichever path the sentence happens to mention first becomes the
one that is opened. Live proof (offer-letter-generator): `template_path =
docxs[0] if docxs else "template.docx"` over an agent sentence that named only
the OUTPUT opened the output as the template, so every cell failed while the
delivery layer worked perfectly. The scrape is a fine FALLBACK; it is not an
input surface. These names belong on the walker as role:input carries, where
the lowering already turns them into `--flags`, MCP schema properties and
`_EJ_PARAM_KEYS` entries.

## _scrape_vars

names bound from a regex over the tool's own text argument

## scraped_path_inputs

tool -> [pathish names it derives from the task prose]

## _OPENER_EXTS

The FILE TYPE a derived path was guessing at. The guess itself is what the
lift wrote — `network_path = m.group(0) if m else "network.json"`, or a regex
over `\.json` — so the extension sits right there in the body and is then
thrown away when the name is lifted to an input. It is the one fact that tells
a caller WHICH neighbouring file to hand over: energy-ac bound `network_path`
to the maths write-up while network.json sat in the same directory, because
the parameter advertised a name and nothing else. Assignments to the name
first; any filename literal in the body as the fallback.

## path_ext_hint

a literal default ("network.json")…

…and an escaped-dot alternation in a scrape pattern (`\.(json|csv)`)

No literal to read: the OPENER still names the type. `json.load(open(path))`
says .json as plainly as the filename would, and this is the commonest
shape by far — a tool that takes `path` as a parameter has no filename in
it at all, which is exactly the case that left `network_path` and
`size_path` advertising the identical description.

## exec_subprocess_tools

---------------------------------------------------------------------------
IN-PROCESS PYTHON: a tool that shells out with `sys.executable` escapes the
environment the preflight bound.
---------------------------------------------------------------------------
Under jac, `sys.executable` IS the jac binary, and the child's module search
path is the runtime closure. That closure does not include the artifact-local
`.jac/pydeps` the preflight installs into, and jac does not honour PYTHONPATH,
so the child cannot be fixed from outside either. Live proof
(court-form-filling): 12 of 12 calls returned `No module named 'pypdf'` with
pypdf sitting in the manifest, installed, and importable in the PARENT — the
artifact bound its environment correctly and then handed the work to a process
that could not see it, so every cell scored 0/5 with the delivery layer and
the argument binding both perfect.

The fix is to stop leaving the interpreter: run the script HERE, where the
dependency already imports, and hand back something shaped like CompletedProcess
so the tool body around it is unchanged.

## probe_manifest

Install-time presence check, in THIS runtime — the same embedded python
that will execute the lowered tool bodies, so find_spec is ground truth
(probing a separate interpreter would be exactly the sys.executable trap).

## preflight_src

The runtime half: `_ENV_MANIFEST` + `_env_preflight()` as a ::py:: block
for the lowered module. Re-probes on the EXECUTION host at run() entry
and BINDS what is missing into the artifact-local `.jac/pydeps` via the
closure's own pip (default on; SIGIL_ENV_AUTOBIND=0 opts out) — the
closure interpreter is the only one these imports resolve in, and pydeps
rejoins sys.path before every probe, so binds persist across runs.
Reports loud (stderr + AGIR_PROGRESS), never raises. "" when there is
nothing to bind.
