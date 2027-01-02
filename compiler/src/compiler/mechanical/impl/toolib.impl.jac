impl builtin_names -> list[any] {
    return sorted(list(BUILTINS));
}

impl builtin(name: any) -> any {
    return BUILTINS.get(str(name or ""));
}

impl builtin_catalogue -> str {
    rows: list[any] = [
        "STANDARD TOOLS (always available — bind one by using its EXACT name as a",
        "tool name, with `serves:` naming the nodes it lowers; omit `body`/`command`",
        "and the compiler supplies the implementation):",
    ];
    for n in builtin_names() {
        b = dict(BUILTINS[str(n)]);
        args = str(b["sig"]).split("->")[0].strip();
        rows.append("- " + str(n) + args + "  [" + str(b["surface"]) + "]  " + str(b["doc"]));
    }
    return "\n".join(rows);
}
