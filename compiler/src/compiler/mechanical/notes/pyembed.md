# pyembed

## _defined_names

Top-level names a Python source defines: functions, classes, assignments.

Emitters stub out a tool body that does not parse, so a whole block that
does not parse should not happen. If it does, fall back to the names a
line scan finds: the module still type-checks, and the exec raises the
real SyntaxError, naming the line, the first time the agent loads.

## _py_literal

The source as a Jac string literal that reads back byte for byte, one source
line per literal line so the agent file stays readable. A raw triple-quoted
string is the first choice (regex backslashes stay as written). When the source
holds both delimiters, as a tool body with ''' beside the runtime's """
docstrings does, it is a plain ''' string with backslashes doubled and each '
of a ''' run escaped: still line for line, never one enormous line.

## _JAC_KEYWORDS

Jac-only keywords. A Python helper may use one as a name, but a bare
`glob <keyword>: any` does not parse, and generated Jac never refers to a helper
by an escaped keyword, so such a name is left unbound.

## _jac_declares

Names the Jac text itself declares or imports; binding one again would clash.

## embedded_py

The Python sources embedded in a lowered module, in order: what tests (and
anything else that used to split on the fence) read the Python half through.

## embed_py_blocks

The Jac half: everything outside the blocks, read for the names it declares.

Every name the block defines is bound, not only those the Jac half uses
now: eject appends Jac (its __main__ shim) after LOWER has already run.
