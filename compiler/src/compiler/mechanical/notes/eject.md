# eject

## eject_program

`#` opens a comment in jac, so the shebang line is legal source; `env -S`
splits the argument so `./prog.jac task` execs `jac run ./prog.jac task`.

The MCP block arrives after LOWER embedded its own; embed this one too.

## _MCP_SERVE_SRC

One run at a time. A run's state is the module's (step budget, join arrivals,
loop visits, the paths it wrote, what its tools stashed, SIGIL_THINK), and run()
resets it first thing. A call that outlasts SIGIL_CALL_TIMEOUT is answered PARTIAL
and keeps running on its thread; a second tools/call that started a run beside it
reset that state under it. So while a run is pending, the next tools/call waits
for it (up to the call budget again) and answers with that run's result, or BUSY
if it is still going. Either way the new call's own task is not started, and the
reply says so. This is also what the PARTIAL reply promises. stdout stays pointed
at stderr for the whole session: a pending run still prints after its reply went
out, and those prints must not reach the JSON-RPC channel.

The agent's copy (agent/src/compiler/ai/eject.jac) holds the same text; CI compares
the two ejected programs byte for byte.
