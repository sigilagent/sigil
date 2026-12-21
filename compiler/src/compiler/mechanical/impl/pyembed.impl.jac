impl _defined_names(src: str) -> list[str] {
    names: list[str] = [];
    try {
        tree: any = ast.parse(src);
        for n in tree.body {
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) {
                names.append(str(n.name));
            } elif isinstance(n, (ast.Assign, ast.AnnAssign)) {
                targets: list[any] = list(n.targets) if isinstance(n, ast.Assign) else [n.target];
                for t in targets {
                    for x in ast.walk(t) {
                        if isinstance(x, ast.Name) {
                            names.append(str(x.id));
                        }
                    }
                }
            }
        }
    } except SyntaxError {
        for m in re.finditer(
            r"(?m)^(?:async\s+)?(?:def|class)\s+(\w+)|^(\w+)\s*(?::[^=\n]*)?=(?!=)", src
        ) {
            names.append(str(m.group(1) or m.group(2)));
        }
    }
    return list(dict.fromkeys(names));
}

impl _py_literal(src: str) -> str {
    body = src if src.endswith("\n") else (src + "\n");
    if "'''" not in body {
        return "r'''" + body + "'''";
    }
    if "\"\"\"" not in body {
        return "r\"\"\"" + body + "\"\"\"";
    }
    esc = body.replace("\\", "\\\\").replace("'''", "\\'\\'\\'");
    return "'''" + esc + "'''";
}

impl _jac_declares(jac: str, name: str) -> bool {
    nm = re.escape(name);
    if re.search(r"\b(?:def|glob|obj|node|walker|edge|enum|class)(?::\w+)?\s+" + nm + r"\b", jac) {
        return True;
    }
    for m in re.finditer(r"import\s+from\s+[\w.]+\s*\{([^}]*)\}", jac) {
        for part in str(m.group(1)).split(",") {
            bits: list[str] = part.strip().split();
            if bits and (bits[len(bits) - 1] == name) {
                return True;
            }
        }
    }
    return bool(re.search(r"\bimport\s+" + nm + r"\s*;", jac));
}

impl embedded_py(module_src: str) -> list[str] {
    out: list[str] = [];
    pat = r"^glob (_PY_[0-9a-f]+): str = (.*?);\nwith entry \{ exec\(compile\(\1,";
    for m in re.finditer(pat, str(module_src), re.M | re.S) {
        out.append(str(ast.literal_eval(m.group(2))));
    }
    return out;
}

impl embed_py_blocks(module_src: str) -> str {
    lines: list[str] = str(module_src).split("\n");
    spans: list[any] = [];
    start = -1;
    for (i, ln) in enumerate(lines) {
        if ln.strip() == _FENCE {
            if start < 0 {
                start = i;
            } else {
                spans.append([start, i]);
                start = -1;
            }
        }
    }
    if not spans {
        return str(module_src);
    }
    inside: set[int] = set();
    for sp in spans {
        for k in range(int(sp[0]), int(sp[1]) + 1) {
            inside.add(k);
        }
    }
    jac_rest = "\n".join([lines[k] for k in range(len(lines)) if k not in inside]);
    out: list[str] = list(lines);
    for sp in reversed(spans) {
        a = int(sp[0]);
        b = int(sp[1]);
        src = "\n".join(lines[a + 1:b]);
        tag = "_PY_" + hashlib.sha1(src.encode("utf-8")).hexdigest()[:10];
        repl: list[str] = [
            "# Python half (tool bodies verbatim, runtime helpers). jac 0.40 removed inline",
            "# Python, so it runs here, in this module's own namespace, as the inline block did.",
            "glob " + tag + ": str = " + _py_literal(src) + ";",
            "with entry { exec(compile("
                + tag
                + ", __file__ + \"#"
                + tag
                + "\", \"exec\"), globals()); }",
        ];
        for nm in _defined_names(src) {
            if nm in _JAC_KEYWORDS {
                continue;
            }
            if _jac_declares(jac_rest, nm) {
                continue;
            }
            repl.append("glob " + nm + ": any = globals()[\"" + nm + "\"];");
        }
        out[a:b + 1] = repl;
    }
    return "\n".join(out);
}
