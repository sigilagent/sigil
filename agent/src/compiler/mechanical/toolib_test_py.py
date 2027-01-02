"""Python half of toolib.test.jac.

This was an inline ::py:: block until jac 0.40 removed inline Python; it moved
here verbatim and the .jac module imports what it uses."""

import os as _os


def _rt_text():
    here = _os.path.dirname(_os.path.abspath(__file__))
    return open(_os.path.join(here, "..", "..", "..", "..", "compiler", "src", "compiler", "mechanical", "assets", "osp_runtime.py.txt")).read()
