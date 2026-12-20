# Models

Sigil uses four model **tiers**, each configured on the graph and rebound on every run:

| Tier | Role | Key |
|---|---|---|
| `chat` | user-facing conversation + sub-agents | `chat_model` (falls back to `frontier`) |
| `frontier` | compiles new skills | `frontier_model` |
| `small` | executes compiled skills | `small_model` |
| `router` | routes a task to a skill | `router_model` (falls back to `small`) |

The division of labor: the strong model is what you talk to. Chat is the user-facing
surface and has no compiled procedure to lean on, so `chat` (and `frontier`, which
authors skills) should be a strong model. The cheap model (`small`) is reserved for
*executing* an already-compiled skill — a structured procedure it just follows — and
for routing. That's the whole thesis: pay the strong model to think and to build harnesses;
let the cheap model ride them.

Set one with `configure <tier>_model <name>`, `sigil-agent models set <tier> <name>`, or
`/model <tier> <name>` in chat. `sigil-agent setup` sets all four from what you have
connected; see [connections](connections.md).

## Model names

Model names are litellm strings (via byLLM), so every provider litellm supports works:

| Provider | Example name | Auth (`sigil-agent connect …`) |
|---|---|---|
| ChatGPT plan | `chatgpt-plan/default`, `chatgpt-plan/<model>` | `chatgpt`: browser sign-in, no key |
| Claude Code CLI | `claude-cc/opus` | `claude-code`: your Claude Code login, no key |
| OpenRouter | `openrouter/openrouter/auto` | `openrouter`: browser sign-in, Sigil gets a key |
| Ollama (local) | `ollama_chat/qwen3:8b` | `ollama`: none, local daemon |
| Ollama cloud models | `ollama_chat/glm-5.3:cloud` | `ollama signin`: the local daemon, signed in |
| Ollama Cloud API | `ollama-cloud/glm-5.3` | `ollama-cloud`: `OLLAMA_API_KEY`, no local Ollama |
| OpenAI | `openai/gpt-5`, `gpt-4o-mini` | `openai`: `OPENAI_API_KEY` |
| Anthropic | `anthropic/claude-sonnet-5-5` | `anthropic`: `ANTHROPIC_API_KEY` |
| Google | `gemini/gemini-2.5-flash` | `gemini`: `GEMINI_API_KEY` |

Every tier needs a connection behind it, and `sigil-agent connections` shows which do.
The small and chat tiers can be fully local.
A weaker chat model tends to over-reach for tools — if chat behaves oddly, try a
stronger `chat_model`.

litellm itself is provisioned by `jac install`, from the `llm` capability that jac's
config resolver switches on when it sees the top-level `[byllm]` table in `jac.toml`
(it stopped being bundled in the runtime closure in jac 0.36). If every model call
fails identically — regardless of tier, provider or key — that section is what to
check; `install.sh` verifies it, and `jac install --plan` should list `litellm`.

## No key at all

Three routes need no API key: sign in with ChatGPT, the Claude Code CLI, and a
local Ollama. [connections](connections.md) covers all of them. The rest of this
section is the Claude Code route's global switch.

### Your Claude Code CLI

`--claude` puts every tier on the Claude Code CLI you already have installed, using
your own subscription instead of a provider key:

```bash
sigil-agent --claude compile ./SKILL.md
```

Full details, costs and limits: [claude-code](claude-code.md).

## Aliases and fallbacks

```bash
sigil-agent models list                          # tiers, aliases, fallback chains
sigil-agent models alias fast gpt-4o-mini        # friendly name -> model
sigil-agent models fallback chat gpt-4o-mini,ollama_chat/qwen3:8b   # failover chain
```

A tier with a fallback chain is bound to a byLLM `ModelPool` (`strategy="fallback"`) that
fails over primary → fallbacks.

## Web search providers

Open-web search (`web_search`) is not an LLM tier. Sigil tries these routes, in order:

1. **A signed-in search provider.** `sigil-agent connect tavily`, `exa`, `parallel` or
   `perplexity` is a browser sign-in with no key. See
   [connections](connections.md#web-search).
2. **Brave.** `BRAVE_API_KEY` (free tier at brave.com/search/api)
3. **Serper.** `SERPER_API_KEY`, for Google results (`sigil-agent connect serper`)
4. **Firecrawl.** `FIRECRAWL_API_KEY`
5. **ChatGPT's own web search.** Used only when a tier runs on your ChatGPT plan;
   each search counts against that plan.
6. **Claude Code's own WebSearch.** No key, but only in claude mode (`sigil-agent --claude …`)
7. **Exa with no account.** The last resort: rate-limited, but it needs nothing.

A sign-in comes first because you connected it for exactly this. A direct search API
is faster and cheaper than a model turn, which is why the keyed providers come next.
A subscription comes next only when the tiers already run on it, so a search never
spends a plan you did not point Sigil at. The Claude Code route means claude mode
needs no second signup:
the machine already has a search-capable agent you are paying for. See
[claude-code](claude-code.md#web-search-without-a-key).

With none of these, `web_search` returns setup guidance; `web_fetch` still works on
any public URL, including keyless JSON APIs like GitHub's.
