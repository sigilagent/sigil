"""ChatGPT as a byLLM model — `by llm()` answered on the user's own ChatGPT plan.

OpenAI's Sign in with ChatGPT has a path built for open-source, locally hosted
apps: the app registers itself during the user's first sign-in (no client secret,
no partner key), and the token it gets back calls the public Responses API at
api.openai.com with usage counted against the user's ChatGPT plan. That is the
whole connection — a link, a sign-in, and it works. Reference:
https://developers.openai.com/siwc/token-sharing-open-source

Two halves live here:

- **The credential.** `build_authorize` / `finish_signin` are the provider's side
  of the browser sign-in (`sigil_oauth` runs the loopback listener between them,
  composed in `sigil_connect`). The result is one 0600 record at
  $SIGIL_HOME/auth/chatgpt.json. Access tokens last an hour and refresh tokens
  rotate, so `access_token()` refreshes under a file lock: the CLI, the daemon
  and every compiled-skill subprocess share the record, and two of them racing a
  rotating refresh token would sign the user out.
- **The model.** A litellm handler under the ``chatgpt`` prefix, the same seam
  ``claude-cc`` uses: any tier named ``chatgpt-plan/<model>`` is one streamed
  Responses request. Bound with ``native_tools: False``, so byLLM carries tools
  and output schemas as prose exactly as it does for claude-cc, and the request
  stays inside what plan usage accepts (``store: false``, ``stream: true``, no
  sampling or output-budget fields — see "Preview limitations" in the docs).

Unlike ``claude-cc`` there is no CLI in the loop: no ~16k-token preamble per
call and no process start, which makes this a reasonable execution tier too.

This module reads only the environment and its own files, never another Sigil
module, because a compiled skill's driver imports it top-level
(`import sigil_chatgpt;`) where the package-relative imports do not resolve.
"""

import from .sigil_chatgpt_py { build_authorize, finish_signin, access_token, auth_status, is_chatgpt, plan_model, set_stream_sink, web_search, install, PROVIDER, ISSUER, AUTHORIZE_URL, ChatGPTError, ChatGPTDropped, creds_path, _write, host_id, _check_id_token, _slug, build_request, _events, consume, resend_waits, with_resends, citations, text_citations, CALLBACK_PATH, USAGE_URL, sign_out }
