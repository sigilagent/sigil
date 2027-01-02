# The agent's skill compiler — two halves

The SKILL-compilation pipeline (`SKILL.md → agent.ir → agent.jac`) split as a
classic compiler:

```
src/compiler/
  check.jac          gate_report: the compiler's gate verdict on one AG-IR text,
                     shared by `sigil-agent gate` and the Studio editor
  agir_util.py       small readers of an AG-IR, a tool signature or a lowered module
  mechanical/        what the lift needs around lowering (lowering itself is the compiler's)
    envbind.py         a module's environment: its dependency manifest and probe
    toolib.py          the builtin tools a code node may bind by name
    concurrency.jac    G6_PAR: the stages and fan-outs the typed dataflow allows
    cookbook.jac       the golden AG-IR cookbook, each one held to COMPILE and G4
  ai/                the LIFT front-end — authors the AG-IR under a faithfulness constraint
    lift_types.jac     Rule / RuleSet / verdicts — the typed vocabulary
    ir_views.jac       the four AG-IR views (nodes/edges, carries, residency, tools, HIL)
    spec_loop.jac      Stage 1: SKILL.md -> frozen RuleSet (the convergence loop)
    workflow.jac       Stage 2: the WorkFlow spine (CFG view) + its code validator
    flows.jac          Stage 3: IO/Context/Knowledge/HIL flows — flow/wait PARALLEL fan-out
    assemble.jac       Stage 4: the rule-id join + reflexive 5d -> AG-IR YAML
    gates.jac          the paper's checks G1–G6 (G5 standalone, G2 STRUCT-COV, constraints, …);
                       COMPILE and G4 read the compiler's verdict
    eject.jac          `compile -e`: the compiler's program written out, the skill's files beside it
    autofix.jac        mechanical fix-forward: lanes / pointer inlining / hollow re-own / canonicalize
    repair.jac         per-error-class repair (view repair + scoped repair_ir loop)
    report.jac         severity classification · status (failed|degraded|fixed|clean) · explain
    lift.jac           the public entrypoint: lift(skill, name, skill_dir) -> LiftResult
```

`agir_util.py`, `mechanical/envbind.py` and `mechanical/toolib.py`, with
`src/sigil_ais.py` and `src/sigil_agir_yaml.py`, are copies of the compiler's modules of the same names
(compiler/src/), held to them byte for byte by `.github/scripts/sync-agir-lib.sh
--check` in CI. Edit the compiler's and run the script to copy them here.

The compiler, `sigil` (`check` and `lower` over an AG-IR that already exists, with
no model call), is its own program: `compiler/` at the repository root. It alone
lowers, to Jac and to the agent frameworks (Google ADK, the OpenAI Agents SDK,
Microsoft Agent Framework); the agent keeps no copy of any back-end. Everything goes
through src/sigil_compiler.jac. The lift gates each candidate with `sigil check
--gate --json` (`gate_verdict`, one process per new document; a repeat is answered
from a cache): COMPILE, G4 and G2_OVERLOAD each report on their own, with the
lowered module and the carry types G4 would declare. Where it needs the module
alone it asks `sigil lower --target jac --module` (`jac_module`). What it hands a
person, a Jac program (`compile -e`) or a framework target (`sigil-agent lower`,
`compile --target`), is the compiler's output as it is.

Wiring: there is ONE compile pathway. `sigil-agent compile` and `sigil-agent register-skill
<SKILL.md>` both run `compile_skill` (raise2 by default; `SIGIL_FRONTEND=legacy|staged`
selects the older front-ends), and `sigil-agent relearn` recompiles a skill's stored
source through the same engine at a bumped version.

**The raise contract is the paper's validate-and-repair loop.** A lift fails when
no runnable module exists (COMPILE rejects the IR after the whole repair ladder)
or when an error finding survives that ladder (`SIGIL_GATE_FAIL_ON_ERROR=0` keeps
such a module) — and a failure raises the `explain()` note (what failed, what the
ladder tried, the next concrete step), never a bare error. Everything else
persists: mechanical autofixes land first (each re-gated through COMPILE),
scoped model repair second, faithful degradation third, and whatever remains
rides `LiftResult.findings` as typed `{gate, severity, message}` entries —
errors are runtime crashes / violated mandates (G2_ARTIFACT/G3_HIL/G6_PAR/G4), warnings are
faithfulness audits (G5/G2/G6_ENV/spec/spine/assemble). `--strict` / `SIGIL_STRICT=1`
also fails on warnings, for CI.

The first-class entry is the CLI:

```bash
sigil-agent compile ./SKILL.md                 # gated AI lift -> TaskGraph on the graph
sigil-agent compile ./SKILL.md -e agent.jac    # ...and EJECT one runnable program:
./agent.jac "extract the tables"         #    shebang'd, self-contained, executable
SIGIL_MODEL=ollama_chat/qwen3:8b ./agent.jac "..."   # pick the execution model
```

`eject.jac` writes the compiler's program for the compiled AG-IR (`sigil lower
--target jac`: the module, which already embeds the full runtime helper library,
with a `jac run` shebang, a CLI shim and an MCP server) — one file, no sigil, no
session, no graph needed to run it. The AG-IR provenance stays on the graph.

**Authored AG-IR is TEXT, and text can be malformed.** The staged front-end
emitted *data* (`yaml.safe_dump`) and so was well-formed by construction; the
direct author writes the document itself, and a real shipped IR in this repo
carries `pdftotext_command:{ type: str, ... }` — a column-aligned key that
swallowed the space after its colon. It compiles only because `load_agir`
relaxes, and `load_agir` never raises, so nothing downstream ever says the
persisted provenance is not actually YAML.

`autofix.canonicalize_ir` is the rung that closes this: it fires ONLY when the
document needed the relaxer, and it refuses unless the lowered module is
byte-identical — the relaxer already understood the text, so an identical module
is the proof that the canonical reading is the reading the compiler was going to
use anyway. Measured at 1 in 8 fresh compiles; the other 7 are returned untouched.

**The mechanical half** lowers an AG-IR exactly as written — every IR construct
has one Jac form; if lowering ever needs a judgment call, the IR was
underspecified and the *front-end* is at fault.

**The AI half** is where judgment lives, structured so it cannot silently drift:

- **The Spec loop** (`spec_loop.jac`): *the model proposes, code disposes.*
  A frontier slot extracts candidate rules; a deterministic grounding check
  drops any rule whose quote is not verbatim in the skill (anti-hallucination —
  the loop can never declare victory over an ungrounded spec); three coverage
  critics hunt for dropped obligations, self-filtered by the same grounding
  check; a code audit catches modality drift and conditional-inflation. Loops
  until sound ∧ complete ∧ no-drift (with dry-detection + a hard cap), then
  freezes the RuleSet — the anchor every later stage is audited against.
- **The gates** (`gates.jac`): typed, routed verdicts — never a silent success.
  COMPILE (the compiler's: it lowers a candidate IR, type-checks the module with
  `jac check` and rejects empty lowerings) and G4 come from `sigil check --gate`;
  the remaining gates (standalone / C1 /
  determinization / STRUCT-COV / grounding-integrity) land beside it.

Architecture + the finding→design rationale: `agentic-voodoo/docs/agir-lift-harness.md`.

Tests: `jac test src/compiler/ai/spec_loop.jac` (MockLLM-driven convergence) and
`jac test src/compiler/ai/gates.jac` (live compile-oracle round-trip).
