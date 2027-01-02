"""Claude Code as a byLLM model — `by llm()` answered by the local `claude` CLI.

byLLM routes every `by llm()` point through ``litellm.completion`` /
``acompletion``, and litellm lets you own a provider prefix outright
(``litellm.custom_provider_map``). That is the whole seam: register a handler
under the ``claude-cc`` prefix and any Sigil tier named ``claude-cc/<alias>``
is answered by a headless ``claude -p`` run — the user's own Claude Code
subscription, no ANTHROPIC_API_KEY, no proxy, no second auth.

    SIGIL_FRONTIER=claude-cc/opus  SIGIL_SMALL=claude-cc/haiku  sigil-agent chat

Text in, text out is enough for *every* byLLM shape, including typed returns
and tool use, because byLLM already carries both over plain prose when a model
declares no native tool support: ``inject_schema_hint`` appends the output JSON
schema to the prompt and ``mt_run.parse_response`` parses it back, and
``inject_tool_hint`` renders the tool list into the system prompt with a
``<tool_call>{...}</tool_call>`` protocol that ``recover_tool_calls`` reads back
out of the reply. So `sigil.model_for` binds these tiers with
``config={"native_tools": False}`` and this handler never has to synthesize an
OpenAI tool-call envelope.

Cost note: a ``claude -p`` run always ships Claude Code's own ~16k-token tool
preamble, whatever flags you pass. Every call here is therefore ~16k cached
input tokens heavier than the same call made against the Anthropic API. The
prompt below is a *fixed* string and the transcript goes on stdin precisely so
that preamble stays byte-identical between calls and is served from the prompt
cache.

Like ``sigil_observe``, this is pure Python-runtime manipulation — subclassing a
third-party base class and mutating module globals — so the body is Python, in
sigil_claude_cc_py.py; ``install`` / ``is_claude_cc`` stay module symbols
importable from Jac (``import from .sigil_claude_cc { install }``).
"""

import from .sigil_claude_cc_py { ClaudeCCError, is_claude_cc, auth_status, set_stream_sink, AUTHOR, agent_run, available, web_search, install, _env_seconds, _timeout, _agent_timeout, _env, _alias, _render, _argv, _stream_flags, _feed, _parse, _response, FIXER, _SEARCH_AGENT, _search_timeout, _json_array }
