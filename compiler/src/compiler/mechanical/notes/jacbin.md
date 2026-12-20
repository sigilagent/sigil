# jacbin

## sealed

True inside a `jac build --as binary` artifact (the launcher exports where the
sealed app image sits in the executable).

## _embedded

The runtime's own interpreter + jaclang, as (argv prefix, PYTHONPATH), or ([], "")
when this process is not running on a bundled jac runtime.

## jac_command

The command that runs jac, as (argv prefix, environment for the child). Append
the verb and its arguments: `argv + ["check", path]`. ([], {}) means no jac can
be run from here. $SIGIL_JAC always wins. A sealed binary then prefers its own
runtime; everything else prefers the installed jac and falls back to the runtime.

The child is plain jac, not this app: without these it would try to run
the sealed image out of the interpreter's own file.
