impl tool_names(source: str) -> list[str] {
    tree = ast.parse(textwrap.dedent(source));
    return [str(n.name) for n in tree.body if isinstance(n, ast.FunctionDef)];
}
