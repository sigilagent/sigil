"""Python half of sigil_skill_tools.jac.

This was an inline ::py:: block inside `_make_tool` until jac 0.40 removed inline
Python. The closure needs Python's function attributes, so it is built here, and the
Jac side passes in what the closure used to read from its enclosing scope.
"""


def make_runner(run, name, description):
    """A `task -> str` function byLLM can offer as a tool.

    byLLM reads a tool's name from `func.__name__`, its description from
    `_jac_semstr`, and its parameter docs from `_jac_semstr_inner`: the same three
    things a `sem` block sets on a static tool, set here on a closure instead.
    `run(task)` does the work.
    """

    def _runner(task: str = "") -> str:
        return run(task)

    _runner.__name__ = name
    _runner.__qualname__ = name
    _runner.__annotations__ = {"task": str, "return": str}
    _runner.__doc__ = description
    _runner._jac_semstr = description
    _runner._jac_semstr_inner = {
        "task": "The task to run this skill on, in plain language. "
                "Leave empty to run it on what it is for.",
    }
    return _runner
