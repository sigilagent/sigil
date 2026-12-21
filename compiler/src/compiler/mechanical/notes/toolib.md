# toolib

## BUILTINS

Each entry: sig (canonical — used INSTEAD of the author's, so the body's
parameter names always match), surface, doc, and a self-contained body.

Messages the user over a channel Sigil has connected (WhatsApp, Telegram,
Slack, Discord). Sigil hands a run its channels in SIGIL_CHANNELS and the
way back to itself in SIGIL_ENTRY / SIGIL_PROJECT / SIGIL_JAC; the send is
a short `channel send` through that Sigil, so the token never enters the
run and the message lands in the channel's history like any other. With no
Sigil around (an ejected program, a bench harness) it says so instead of
pretending. At most SIGIL_SEND_LIMIT (default 5) messages per run.

## builtin

The definition for `name`, or None. Matched on the exact name, the same way
the contract already tells the author to bind a registered MCP tool.

## builtin_catalogue

The author-facing listing. Without this the frontier has no idea these
exist and hand-writes a body for every mundane step — or leaves the node
unserved, which is a failed compile.
