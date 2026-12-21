"""Regression tests for the compiled-run report convention.

The bug: `_exec_script` discarded the authored script's stdout and returned the
script path, so a run's report was a filename (e.g. `op.py`) instead of the answer —
every skill silently scored 0 on grounded eval. These lock in the fix: stdout is
captured, `_artifact_text` surfaces text CONTENT, and binary artifacts stay as paths.
Run with `jac test report_fix_tests.jac`.
"""

import from .report_fix_tests_py { _asset_checks, _tui_checks }

test "run report surfaces printed CONTENT, not the script path" {
    r = _asset_checks();
    assert "alice@acme.io" in r["stdout_text"], f"got: {r['stdout_text']}";
    assert "bob@globex.com" in r["stdout_text"];
    assert "team@initech.co" in r["stdout_text"];
    assert "op.py" not in r["stdout_text"];
}

test "artifact_text passes non-paths through and keeps binaries as a path ref" {
    r = _asset_checks();
    assert r["passthrough"] == "plain string, not a path";
    assert "chart.png" in r["binref"];
    assert "bytes" in r["binref"];
}

test "artifact TUI: forced-on renders banner, node path, and outcome" {
    r = _tui_checks();
    assert "csv-extractor" in r["on"];
    assert "parse" in r["on"] and "emit" in r["on"];
    assert "out.csv" in r["on"];
    assert chr(27) in r["on"];   # ANSI styling present
}

test "artifact TUI: forced-off keeps the batch contract byte-silent" {
    r = _tui_checks();
    assert r["off"] == "";
}

test "artifact TUI: a terminal asks HIL questions inline" {
    r = _tui_checks();
    assert r["hil_answer"] == "blue, please";
    assert "Which color?" in r["hil_prompt"];
}
