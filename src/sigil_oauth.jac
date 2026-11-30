"""Browser sign-in plumbing shared by every provider that connects through a link.

A connection that "gives you a link, you sign in, it works" is the same three
moves whichever provider is on the other end: start a one-shot listener on a
loopback port, send the browser to the provider's authorize page with that port
as the callback, and trade the code the browser comes back with for a credential.
The provider-specific parts are the URL and the trade (`sigil_chatgpt`,
`sigil_connect` for OpenRouter); this module is everything else.

    url, ctx = build(redirect_uri)        # provider: the authorize URL
    params   = <browser returns here>     # this module: the loopback listener
    result   = finish(params, ctx)        # provider: code -> credential

`browser_flow` runs that in the foreground for the CLI. `start_flow` runs it on a
thread and records its progress in a file under $SIGIL_HOME/auth/flows, so the
Observatory can open the link in a tab and poll for the outcome from whichever
request happens to ask.

The page the browser lands on waits for `finish` before it renders, so it says
whether the sign-in actually completed — not merely that a code arrived.

Pure stdlib, in sigil_oauth_py.py like the other runtime-manipulation modules:
an HTTP server and a thread are Python objects first.
"""

import from .sigil_oauth_py { OAuthError, random_token, pkce_pair, browser_flow, start_flow, flow_status, write_private, read_json }
