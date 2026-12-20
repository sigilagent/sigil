# Sigil reference

The reference the agent reads to answer questions about itself. Every file here is
plain markdown — browsable on GitHub, and loaded at runtime by Sigil's `read_docs`
tool, so what you read is exactly what the agent reads.

Ask Sigil in chat ("how does the workspace work?", "what models can I use?", "how do I
schedule a job?") and it answers from these pages. Or read them directly:

| Topic | What it covers |
|---|---|
| [overview](overview.md) | What Sigil is and how a request flows through it |
| [skill-compilation](skill-compilation.md) | The compiler: SKILL.md → AG-IR → runnable agent, the gates, eject |
| [writing-ag-ir](writing-ag-ir.md) | Hand-authoring an AG-IR: the document, the opcodes, carries, tools, the gates |
| [ais-spec](ais-spec.md) | The Agent Instruction Set: the opcodes, operands, calling convention, and conformance rules an AG-IR obeys |
| [configuration](configuration.md) | Every `configure` key and what it does |
| [chat-and-tools](chat-and-tools.md) | Chat mode and the full tool-belt |
| [workspace-and-tools](workspace-and-tools.md) | The workspace, the sandbox switch, the exec gate, and never-timed-out shell jobs |
| [automation-and-cron](automation-and-cron.md) | Scheduling work the agent runs later |
| [ejecting-agents](ejecting-agents.md) | Taking a compiled skill out: one-shot program, or a whole agent |
| [daemon](daemon.md) | Running headless: the background scheduler, one graph, start-at-login |
| [windows](windows.md) | Running on Windows: the Docker and WSL2 pathways, paths, memory, updating |
| [channels](channels.md) | Connecting Discord / Telegram / WhatsApp / Slack |
| [memory-and-skills](memory-and-skills.md) | Durable memory and the compiled-skill library |
| [connections](connections.md) | Connecting a model: ChatGPT sign-in, Claude Code, OpenRouter, Ollama, API keys, and the setup that requires one |
| [models](models.md) | Model tiers, aliases, fallbacks, and providers |
| [claude-code](claude-code.md) | Running on your Claude Code CLI, and serving compiled skills to it — setup, costs, limits |

The compiler, `sigil`, has its own pages in [`compiler/docs/`](../../compiler/docs/):
[the guide](../../compiler/docs/guide.md) (install, the commands, running what it
emits), [what it does on your machine](../../compiler/docs/security.md), and
[the targets](../../compiler/docs/targets.md) (how each AG-IR instruction lowers to
Google ADK, the OpenAI Agents SDK and Microsoft Agent Framework).

From the CLI: `sigil-agent docs` lists topics, `sigil-agent docs <topic>` prints one. In the chat
REPL: `/docs` and `/docs <topic>`.
