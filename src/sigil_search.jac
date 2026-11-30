"""Web search connections — a search provider connected by a browser sign-in.

`web_search` needs a real search API: keyless engines serve bot challenges, not
results. A pasted key works (Brave, Serper, Firecrawl), but some providers now
offer what ChatGPT and OpenRouter do for models: a link, a sign-in, and it works.
They do it through their hosted MCP server, using the MCP authorization spec:

    1. discover   GET <mcp origin>/.well-known/oauth-protected-resource<path>
                  -> the authorization server -> its OAuth metadata
    2. register   RFC 7591 dynamic client registration: Sigil registers itself
                  as a public native client (no secret) for this loopback
                  redirect, during the user's first sign-in
    3. sign in    authorization code + PKCE S256, with `resource` (RFC 8707)
                  naming the MCP server the token is for
    4. search     JSON-RPC over MCP streamable HTTP, `Authorization: Bearer`

The token is good for that MCP server alone, not the provider's REST API, so the
search itself is an MCP `tools/call`. Each provider is one entry in `SPECS`:
Tavily, Exa, Parallel and Perplexity all publish this flow. Their search tools
differ in shape (`query` + `max_results`, `objective` + `search_queries`, ...),
so the arguments come from the tool's own input schema, saved at sign-in
(`build_args`); `args` in the spec is the fallback when there is none.

Exa's server also answers with no sign-in at all (rate-limited), which is the
floor `web_search` falls back to when nothing else is set up (`search_keyless`).

`sigil_oauth` runs the loopback listener between `build_authorize` and
`finish_signin` (composed in `sigil_connect`). The credential is one 0600 record
at $SIGIL_HOME/auth/search-<id>.json. Refresh tokens may rotate, so refreshing
happens under a file lock shared by every Sigil process.

Serper has no sign-in, only an API key; `search_serper` is its REST call.

Pure stdlib plus httpx, in sigil_search_py.py like `sigil_chatgpt`, and it reads
no other Sigil module.
"""

import from .sigil_search_py { SPECS, discover, build_authorize, finish_signin, signed_in, build_args, search, keyless_on, search_keyless, search_serper, SearchAuthError, creds_path, _write, load_creds, authorize_url, _fresh, access_token, sign_out, auth_status, parse_sse, parse_results, CALLBACK_PATH }
