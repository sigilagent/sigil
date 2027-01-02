# sigil

**Sigil, the agent compiler.** Write an agent as one YAML file, an AG-IR. `sigil`
checks it and lowers it to a program for the agent framework you already run:
Google ADK, the OpenAI Agents SDK or Microsoft Agent Framework.

```bash
npm install -g @sigilagent/sigil      # or: npx @sigilagent/sigil <command>
```

```bash
sigil skill -o SKILL.md                         # hand this file to your coding agent
sigil check agent.agir                          # names, the gate, then every target
sigil lower agent.agir --target adk -o out/     # or openai-agents, maf
python out/<name>/agent.py "<task>"
```

`sigil` makes no model call and opens no network connection. Your own coding agent
(Cursor, Copilot, Gemini, Claude Code) writes the AG-IR; the skill file teaches it
how. In the program `sigil` emits, a model only fills typed slots and every
transition is a guard evaluated in code.

## What this package installs

`sigil` is a native program, not a Node one. This package is a launcher with no
dependencies and no install script. The first time you run `sigil` it downloads the
build for your machine from the matching
[GitHub release](https://github.com/sigilagent/sigil/releases) (about 20 MB), checks
it against the release's SHA-256, and unpacks it into `~/.cache/sigil/<version>/`
(`%LOCALAPPDATA%\sigil\<version>\` on Windows). That download is the only network
access.

To avoid it, unpack a build yourself and point the launcher at it, or use a mirror:

```bash
SIGIL_COMPILER_BINARY=/opt/tools/sigil/sigil sigil check agent.agir
SIGIL_COMPILER_DOWNLOAD_BASE=https://mirror.example.com/sigil/0.8.0 sigil version
```

## Platforms

Linux x86_64 and aarch64 (glibc), macOS on Apple silicon, and Windows x86_64 (arm64
Windows runs it under emulation). The container image covers Intel Macs and Alpine:

```bash
docker run --rm -v "$PWD:/work" ghcr.io/sigilagent/sigil check agent.agir
```

Docs: [github.com/sigilagent/sigil](https://github.com/sigilagent/sigil)
