# sigilc

**The lean Sigil compiler.** Write an agent as one YAML file, an AG-IR. `sigilc`
checks it and lowers it to a program for the agent framework you already run:
Google ADK, the OpenAI Agents SDK or Microsoft Agent Framework.

```bash
npm install -g @sigilagent/sigilc      # or: npx @sigilagent/sigilc <command>
```

```bash
sigilc skill -o SKILL.md                         # hand this file to your coding agent
sigilc check agent.agir                          # names, the gate, then every target
sigilc lower agent.agir --target adk -o out/     # or openai-agents, maf
python out/<name>/agent.py "<task>"
```

`sigilc` makes no model call and opens no network connection. Your own coding agent
(Cursor, Copilot, Gemini, Claude Code) writes the AG-IR; the skill file teaches it
how. In the program `sigilc` emits, a model only fills typed slots and every
transition is a guard evaluated in code.

## What this package installs

`sigilc` is one native binary, not a Node program. This package is a launcher with
no dependencies and no install script. The first time you run `sigilc` it downloads
the binary for your machine from the matching
[GitHub release](https://github.com/sigilagent/sigil/releases), checks it against
the release's SHA-256, and keeps it in `~/.cache/sigilc/<version>/`. That download
is the only network access.

To avoid it, download the binary yourself and point the launcher at it, or use a
mirror:

```bash
SIGILC_BINARY=/opt/tools/sigilc sigilc check agent.agir
SIGILC_DOWNLOAD_BASE=https://mirror.example.com/sigilc/0.8.0 sigilc version
```

The first run of the binary unpacks its runtime into `~/.cache/jac` (about 490 MB,
once).

## Platforms

Linux x86_64 and aarch64 (glibc), macOS on Apple silicon. On Windows, run it inside
WSL, or use the container image, which also covers Intel Macs and Alpine:

```bash
docker run --rm -v "$PWD:/work" ghcr.io/sigilagent/sigilc check agent.agir
```

Docs: [github.com/sigilagent/sigil](https://github.com/sigilagent/sigil) · Apache-2.0
