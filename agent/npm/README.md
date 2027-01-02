# Sigil agent

**SKILL.md in, a runnable agent out.** The Sigil agent lowers a `SKILL.md` into a
typed AG-IR, hands it to the Sigil compiler, and keeps the compiled skills, your
config and the agent's memory on one graph, so any model (small and local included)
follows the skill by construction. Don't prompt the skill — compile it.

```bash
npm install -g @sigilagent/sigil-agent
```

```bash
sigil-agent compile ./SKILL.md -e agent.jac        # SKILL.md to a standalone agent, end to end
sigil-agent solve "turn report.pdf into clean CSV" # compile on a miss, reuse on a hit
sigil-agent library                                # the compiled skills, with run stats
sigil-agent                                        # chat: the conversational agent over the same graph
```

The compiler alone, AG-IR in and an agent for each target out, is a separate
package: `npm install -g @sigilagent/sigil`.

Docs: [sigilagent.com](https://sigilagent.com) · [github.com/sigilagent/sigil](https://github.com/sigilagent/sigil)

## What this package installs

The agent runs on the native [jac](https://www.jac-lang.org) runtime, not on Node.
This package is a thin launcher: the first time you run `sigil-agent` (and after
each `npm update`), it runs the release's own installer, which

1. installs the jac version this release is pinned to into `~/.local/bin`, if you don't have it,
2. fetches the matching Sigil agent release into `~/.sigil/app`,
3. provisions its runtime dependencies (the LLM backend, the chat REPL).

Your agent's graph lives in `~/.sigil/app`, outside `node_modules`, so upgrading or
reinstalling the npm package never touches it. Nothing needs root.

Requires macOS or Linux with `bash`, `curl` and `git`. The same install is also
available without npm:

```bash
curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install.sh | bash -s -- --agent
```

## Updating and removing

```bash
npm update -g @sigilagent/sigil-agent   # the next `sigil-agent` run upgrades ~/.sigil/app
npm uninstall -g @sigilagent/sigil-agent
rm -rf ~/.sigil                         # also delete the agent, its graph and compiled skills
```

`SIGIL_HOME` moves the agent's state directory (default `~/.sigil`; the app is `$SIGIL_HOME/app`).
