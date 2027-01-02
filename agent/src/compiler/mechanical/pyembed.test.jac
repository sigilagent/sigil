"""embed_py_blocks: inline-Python fences in, jac >= 0.40 source out."""

glob _MOD: str = "\n".join([
    "import from jaclang.byllm.lib { Model }",
    "def jac_side(x: int) -> int { return x; }",
    "::py::",
    "import re as _re",
    "def _helper(s):",
    "    return _re.findall(r\"\\d+\", s)",
    "LIMIT = 3",
    "def jac_side(x):",
    "    return x",
    "def Model():",
    "    return None",
    "def visit():",
    "    return 1",
    "::py::",
    "with entry { print(_helper(\"a1\"), LIMIT); }"
]);

test "a module with no fences comes back unchanged" {
    src = "def f() -> int { return 1; }\n";
    assert embed_py_blocks(src) == src;
    assert embedded_py(src) == [];
}

test "no fence survives, and the Python reads back byte for byte" {
    out = embed_py_blocks(_MOD);
    assert "::py::" not in [ln.strip() for ln in out.split("\n")];
    py: list[str] = embedded_py(out);
    assert len(py) == 1;
    assert py[0] == "\n".join(_MOD.split("\n")[3:13]) + "\n", repr(py[0]);
    assert "exec(compile(" in out;
    assert "globals());" in out;
}

test "each name the block defines is bound, except names Jac owns" {
    out = embed_py_blocks(_MOD);
    assert "glob _helper: any = globals()[\"_helper\"];" in out;
    assert "glob LIMIT: any = globals()[\"LIMIT\"];" in out;
    # declared by the Jac half, imported by it, or a Jac keyword: never rebound
    assert "glob jac_side:" not in out;
    assert "glob Model:" not in out;
    assert "glob visit:" not in out;
}

test "sources holding either quote style still read back exactly" {
    for body in ["x = '''a'''\ny = r\"\\n\"", "x = \"\"\"a\"\"\"\ny = 'b'",
                 "x = '''a'''\ny = \"\"\"b\\d\"\"\"\nz = ''''''", "q = '\nr = \"\"\"''\"\"\""] {
        out = embed_py_blocks("::py::\n" + body + "\n::py::\n");
        assert embedded_py(out) == [body + "\n"], repr(embedded_py(out));
        # line for line, never collapsed onto one line
        assert len(out.split("\n")) >= len(body.split("\n")) + 2, out;
    }
}

test "a second pass embeds a later block without touching the first" {
    once = embed_py_blocks(_MOD);
    twice = embed_py_blocks(once + "\n::py::\ndef _late():\n    return 2\n::py::\n");
    py: list[str] = embedded_py(twice);
    assert len(py) == 2;
    assert py[1] == "def _late():\n    return 2\n";
    assert twice.count("glob _helper: any") == 1;
    assert "glob _late: any = globals()[\"_late\"];" in twice;
    tags: list[str] = [ln.split(":")[0] for ln in twice.split("\n") if ln.startswith("glob _PY_")];
    assert len(set(tags)) == 2, str(tags);
}
