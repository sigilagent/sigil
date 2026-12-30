"""The conformance suite's cases and harness, from the compiler.

The cases, and conformance.py that reads and judges them, live once:
compiler/src/compiler/conformance/ at the repository root. Every backend is held
to them there, the compiler's four and the agent's Jac lowering alike. This loads
that module for the agent's runner (src/conformance_tests.jac), so the agent keeps
no copy that could drift from it. SIGIL_CONFORMANCE_DIR points somewhere else.
"""

import importlib
import os
import sys

DIR = os.environ.get("SIGIL_CONFORMANCE_DIR") or os.path.join(
    os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
    "compiler", "src", "compiler", "conformance")

_path = os.path.join(DIR, "conformance.py")
if not os.path.isfile(_path):
    raise ImportError(
        "the conformance suite is not here: " + _path + " (it is the compiler's; run the "
        "agent's tests from the repository, or set SIGIL_CONFORMANCE_DIR)")
if DIR not in sys.path:
    sys.path.insert(0, DIR)
_mod = importlib.import_module("conformance")

load_cases = _mod.load_cases
prepare = _mod.prepare
expected = _mod.expected
compare = _mod.compare
verdict = _mod.verdict
write_inputs = _mod.write_inputs
jac_env = _mod.jac_env
jac_collect = _mod.jac_collect
jac_log = _mod.jac_log
JAC_DRIVER = _mod.JAC_DRIVER
find = _mod.find
CRASHED = _mod.CRASHED
