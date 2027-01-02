impl _j(sep: str, items: any) -> str {
    return sep.join([str(x) for x in items]);
}

impl _relax_line(line: str) -> str {
    ln = re.sub(r"(\S):\{", r"\1: {", line);
    m: any = re.match(r"^(\s*[\w\".\-]+\s*):\s*\{(.*)\}\s*$", ln);
    if not m {
        return ln;
    }
    head = str(m.group(1));
    inner = str(m.group(2));
    try {
        yaml.safe_load("{" + inner + "}");
        return ln;
    } except Exception {}
    parts: any = re.split(r",(?=\s*[\w\"]+\s*:)", inner);
    fixed: list[any] = [];
    for p in parts {
        if ":" not in p {
            fixed.append(p.strip());
            continue;
        }
        kv: any = p.partition(":");
        k = str(kv[0]).strip();
        v = str(kv[2]).strip();
        if v and (v[0] not in "\"'[{") {
            v = "'" + v.replace("'", "''") + "'";
        }
        fixed.append(f"{k}: {v}");
    }
    joined = _j(", ", fixed);
    return f"{head}: {{ {joined} }}";
}

impl relax(text: str) -> str {
    return _j("\n", [_relax_line(l) for l in text.splitlines()]);
}

impl quote_colon_scalars(text: str) -> str {
    out: list[any] = [];
    block_indent: int = -1;
    for line in text.splitlines() {
        stripped = line.lstrip();
        indent = len(line) - len(stripped);
        if block_indent >= 0 {
            if (stripped == "") or (indent > block_indent) {
                out.append(line);
                continue;
            }
            block_indent = -1;
        }
        mb: any = re.match(r"^(\s*)(?:-\s+)?[\w\"'.\-]+:\s*[|>][0-9+-]*\s*$", line);
        if mb {
            block_indent = len(str(mb.group(1)));
            out.append(line);
            continue;
        }
        mm: any = re.match(r"^(\s*(?:-\s+)?[\w\"'.\-]+):[ \t]+(\S.*?)[ \t]*$", line);
        if not mm {
            out.append(line);
            continue;
        }
        head = str(mm.group(1));
        val = str(mm.group(2));
        if (val[0] in "\"'[{&*!") or (not re.search(r":(?:\s|$)", val)) {
            out.append(line);
            continue;
        }
        out.append(head + ": '" + val.replace("'", "''") + "'");
    }
    return _j("\n", out);
}

impl split_document(text: str) -> list[any] {
    s = str(text or "").strip();
    if s.startswith("```") {
        nl = s.find("\n");
        s = s[nl + 1:] if nl != -1 else "";
        c = s.rstrip();
        if c.endswith("```") {
            s = c[:c.rfind("```")];
        }
    }
    if s.lstrip().startswith("---") {
        t = s.lstrip();
        end = t.find("\n---", 3);
        if end != -1 {
            return [t[3:end], t[end + 4:]];
        }
    }
    return ["", s];
}

impl load_agir(text: str) -> dict[str, any] {
    parts = split_document(text);
    blank: dict[any, any] = {};
    fm: any = {};
    if str(parts[0]).strip() {
        try {
            fm = yaml.safe_load(str(parts[0])) or blank;
        } except Exception {
            fm = {};
        }
    }
    relaxed = relax(str(parts[1]));
    ir: any = {};
    try {
        ir = yaml.safe_load(relaxed) or blank;
    } except Exception {
        try {
            ir = yaml.safe_load(quote_colon_scalars(relaxed)) or blank;
        } except Exception {
            ir = {};
        }
    }
    if not isinstance(ir, dict) {
        ir = {};
    }
    if "_frontmatter" not in ir {
        ir["_frontmatter"] = fm;
    }
    edges = ir.get("edges");
    if isinstance(edges, list) {
        for e in edges {
            if isinstance(e, dict) and (not e.get("guard")) and e.get("when") {
                e["guard"] = e.get("when");
            }
        }
    }
    ir["_ais_notes"] = canonicalize_ais(ir);
    return ir;
}

impl _block_str(dumper: any, data: any) -> any {
    s = str(data);
    if ("\n" in s) and ("\r" not in s) {
        return dumper.represent_scalar("tag:yaml.org,2002:str", s, style="|");
    }
    return dumper.represent_scalar("tag:yaml.org,2002:str", s);
}

impl dump_agir(ir: any, block_scalars: bool = True) -> str {
    if not isinstance(ir, dict) {
        return "";
    }
    dumper = _BlockDumper if block_scalars else yaml.SafeDumper;
    fm = ir.get("_frontmatter") if isinstance(ir.get("_frontmatter"), dict) else {};
    body: dict[str, any] = {};
    for k in ir {
        if not str(k).startswith("_") {
            body[k] = ir[k];
        }
    }
    out = str(
        yaml.dump(
            body, Dumper=dumper, sort_keys=False, allow_unicode=True, default_flow_style=False
        ),
    );
    if fm {
        out = (
            "---\n"
            + str(
                yaml.dump(
                    fm, Dumper=dumper, sort_keys=False, allow_unicode=True, default_flow_style=False
                ),
            )
            + "---\n"
            + out
        );
    }
    return out;
}

impl strict_parses(text: str) -> bool {
    parts = split_document(str(text or ""));
    try {
        yaml.safe_load(str(parts[1]));
        return True;
    } except Exception {
        return False;
    }
}
