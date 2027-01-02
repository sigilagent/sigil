# Sigil, the compiler

`sigil` checks an AG-IR and lowers it to a program: for Google ADK, the OpenAI Agents
SDK, Microsoft Agent Framework, or Jac. It makes no model call, opens no connection
and keeps no state, so it can be approved as a build tool.

```bash
curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install.sh | bash
# Windows:  irm https://github.com/sigilagent/sigil/releases/latest/download/install.ps1 | iex
# npm:      npm install -g @sigilagent/sigil

sigil skill -o SKILL.md                      # the file that teaches a coding agent AG-IR
sigil check agent.agir                       # names, the gate, then every target
sigil lower agent.agir --target adk -o out/  # or openai-agents, maf, jac
```

- [Guide](docs/guide.md): installing, the commands, running what it emits, CI.
- [What it does on your machine](docs/security.md): network, model calls, files, and
  how to verify each one.
- [Targets](docs/targets.md): how each AG-IR instruction lowers to each framework.
- [Writing an AG-IR](../docs/reference/writing-ag-ir.md) and the
  [Agent Instruction Set](../docs/reference/ais-spec.md): the language it compiles.
  These are shared with the Sigil agent.

The Sigil agent, in [`../agent/`](../agent/), lifts a `SKILL.md` into an AG-IR with a
model, and calls this compiler to check and lower it.

## Layout

```
jac.toml            the project: neojac version, PyYAML, version number
archwire.jac        the module graph: which module may import what (neojac check enforces it)
skill/SKILL.md      the skill file `sigil skill` prints (embedded at build time)
src/
  sigil_entry.jac     the program's entry: argv to sigil.main
  sigil.jac           the commands: check, lower, targets, skill, version
  sigil_ais.py        the Agent Instruction Set: opcodes, canonical forms
  sigil_agir_yaml.py  reading and writing an AG-IR document
  agir_lib_test.py    their tests (pytest)
  sigil_suite.jac     the test suite (`neojac run sigil_suite`)
  compiler/
    check.jac           structure, the gate, then each target: what `sigil check` reports
    agir_util.py        small readers of an AG-IR, a tool signature or a lowered module
    gate/gates.jac      COMPILE, G4 and G2_OVERLOAD
    mechanical/         the back-end, with no judgment in it
      compiler.jac        AG-IR to one Jac program (transpile_ir)
      eject.jac           a Jac program made runnable (shebang, CLI entry)
      toolib.py           the standard tools a code node binds by name
      envbind.py          a program's environment: its dependency manifest, probe and preflight
      targets.jac         the agent-framework targets, through the Python lowerings:
      agir_lower.py         shared analysis and emitters
      adk_lower.py · openai_agents_lower.py · maf_lower.py   one per framework
      assets/             runtime texts pasted into every emitted program
      targets_test.py · conformance_test.py   the framework tests (pytest)
      toolib_test.py · envbind_test.py        the tool library's and envbind's (pytest)
    conformance/        the cases every backend must agree on
install.sh · install.ps1 · npm/ · docker/   how a release hands it out
docs/               this program's documentation
```

The five shared `.py` modules above (sigil_ais, sigil_agir_yaml, agir_util, toolib,
envbind) are plain Python on purpose: the Sigil agent runs the
same code, as a copy under `agent/src/` that CI holds byte for byte to these
(`.github/scripts/sync-agir-lib.sh --check`). Edit the compiler's, then run the script
without `--check` to copy them over.

## Building and testing

With [neojac](https://github.com/jaseci-labs/neojac) (the version `jac.toml` names):

```bash
neojac install --frozen     # PyYAML, from jac.lock
neojac check                # types, lint and archwire.jac
neojac run sigil_suite      # the test suite
neojac build sigil          # dist/sigil/: the program, for this machine
```

The framework tests need the frameworks and no neojac:

```bash
pip install "google-adk==2.15.1" "openai-agents==0.26.0" "agent-framework==1.26.0" pyyaml pytest
pytest src/compiler/mechanical/targets_test.py src/compiler/mechanical/conformance_test.py
```

CI (`.github/workflows/compiler.yml`) runs all of it on Linux x86_64 and aarch64,
macOS on Apple silicon, and Windows x86_64.
