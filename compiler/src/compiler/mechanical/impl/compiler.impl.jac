impl _user_slot_budget -> int {
    env = str(os.environ.get("SIGIL_SLOT_BUDGET", "")).strip();
    return int(env) if (env.isdigit() and (int(env) > 0)) else 0;
}

impl _slot_budget(ret: str, types: any) -> int {
    env = str(os.environ.get("SIGIL_SLOT_BUDGET", "")).strip().lower();
    if env in ["0", "off", "false", "no"] {
        return 0;
    }
    r = str(ret).strip();
    if r in ["bool", "int", "float"] {
        return int(BUDGET_BY_KIND[r]);
    }
    if r.startswith("list[") or (r == "list") {
        return int(BUDGET_BY_KIND["list"]);
    }
    if r.startswith("dict[") or (r == "dict") {
        return int(BUDGET_BY_KIND["obj"]);
    }
    if r in types {
        k = str(types[r].get("kind") or "");
        if k == "enum" {
            return int(BUDGET_BY_KIND["enum"]);
        }
        if k == "object" {
            return int(BUDGET_BY_KIND["obj"]);
        }
    }
    if env.isdigit() and int(env) > 0 {
        return int(env);
    }
    return int(PROSE_BUDGET);
}

impl _list(x: any) -> any {
    return x or [];
}

impl _dict(x: any) -> any {
    return x or {};
}

impl _aslist(x: any) -> list[any] {
    if x is None {
        return [];
    }
    if isinstance(x, list) {
        return [str(i) for i in x];
    }
    return [str(x)];
}

impl _items(d: any) -> any {
    r = [];
    dd = d or {};
    if isinstance(dd, list) {
        i = 0;
        for e in dd {
            i += 1;
            if not isinstance(e, dict) {
                r.append([str(e), {}]);
                continue;
            }
            ks = list(e);
            if (len(ks) == 1) and isinstance(e[ks[0]], dict) {
                r.append([str(ks[0]), e[ks[0]]]);
                continue;
            }
            named = "";
            for nk in _NAME_KEYS {
                if (not named) and e.get(nk) {
                    named = str(nk);
                }
            }
            if not named {
                raise ValueError(
                    "AG-IR shape: a mapping section was written as a list, and entry #"
                        + str(i)
                        + " has no name — its keys are "
                        + str(sorted([str(k) for k in ks]))[:120]
                        + ". Write the section as a mapping (`<name>: {...}`), or give every"
                        + " entry a `name:` key.",
                );
            }
            r.append([str(e.get(named)), {k: e[k] for k in e if k != named}]);
        }
        return r;
    }
    for k in dd {
        r.append([k, dd[k]]);
    }
    return r;
}

impl _j(sep: str, items: any) -> str {
    return sep.join([str(x) for x in items]);
}

impl _toolfn_prefix(nm: any) -> str {
    return "_" + str(_safe(nm)).lstrip("_");
}

impl _camel(s: any) -> str {
    parts = [p for p in re.split(r"[^0-9a-zA-Z]+", str(s)) if p];
    out = "";
    for p in parts {
        out += str(p).capitalize();
    }
    return out;
}

impl _arch(nid: any, types: any) -> str {
    c = _camel(nid);
    if c in list(types) {
        return c + "Nd";
    }
    return c;
}

impl _slot_name(nid: any, carries: any) -> str {
    s = _safe(nid);
    if s in list(carries) {
        return "gen_" + s;
    }
    return s;
}

impl _spawn_worker(nid: any) -> str {
    return _safe(str(nid)) + "_worker";
}

impl _q(s: any) -> str {
    t = "" if s is None else str(s);
    t = t.replace("\\", "\\\\");
    t = t.replace("\"", "\\\"");
    t = t.replace("\n", " ");
    t = t.replace("\r", " ");
    return "\"" + t + "\"";
}

impl _block_lit(s: any) -> str {
    t = "" if s is None else str(s);
    t = t.replace("\\", "\\\\");
    t = t.replace("\"\"\"", "\\\"\\\"\\\"");
    lead = "\n" if t.startswith("\"") else "";
    tail = "\n" if t.endswith("\"") else "";
    return "\"\"\"" + lead + t + tail + "\"\"\"";
}

impl _jac_type(tstr: any, types: any) -> list[any] {
    if tstr is None {
        return ["any", "None"];
    }
    t = str(tstr).strip().rstrip("?").strip();
    base = t.split("[")[0].split("|")[0].strip();
    if base in types {
        kind = types[base].get("kind");
        if kind == "enum" {
            members = _list(types[base].get("members") or ["OTHER"]);
            m0 = members[0];
            return [base, f"{base}.{m0}"];
        }
        if kind == "object" {
            return [base, f"{base}()"];
        }
        return ["any", "None"];
    }
    me: any = re.match(r"enum\{(.+)\}", t);
    if me {
        first = str(me.group(1)).split(",")[0].strip();
        return ["str", _q(first)];
    }
    ml: any = re.match(r"list\[(.+)\]", t);
    if ml {
        inner = str(ml.group(1)).strip();
        ib = inner.split("|")[0].strip();
        if ib == "int" {
            return ["list[int]", "[]"];
        }
        if ib in ["str", "path"] {
            return ["list[str]", "[]"];
        }
        if ib in types {
            return [f"list[{ib}]", "[]"];
        }
        return ["list[any]", "[]"];
    }
    if "|" in t {
        return ["any", "None"];
    }
    mapping: dict[str, any] = {
        "str": ["str", "\"\""],
        "path": ["str", "\"\""],
        "int": ["int", "0"],
        "float": ["float", "0.0"],
        "bool": ["bool", "False"],
        "any": ["any", "None"],
        "dict": ["dict[str, any]", "{}"],
        "list": ["list[any]", "[]"],
    };
    if t in mapping {
        return list(mapping[t]);
    }
    return ["any", "None"];
}

impl _bind_arg(param: any, arg_fields: any, sense: bool = False) -> str {
    p = str(param);
    pl = p.lower();
    if p in BIND {
        return str(BIND[p]);
    }
    if p in arg_fields {
        return f"args.{p}";
    }
    if pl.startswith("input") or pl in ["src", "source"] {
        return "(args.inputs[0] if args.inputs else None)";
    }
    if pl.startswith("original") {
        return "(args.inputs[0] if args.inputs else None)";
    }
    if pl.startswith("output") or pl in ["out", "dest", "outfile", "filename", "file"] {
        return "_clean_path(args.output_spec.path)";
    }
    if pl.startswith("unpacked") {
        return "\"unpacked/\"";
    }
    if pl in ["path", "in_path", "input_path", "src_path", "source_path", "file_path", "filepath"] {
        if sense {
            return "(args.inputs[0] if getattr(args, \"inputs\", None) else _inname(getattr(args, "
                "\"task\", \"\") or \"\"))";
        }
        return "_clean_path(args.output_spec.path)";
    }
    base = re.sub(r"_(pptx|docx|xlsx|pdf|md|html|js|dir|path|file)$", "", pl);
    if base != pl {
        if base in arg_fields {
            return f"args.{base}";
        }
        if base in BIND {
            return str(BIND[base]);
        }
        if base.startswith("input") {
            return "(args.inputs[0] if args.inputs else None)";
        }
        if base.startswith("output") {
            return "_clean_path(args.output_spec.path)";
        }
    }
    return "None";
}

impl _bind_carry_arg(param: any, carries: any, types: any) -> str {
    p = str(param);
    ck = list(carries);
    if p in ck {
        return "self." + _safe(p);
    }
    for kv in _items(carries) {
        cname = str(kv[0]);
        c = kv[1];
        if not isinstance(c, dict) {
            continue;
        }
        base = str(c.get("type", "")).split("[")[0].split("|")[0].strip();
        if (base in types) and (types[base].get("kind") == "object") {
            for fkv in _items(types[base].get("fields")) {
                if str(fkv[0]) == p {
                    return "self." + _safe(cname) + "." + _safe(p);
                }
            }
        }
    }
    return "None";
}

impl _terminal_report(name: any, ir: any, carries: any, types: any) -> str {
    ck = list(carries);
    enumc = "";
    for kv in _items(carries) {
        c = kv[1];
        if not isinstance(c, dict) {
            continue;
        }
        base = str(c.get("type", "")).split("[")[0].split("|")[0].strip();
        if (base in types) and (types[base].get("kind") == "enum") {
            enumc = str(kv[0]);
            break;
        }
    }
    deliv: list[any] = [];
    for nn in _list(ir.get("nodes")) {
        if not isinstance(nn, dict) {
            continue;
        }
        if (str(nn.get("type", "")) == "ACT") and ("artifact" in str(nn.get("surface", ""))) {
            for w in _list(nn.get("writes")) {
                if (w in ck) and (str(w) != "report") and (str(w) not in deliv) {
                    deliv.append(str(w));
                }
            }
        }
    }
    for nm in [
        "artifact",
        "deliverable",
        "result",
        "summary",
        "comm",
        "eval_xml",
        "package_path",
        "showcase",
        "valid",
    ] {
        if (nm in ck) and (nm not in deliv) {
            deliv.append(nm);
        }
    }
    head = str(name) + (("[{self." + _safe(enumc) + "}]") if enumc else "");
    parts: list[any] = [head];
    _notes: list[any] = [];
    for kv2 in _items(carries) {
        c2 = kv2[1];
        nm2 = str(kv2[0]);
        if not isinstance(c2, dict) {
            continue;
        }
        if nm2 in deliv or nm2 == "task" or nm2 == "report" {
            continue;
        }
        if str(_jac_type(c2.get("type"), types)[0]) != "str" {
            continue;
        }
        if not re.search(
            r"(review|notes|analysis|findings|assessment|diagnos|report_json|verdict|explanation|rationale|critique|_report|report_|_check|check_|criteria|constants|completeness|compliance|delivery|deliverab)",
            nm2.lower(),
        ) {
            continue;
        }
        if not c2.get("produced_by") {
            continue;
        }
        _notes.append(nm2);
    }
    for nn2 in list(reversed(_notes))[:3] {
        parts.append(str(nn2) + "={str(self." + _safe(str(nn2)) + ")[:3000]}");
    }
    for d in deliv[:4] {
        parts.append(str(d) + "={_artifact_text(self." + _safe(str(d)) + ", 1200)}");
    }
    if (not enumc) and (not deliv) {
        reads_all: dict[str, any] = {};
        prod_at: dict[str, any] = {};
        pos = 0;
        for nn2 in _list(ir.get("nodes")) {
            if not isinstance(nn2, dict) {
                continue;
            }
            for rd in _list(nn2.get("reads")) {
                reads_all[str(rd)] = True;
            }
            prod_at[str(nn2.get("id", ""))] = pos;
            pos += 1;
        }
        prod: list[any] = [];
        tie = 0;
        for kv2 in _items(carries) {
            c2 = kv2[1];
            if not (isinstance(c2, dict) and c2.get("produced_by") and (str(kv2[0]) != "report")) {
                continue;
            }
            pb = c2.get("produced_by");
            pbl = pb if isinstance(pb, list) else [pb];
            at = 0;
            for p1 in pbl {
                at = max(at, int(prod_at.get(str(p1), 0)));
            }
            prod.append([-at, tie, str(kv2[0])]);
            tie += 1;
        }
        if not prod {
            return "f\"" + str(name) + " done\"";
        }
        sinks: list[any] = [p for p in prod if str(p[2]) not in reads_all];
        pick: list[any] = sorted(sinks or prod);
        parts2: list[any] = [str(name)];
        _picked: list[any] = [str(p[2]) for p in pick][:5];
        _notes2: list[any] = [];
        for kv3 in _items(carries) {
            c3 = kv3[1];
            nm3 = str(kv3[0]);
            if not isinstance(c3, dict) {
                continue;
            }
            if (nm3 == "task") or (nm3 == "report") or (nm3 in _picked) {
                continue;
            }
            if str(_jac_type(c3.get("type"), types)[0]) != "str" {
                continue;
            }
            if not re.search(
                r"(review|notes|analysis|findings|assessment|diagnos|report_json|verdict|explanation|rationale|critique|_report|report_|_check|check_|criteria|constants|completeness|compliance|delivery|deliverab)",
                nm3.lower(),
            ) {
                continue;
            }
            if not c3.get("produced_by") {
                continue;
            }
            _notes2.append(nm3);
        }
        for nn3 in list(reversed(_notes2))[:3] {
            parts2.append(str(nn3) + "={str(self." + _safe(str(nn3)) + ")[:3000]}");
        }
        for d2 in _picked {
            _cap = 3000
                if re.search(
                    r"(review|notes|analysis|findings|assessment|diagnos|report_json|verdict|explanation|rationale|critique|_report|report_|_check|check_|criteria|constants|completeness|compliance|delivery|deliverab)",
                    str(d2).lower(),
                )
                else 300;
            parts2.append(str(d2) + "={str(self." + _safe(str(d2)) + ")[:" + str(_cap) + "]}");
        }
        return "f\"" + _j(" | ", parts2) + "\"";
    }
    return "f\"" + _j(" ", parts) + "\"";
}

impl _serving_tool(ir: any, nid: any, surf_prefix: str) -> any {
    for kv in _items(ir.get("tools")) {
        t = kv[1];
        if not isinstance(t, dict) {
            continue;
        }
        if not str(t.get("surface", "")).startswith(surf_prefix) {
            continue;
        }
        if nid in list(_list(t.get("serves"))) {
            return [str(kv[0]), _parse_sig(t.get("sig"))[0]];
        }
    }
    return [];
}

impl _node_tool(ir: any, nid: any, nd: any) -> any {
    tools = _dict(ir.get("tools"));
    tname = nd.get("tool") if isinstance(nd, dict) else None;
    if isinstance(tname, list) {
        tname = tname[0] if tname else None;
    }
    if isinstance(tname, str) and (tname in tools) {
        return [
            str(tname),
            _parse_sig(tools[tname].get("sig"))[0],
            str(tools[tname].get("surface") or ""),
        ];
    }
    for kv in _items(tools) {
        t = kv[1];
        if isinstance(t, dict) and (nid in list(_list(t.get("serves")))) {
            return [str(kv[0]), _parse_sig(t.get("sig"))[0], str(t.get("surface") or "")];
        }
    }
    if nid in tools {
        return [
            str(nid),
            _parse_sig(tools[nid].get("sig"))[0],
            str(tools[nid].get("surface") or ""),
        ];
    }
    return [];
}

impl _code_written_carries(ir: any) -> list[any] {
    out: list[any] = [];
    for n in _list(ir.get("nodes")) {
        if not isinstance(n, dict) {
            continue;
        }
        owned = (str(n.get("owner", "")) == "code") or bool(_node_tool(ir, n.get("id"), n));
        if owned {
            for w in _list(n.get("writes")) {
                if str(w) not in out {
                    out.append(str(w));
                }
            }
        }
    }
    return out;
}

impl _slot_assign(tgt: any, call: str, carries: any, types: any, code_owned: any) -> str {
    if tgt and (str(tgt) in list(code_owned)) and (str(tgt) in list(carries)) {
        tt = str(_jac_type(carries[str(tgt)].get("type"), types)[0]);
        if tt != "str" {
            return "        "
                + call
                + ";  # advisory only: '"
                + str(tgt)
                + "' is code-produced — model text must not clobber the object";
        }
    }
    return _assign_carry(tgt, call, carries, types);
}

impl _multi_writes(n: any, carries: any, types: any) -> list[any] {
    if str(n.get("type", "")) not in GEN_TYPES {
        return [];
    }
    if n.get("output") and (n.get("output") in types) {
        return [];
    }
    ws = [str(w) for w in _list(n.get("writes")) if str(w) in list(carries)];
    if len(ws) < 2 {
        return [];
    }
    return ws;
}

impl _multi_out_type(nid: any, types: any) -> str {
    return _arch(nid, types) + "Out";
}

impl _record_fields_for(n: any, w: str, carries: any, types: any) -> list[str] {
    lists: list[str] = [];
    for x in _list(n.get("writes")) {
        if (str(x) in list(carries))
            and (str(_jac_type(carries[str(x)].get("type"), types)[0]) == "list[any]")
        {
            lists.append(str(x));
        }
    }
    if lists != [str(w)] {
        return [];
    }
    c = carries.get(str(w));
    cdoc = str(c.get("doc") or "") if isinstance(c, dict) else "";
    f = _record_fields(cdoc);
    return f or _record_fields(n.get("doc"));
}

impl _single_record_item(n: any, carries: any, types: any) -> str {
    if str(n.get("from_legacy") or "") == "CALL" {
        return "";
    }
    if n.get("output") and (n.get("output") in types) {
        return "";
    }
    if _multi_writes(n, carries, types) {
        return "";
    }
    ws = _list(n.get("writes"));
    if (not ws) or (str(ws[0]) not in list(carries)) {
        return "";
    }
    if str(_jac_type(carries[str(ws[0])].get("type"), types)[0]) != "list[any]" {
        return "";
    }
    return (_arch(n["id"], types) + "Item")
        if _record_fields_for(n, str(ws[0]), carries, types)
        else "";
}

impl _emit_record_obj(out: list[any], nid: any, fields: list[str], types: any) -> str {
    name = _arch(nid, types) + "Item";
    out.append(f"obj {name} {{");
    for f in fields {
        out.append(f"    has {f}: str = \"\";");
    }
    out.append("}");
    return name;
}

impl _list_inner_declared(tstr: any, types: any) -> str {
    m: any = re.match(r"^\s*list\[\s*([A-Za-z_]\w*)\s*\]\s*$", str(tstr or ""));
    if not m {
        return "";
    }
    nm = str(m.group(1));
    td: any = (types or {}).get(nm);
    return nm if (isinstance(td, dict) and (td.get("kind") in ["enum", "object"])) else "";
}

impl _assign_carry(tgt: any, expr: str, carries: any, types: any) -> str {
    if (not tgt) or (tgt not in list(carries)) {
        return "        " + expr + ";";
    }
    tt = str(_jac_type(carries[tgt].get("type"), types)[0]);
    if tt == "str" {
        return f"        self.{_safe(str(tgt))} = str({expr});";
    }
    if tt == "any" {
        return f"        self.{_safe(str(tgt))} = {expr};";
    }
    if tt.startswith("list") {
        inner_t = _list_inner_declared(carries[tgt].get("type"), types);
        if inner_t {
            return f"        self.{_safe(str(tgt))} = [_sigil_as_{inner_t}(_e, "
                f"{_jac_type(inner_t, types)[1]}) for _e in list(_as_list_carry({expr}))];";
        }
        return f"        self.{_safe(str(tgt))} = list(_as_list_carry({expr}));";
    }
    if tt == "bool" {
        return f"        self.{_safe(str(tgt))} = bool({expr});";
    }
    if tt.startswith("dict") {
        return f"        self.{_safe(str(tgt))} = dict(_as_dict({expr}, self.{_safe(str(tgt))}));";
    }
    if tt == "int" {
        return f"        self.{_safe(str(tgt))} = int(_as_num({expr}, self.{_safe(str(tgt))}, "
            f"True));";
    }
    if tt == "float" {
        return f"        self.{_safe(str(tgt))} = float(str(_as_num({expr}, "
            f"self.{_safe(str(tgt))}, False)));";
    }
    if (tt in types)
        and isinstance(types[tt], dict)
        and (types[tt].get("kind") in ["enum", "object"])
    {
        selfnamed = (types[tt].get("kind") == "object")
            and isinstance(types[tt].get("fields"), dict)
            and (str(tgt) in types[tt]["fields"]);
        texpr = ("_unwrap_typed(" + expr[len("_unwrap("):])
            if expr.startswith("_unwrap(")
            else expr;
        if selfnamed and texpr.startswith("_unwrap_typed(") and texpr.endswith(", True)") {
            texpr = texpr[:-1] + ", True)";
        }
        return f"        self.{_safe(str(tgt))} = _sigil_as_{tt}({texpr}, self.{_safe(str(tgt))});";
    }
    return f"        {expr};  # -> {tgt} ({tt}); carry keeps default";
}

impl _assign_writes(writes: any, expr: str, carries: any, types: any, split: bool = False) -> list[any] {
    wl: list[any] = [w for w in _list(writes) if w in list(carries)];
    if not wl {
        return ["        " + expr + ";"];
    }
    if split and (len(wl) == 1) {
        return [
            "        _rw = " + expr + ";",
            _assign_carry(str(wl[0]), f"_unwrap(_rw, {_q(str(wl[0]))}, 0, True)", carries, types),
        ];
    }
    if len(wl) == 1 {
        return [
            _assign_carry(
                str(wl[0]), f"_unwrap({expr}, {_q(str(wl[0]))}, 0, True)", carries, types
            ),
        ];
    }
    out: list[any] = ["        _rw = " + expr + ";"];
    i = 0;
    for w in wl {
        out.append(
            _assign_carry(str(w), f"_unwrap(_rw, {_q(str(w))}, {i}, False)", carries, types)
        );
        i += 1;
    }
    return out;
}

impl _llm_trace_in(slot: str, creads: list[any]) -> str {
    rl = _j(", ", [("(" + _q(str(r)) + ", self." + _safe(str(r)) + ")") for r in _list(creads)]);
    return "        _tui_llm_in(" + _q(str(slot)) + ", [" + rl + "]);";
}

impl _is_input_carry(name: any, carries: any) -> bool {
    c = carries.get(str(name)) if isinstance(carries, dict) else None;
    return isinstance(c, dict) and (str(c.get("role")) == "input") and (not c.get("produced_by"));
}

impl _edit_tokens(name: any) -> list[any] {
    toks: list[any] = [];
    for t in str(name).lower().split("_") {
        tt = t[:-1] if (len(t) > 3 and t.endswith("s")) else t;
        if tt and (tt not in _EDIT_STOP) and (tt not in toks) {
            toks.append(tt);
        }
    }
    return toks;
}

impl _edit_source(n: any, carries: any, types: any, creads: list[any]) -> str {
    if not isinstance(n, dict) {
        return "";
    }
    if str(n.get("type") or "") != "MUTATE" {
        return "";
    }
    if str(n.get("owner") or "") != "model" {
        return "";
    }
    ws: list[any] = [str(w) for w in _list(n.get("writes"))];
    if len(ws) != 1 {
        return "";
    }
    w = ws[0];
    cw = carries.get(w) if isinstance(carries, dict) else None;
    if not isinstance(cw, dict) {
        return "";
    }
    if str(_jac_type(cw.get("type"), types)[0]) != "str" {
        return "";
    }
    cr: list[any] = [str(r) for r in _list(creads)];
    if w in cr {
        return w;
    }
    anchor: list[any] = _edit_tokens(w) + _edit_tokens(n.get("id"));
    matches: list[any] = [];
    for r in cr {
        if (r == "task") or (r == w) or _pathish_carry(r) {
            continue;
        }
        cr_m = carries.get(r) if isinstance(carries, dict) else None;
        if not isinstance(cr_m, dict) {
            continue;
        }
        if str(_jac_type(cr_m.get("type"), types)[0]) != "str" {
            continue;
        }
        if any([(t in anchor) for t in _edit_tokens(r)]) {
            matches.append(r);
        }
    }
    return matches[0] if len(matches) == 1 else "";
}

impl _edit_mode_sem(src: str) -> str {
    return (
        " EDIT MODE: `"
        + str(src)
        + "` is the current text. Do NOT return the whole text."
        + " Return ONLY the changes, as one or more blocks, each exactly:\n"
        + "<<<<<<< SEARCH\n<lines copied exactly from `"
        + str(src)
        + "`>\n=======\n<the replacement lines>\n>>>>>>> REPLACE\n"
        + "Each SEARCH must match `"
        + str(src)
        + "` exactly, including indentation, and occur in it exactly once;"
        + " keep each block small. If nothing needs to change, answer exactly: NO CHANGES"
    );
}

impl _extractor_writes(n: any, carries: any, types: any) -> list[any] {
    import re;
    if not isinstance(n, dict) {
        return [];
    }
    if str(n.get("owner") or "") != "model" {
        return [];
    }
    if str(n.get("type") or "") not in ["EXTRACT", "SELECT"] {
        return [];
    }
    if [str(r) for r in _list(n.get("reads"))] != ["task"] {
        return [];
    }
    ws: list[any] = [str(w) for w in _list(n.get("writes"))];
    if not ws {
        return [];
    }
    _doc_ext = [
        "bib",
        "csv",
        "json",
        "md",
        "txt",
        "html",
        "yaml",
        "yml",
        "xml",
        "py",
        "tex",
        "rst",
        "tsv",
    ];
    for w in ws {
        c = carries.get(w) if isinstance(carries, dict) else None;
        if not isinstance(c, dict) {
            return [];
        }
        if str(c.get("role")) == "input" {
            return [];
        }
        if str(_jac_type(c.get("type"), types)[0]) != "str" {
            return [];
        }
        if _pathish_carry(w) {
            return [];
        }
        wl = str(w).lower();
        if any([(_tk in _doc_ext) for _tk in re.split(r"[^a-z0-9]+", wl) if _tk]) {
            return [];
        }
        if wl.endswith("_spec")
            or wl.endswith("_ids")
            or wl.endswith("_list")
            or wl.endswith("_request")
            or wl.endswith("_params")
        {
            return [];
        }
    }
    return ws;
}

impl _writes_generated_code(nd: any, carries: any) -> bool {
    for r in list(nd.get("reads") or []) {
        rn = str(r).lower();
        for suf in _CODE_CARRY_SUFFIXES {
            if rn.endswith(suf) {
                return True;
            }
        }
    }
    return False;
}

impl _intermediate_carries(ir: any) -> list[any] {
    nodes: list[any] = [n for n in list(ir.get("nodes") or []) if isinstance(n, dict)];
    out: list[any] = [];
    cs = ir.get("walker").get("carries") if isinstance(ir.get("walker"), dict) else {};
    for nd0 in nodes {
        if not _writes_generated_code(nd0, cs) {
            continue;
        }
        for w0 in list(nd0.get("writes") or []) {
            if str(w0) not in out {
                out.append(str(w0));
            }
        }
    }
    for nd in nodes {
        nid = str(nd.get("id"));
        for w in list(nd.get("writes") or []) {
            wn = str(w);
            if wn in out {
                continue;
            }
            for nd2 in nodes {
                if str(nd2.get("id")) == nid {
                    continue;
                }
                if str(nd2.get("type", "")).upper() == "RETURN" {
                    continue;
                }
                if wn in [str(r) for r in list(nd2.get("reads") or [])] {
                    out.append(wn);
                    break;
                }
            }
        }
    }
    return out;
}

impl _out_path_name(name: any) -> bool {
    n = str(name).lower();
    if re.match(r"^(out|output|dest|destination|target)(_?(path|file|dir|name|location))?$", n) {
        return True;
    }
    return bool(
        re.search(r"(_out|_output|_dest|_destination|_target)(_?(path|file|dir|name|location))$", n)
    );
}

impl _bind_args(params: any, reads: any, carries: any, types: any, write_target: str = "") -> str {
    rl: list[any] = list(_list(reads));
    ck = list(carries);
    out: list[any] = [];
    used: list[any] = [];
    i = 0;
    for p in _list(params) {
        pl = str(p).lower();
        b = _bind_carry_arg(p, carries, types);
        if (b == "None") and (pl in CONTENT_PARAMS) {
            for r in rl {
                if (str(r) in ck) and (not _pathish_carry(r)) {
                    b = "self." + _safe(str(r));
                    break;
                }
            }
        }
        if (b == "None") and is_path_param(pl) {
            for r in rl {
                if str(r) in used {
                    continue;
                }
                _dest_in = _out_path_name(str(r)) and (str(write_target) not in _INTERMEDIATES);
                if write_target and _is_input_carry(str(r), carries) and (not _dest_in) {
                    continue;
                }
                if (str(r) in ck) and _pathish_carry(r) {
                    b = "self." + _safe(str(r));
                    break;
                }
            }
        }
        if (b == "None")
            and (i < len(rl))
            and (rl[i] in ck)
            and (not (is_path_param(pl) and (not _pathish_carry(rl[i]))))
        {
            b = "self." + _safe(str(rl[i]));
        }
        if (b == "None") and write_target and ("task" in ck) and is_path_param(pl) {
            if str(write_target) in _INTERMEDIATES {
                b = _q(_safe(str(write_target)) + ".out");
            } else {
                b = "_outname(self.task, " + _q(_safe(str(write_target)) + ".out") + ")";
            }
        }
        if (b == "None") and (not write_target) and ("task" in ck) and is_path_param(pl) {
            b = "_inname(self.task)";
        }
        if is_path_param(pl) and str(b).startswith("self.") {
            _cn = str(b)[5:];
            _cm = carries.get(_cn) if isinstance(carries, dict) else None;
            if isinstance(_cm, dict) and (str(_cm.get("role")) == "input") and _pathish_carry(_cn) {
                _is_src = (str(_cn) in [str(x) for x in list(reads or [])])
                    and (not _out_path_name(_cn));
                _codeish = False;
                for _rr in list(reads or []) {
                    if re.search(r"(_code|_script|_src|_program|_py|_js|_code_final)$", str(_rr))
                        or (str(_rr) in ["script", "code", "program", "source"])
                    {
                        _codeish = True;
                    }
                }
                if write_target and _codeish {
                    b = _q(_safe(str(write_target)) + ".py");
                } elif write_target and (not _is_src) {
                    _fbn = _q(_safe(str(write_target)) + ".out");
                    if str(write_target) in _INTERMEDIATES {
                        b = "(" + b + " or " + _fbn + ")";
                    } else {
                        b = "(" + b + " or _outname(self.task, " + _fbn + "))";
                    }
                } else {
                    b = "(" + b + " or _inname(self.task))";
                }
            }
        }
        out.append(b);
        if str(b).startswith("self.") {
            used.append(str(b)[5:]);
        }
        i += 1;
    }
    return _j(", ", out);
}

impl _shared_helpers -> str {
    return OSP_RUNTIME;
}

impl _dispatcher_lines(
    fnname: str, toollist: any, arg_fields: any, sense: bool = False
) -> list[any] {
    lines: list[any] = ["", f"def {fnname}(op_name, args):"];
    ops: list[any] = [];
    by_op: dict[str, any] = {};
    for te in toollist {
        tn = te[0];
        params = te[1];
        serves = te[2];
        bound = _j(", ", [_bind_arg(p, arg_fields, sense) for p in params]);
        for op in serves {
            if str(op) not in by_op {
                by_op[str(op)] = [];
                ops.append(str(op));
            }
            by_op[str(op)].append([_safe(str(tn)), bound]);
        }
    }
    for op in ops {
        steps = by_op[op];
        if len(list(steps)) == 1 {
            lines.append(f"    if op_name == \"{op}\": return _{steps[0][0]}({steps[0][1]})");
        } else {
            lines.append(f"    if op_name == \"{op}\":");
            k = 0;
            for st in steps {
                if k == len(list(steps)) - 1 {
                    lines.append(f"        return _{st[0]}({st[1]})");
                } else {
                    lines.append(f"        _{st[0]}({st[1]})");
                }
                k += 1;
            }
        }
    }
    lines.append("    return None");
    return lines;
}

impl _looks_python(body: str) -> bool {
    lines = body.splitlines();
    first = "";
    for ln in lines {
        s = ln.strip();
        if (not s) or s.startswith("#") {
            continue;
        }
        first = s;
        break;
    }
    if not first {
        return False;
    }
    for k in ["def ", "import ", "from ", "class ", "return ", "if ", "for ", "with "] {
        if first.startswith(k) {
            return True;
        }
    }
    if first.startswith("@") {
        for ln in lines {
            s2 = ln.strip();
            if s2.startswith("def ") or s2.startswith("class ") {
                return True;
            }
        }
    }
    return False;
}

impl _looks_shell(body: str) -> bool {
    for ln in body.splitlines() {
        s = ln.strip();
        if (not s) or s.startswith("#") {
            continue;
        }
        for c in _SHELL_CLIS {
            if s.startswith(c) {
                return True;
            }
        }
    }
    return False;
}

impl _delegating_call(body: str, params: list[any]) -> str {
    import ast;
    try {
        tree = ast.parse(textwrap.dedent(body));
    } except Exception {
        return "";
    }
    cands: list[any] = [];
    for st in tree.body {
        if isinstance(st, ast.FunctionDef) or isinstance(st, ast.AsyncFunctionDef) {
            _aa = st.args;
            _pos = [str(a.arg) for a in _aa.args];
            _po = [str(a.arg) for a in _aa.posonlyargs];
            _allpos = _po + _pos;
            _ndef = len(_aa.defaults);
            _req = _allpos[:len(_allpos) - _ndef] if _ndef else _allpos;
            _kwreq = [str(a.arg) for (a, d) in zip(_aa.kwonlyargs, _aa.kw_defaults) if d is None];
            cands.append([
                str(st.name),
                _pos,
                _req,
                _po,
                [str(a.arg) for a in _aa.kwonlyargs],
                _kwreq,
            ]);
        } elif isinstance(st, ast.Return) {
            return "";
        } elif isinstance(st, ast.Import)
            or isinstance(st, ast.ImportFrom)
            or isinstance(st, ast.Expr)
        {
            continue;
        } else {
            return "";
        }
    }
    if not cands {
        return "";
    }
    pick: any = cands[-1];
    for c in cands {
        if str(c[0]) == "run" {
            pick = c;
        }
    }
    fname = str(pick[0]);
    inner: list[any] = pick[1];
    req: list[any] = pick[2];
    posonly: list[any] = pick[3];
    kwonly: list[any] = pick[4];
    kwreq: list[any] = pick[5];
    avail: list[any] = [_safe(str(p)) for p in params];
    args_out: list[any] = [];
    po_opt: list[any] = [];
    for nm in posonly {
        s = _safe(str(nm));
        if nm in req {
            args_out.append(s if s in avail else "None");
        } elif s in avail {
            po_opt.append(s);
        }
    }
    if po_opt {
        args_out.append(
            "*(lambda *_a: _a[:([_x is None for _x in _a] + [True]).index(True)])("
                + _j(", ", po_opt)
                + ",)"
        );
    }
    opt: list[any] = [];
    for nm in list(inner) + list(kwonly) {
        s = _safe(str(nm));
        if s in avail {
            if (nm in req) or (nm in kwreq) {
                args_out.append(str(nm) + "=" + s);
            } else {
                opt.append("(" + _q(str(nm)) + ", " + s + ")");
            }
        } elif (nm in req) or (nm in kwreq) {
            args_out.append(str(nm) + "=None");
        }
    }
    if opt {
        args_out.append(
            "**{_k: _v for (_k, _v) in (" + _j(", ", opt) + ",) if _v is not None}"
        );
    }
    return "    return " + fname + "(" + _j(", ", args_out) + ")";
}

impl _strip_main_guard(body: str) -> str {
    import re;
    lines = body.splitlines();
    guard = re.compile(r"^\s*if\s+__name__\s*==\s*['\"]__main__['\"]\s*:");
    out: list[any] = [];
    i = 0;
    n = len(lines);
    while i < n {
        if guard.match(lines[i]) {
            i += 1;
            while i < n {
                nx = lines[i];
                if (nx.strip() == "") or (nx[:1] in [" ", "\t"]) {
                    i += 1;
                    continue;
                }
                break;
            }
            continue;
        }
        out.append(lines[i]);
        i += 1;
    }
    return "\n".join(out).rstrip();
}

impl _rewrite_exec_subprocess(body: str) -> str {
    import re;
    return str(
        re.sub(
            r"\b[A-Za-z_]\w*\.run\((?=\s*\[\s*[A-Za-z_]\w*\.executable\b)",
            "_sigil_run_py(",
            str(body),
        ),
    );
}

impl _indent_py(body: str, pad: str) -> list[any] {
    import io, tokenize;
    inside: dict[int, bool] = {};
    try {
        for tk in tokenize.generate_tokens(io.StringIO(str(body)).readline) {
            if tk.end[0] > tk.start[0] {
                r = tk.start[0] + 1;
                while r <= tk.end[0] {
                    inside[r] = True;
                    r += 1;
                }
            }
        }
    } except Exception {
        inside = {};
    }
    out: list[any] = [];
    i = 1;
    for ln in str(body).splitlines() {
        if inside.get(i) {
            out.append(ln);
        } elif ln.strip() {
            out.append(pad + ln);
        } else {
            out.append("");
        }
        i += 1;
    }
    return out;
}

impl _py_parse_error(body: str) -> str {
    import ast;
    try {
        ast.parse("def _f():\n" + textwrap.indent(str(body), "    "));
    } except SyntaxError as e {
        ln = (int(e.lineno) - 1) if e.lineno else 0;
        return ("line " + str(ln) + ": " if ln > 0 else "") + str(e.msg);
    } except Exception as e2 {
        return str(e2)[:120];
    }
    return "";
}

impl _body_lines(body: str, params: list[any]) -> list[any] {
    out: list[any] = [];
    if _py_ok(body) {
        body = _strip_main_guard(body);
        for ln in _indent_py(body, "    ") {
            out.append(ln);
        }
        tail = _delegating_call(body, params);
        if tail {
            out.append(tail);
        }
        return out;
    }
    if _looks_shell(body) {
        cmds: list[any] = [];
        for ln in body.splitlines() {
            s = ln.strip();
            if s and (not s.startswith("#")) {
                cmds.append(s);
            }
        }
        script = "\n".join(cmds);
        out.append("    # non-Python tool body (shell) -> subprocess");
        out.append("    import subprocess as _sp");
        out.append(
            "    _r = _sp.run("
                + repr(script)
                + ", shell=True, capture_output=True,"
                + " text=True, executable=(__import__('shutil').which('bash') or '/bin/sh'))",
        );
        out.append("    return _r.stdout if _r.returncode == 0 else _r.stderr");
    } elif _looks_python(body) {
        _perr = _py_parse_error(body);
        out.append("    # unparseable Python tool body -> refuse to ship a stub");
        out.append(
            "    raise SyntaxError("
                + repr(
                    "sigil: tool body failed to parse as Python"
                        + ((" (" + _perr + ")") if _perr else "")
                        + "; the compiler refused to emit a string stub for it",
                )
                + ")",
        );
    } else {
        out.append("    # non-Python tool body (CSS/JSON/template) -> returned string");
        out.append("    return " + repr(body));
    }
    return out;
}

impl _cmd_prefix(cmd: any) -> list[any] {
    first = str(cmd or "").splitlines()[0] if str(cmd or "").strip() else "";
    first = str(first).split("#")[0].strip();
    toks: list[any] = [tk for tk in first.split(" ") if tk];
    pfx: list[any] = [];
    i = 0;
    while i < len(toks) {
        tk = str(toks[i]);
        pfx.append(tk);
        if tk.endswith(".py") {
            return pfx;
        }
        if tk == "-m" and (i + 1) < len(toks) {
            pfx.append(str(toks[i + 1]));
            return pfx;
        }
        i += 1;
    }
    return [str(tk2) for tk2 in toks];
}

impl _is_live_tool(name: any, surf: any) -> bool {
    n = str(name).lower();
    for pat in [
        "read_slack",
        "read_email",
        "read_drive",
        "read_calendar",
        "web_fetch",
        "web_search",
        "ask_user",
        "gh_get",
    ] {
        if pat in n {
            return True;
        }
    }
    if n.endswith("_api") or n.endswith("_fetch") or n.endswith("_search") {
        return True;
    }
    return False;
}

impl _normalize_builtins(ir: any) {
    tools = ir.get("tools");
    if not isinstance(tools, dict) {
        return;
    }
    for name in list(tools) {
        t = tools[name];
        if not isinstance(t, dict) {
            continue;
        }
        if str(t.get("body") or "").strip() or str(t.get("command") or "").strip() {
            continue;
        }
        bi = builtin(name);
        if bi is None {
            continue;
        }
        t["sig"] = str(bi["sig"]);
        t["body"] = str(bi["body"]);
        if not str(t.get("surface") or "").strip() {
            t["surface"] = str(bi["surface"]);
        }
    }
}

impl _emit_tools(ir: any) -> str {
    out: list[any] = [
        "::py::",
        "import os, sys, json as _json, subprocess as _subprocess, glob as _glob, tempfile",
    ];
    sense_tools: list[any] = [];
    act_tools: list[any] = [];
    for kv in _items(ir.get("tools")) {
        name = kv[0];
        t = kv[1];
        if not isinstance(t, dict) {
            continue;
        }
        bi = builtin(name) if not str(t.get("body") or "").strip() else None;
        if (bi is not None) and (not str(t.get("command") or "").strip()) {
            t = dict(t);
            t["sig"] = str(bi["sig"]);
            t["body"] = str(bi["body"]);
            if not str(t.get("surface") or "").strip() {
                t["surface"] = str(bi["surface"]);
            }
        }
        sig = _parse_sig(t.get("sig"));
        params = sig[0];
        surf = str(t.get("surface", ""));
        body: str = str(textwrap.dedent(str(t.get("body") or "")).rstrip());
        if not body.strip() {
            ppar = "";
            cpar = "";
            spar = "";
            if surf.startswith("ACT") {
                for p in params {
                    pl = str(p).lower();
                    if (not ppar)
                        and (
                            ("path" in pl) or (pl in ["out", "dest", "file", "outfile", "filename"])
                        )
                    {
                        ppar = _safe(str(p));
                    } elif (not cpar)
                        and (
                            ("content" in pl)
                            or ("text" in pl)
                            or ("data" in pl)
                            or ("body" in pl)
                            or ("code" in pl)
                            or ("source" in pl)
                        )
                    {
                        cpar = _safe(str(p));
                    }
                    if str(p) in ["output_spec", "args", "spec", "output"] {
                        spar = _safe(str(p));
                    }
                }
            }
            cmd = str(t.get("command") or "").strip();
            pfx = _cmd_prefix(cmd) if cmd else [];
            traw: list[any] = [tk for tk in str(cmd).splitlines()[0].split("#")[0].split(" ") if tk]
                if cmd
                else [];
            tgt = str(traw[1]) if len(list(traw)) == 2 else "";
            is_author_run = (tgt != "")
                and (tgt.endswith(".js") or tgt.endswith(".py"))
                and ("/" not in tgt)
                and (tgt != "op.py");
            if cmd and is_author_run {
                runner = _q(str(traw[0]));
                cpar2 = _safe(str(params[0])) if params else "None";
                body = f"return _run_program({runner}, {_q(tgt)}, {cpar2})";
            } elif cmd and pfx {
                pfx_lit = "[" + _j(", ", [_q(x) for x in pfx]) + "]";
                args_lit = "["
                    + _j(", ", [("(" + _q(str(p)) + ", " + _safe(str(p)) + ")") for p in params])
                    + "]";
                body = f"return _run_cmd({pfx_lit}, {args_lit})";
            } elif surf.startswith("ACT") and ppar and cpar {
                body = f"return _write_artifact(str({cpar}), _clean_path({ppar}))";
            } elif surf.startswith("ACT") and ("artifact" in surf) {
                c0 = cpar or (_safe(str(params[0])) if params else "None");
                if (not spar) and (len(list(params)) > 1) {
                    spar = _safe(str(params[1]));
                }
                if not spar {
                    spar = "None";
                }
                body = f"return _emit_surface({c0}, {spar})";
            } elif _is_live_tool(name, surf) {
                _FALLBACKS.append(str(name) + "(live)");
                args_lit2 = "[" + _j(", ", [_safe(str(p)) for p in params]) + "]";
                body = f"return _live_tool({_q(str(name))}, {args_lit2})";
            } else {
                _FALLBACKS.append(str(name));
                doc = str(t.get("doc") or "");
                job = str(name) + ((": " + doc) if doc else "");
                ctx = _q(job) + " + \"\\nInputs:\"";
                for p in params {
                    ctx = ctx + " + \" " + _safe(str(p)) + "=\" + str(" + _safe(str(p)) + ")";
                }
                outp = ppar or "None";
                body = f"return _scoped_author_run({ctx}, {outp})";
            }
        }
        sig_params = _j(", ", [(_safe(p) + "=None") for p in params]) if params else "";
        out.append("");
        fnm = _toolfn_prefix(name);
        out.append("def " + fnm + "__impl(" + sig_params + "):");
        for fl in _body_lines(_rewrite_exec_subprocess(body), params) {
            out.append(fl);
        }
        pairs = _j(", ", [("(" + _q(str(p)) + ", " + _safe(str(p)) + ")") for p in params]);
        fwd = _j(", ", [("_sigil_abi_in(" + _safe(str(p)) + ")") for p in params]);
        out.append("");
        out.append("def " + fnm + "(" + sig_params + "):");
        out.append(
            "    return _tui_tool("
                + _q(str(name))
                + ", ["
                + pairs
                + "], "
                + "lambda: _sigil_abi_out("
                + fnm
                + "__impl("
                + fwd
                + ")))",
        );
        serves = _list(t.get("serves"));
        if surf == "OBSERVE" {
            sense_tools.append([name, params, serves]);
        } elif surf.startswith("ACT") {
            act_tools.append([name, params, serves]);
        }
    }
    arg_fields: list[any] = [];
    for kv2 in _items(ir.get("types")) {
        td = kv2[1];
        if isinstance(td, dict) and td.get("kind") == "object" {
            for fkv in _items(td.get("fields")) {
                arg_fields.append(fkv[0]);
            }
        }
    }
    if sense_tools {
        out += _dispatcher_lines("_run_sense", sense_tools, arg_fields, True);
    }
    if act_tools {
        out += _dispatcher_lines("_run_act", act_tools, arg_fields);
    }
    out.append(_shared_helpers());
    out.append("::py::");
    return _seal_py_block(_j("\n", out));
}

impl _seal_py_block(src: str) -> str {
    parts: list[str] = [str(p) for p in str(src).split("::py::")];
    if len(parts) <= 3 {
        return str(src);
    }
    inner: str = str(_j(":: py ::", parts[1:len(parts) - 1]));
    return str(parts[0]) + "::py::" + inner + "::py::" + str(parts[len(parts) - 1]);
}

impl _emit_tool_wrappers(ir: any) -> str {
    autos: list[any] = [];
    for n in _list(ir.get("nodes")) {
        if not isinstance(n, dict) {
            continue;
        }
        au = _dict(n.get("autonomy"));
        for tt in _list(au.get("tools")) {
            if (str(tt).upper() not in PSEUDO_TOOLS) and (str(tt) not in autos) {
                autos.append(str(tt));
            }
        }
    }
    tools = _dict(ir.get("tools"));
    out: list[any] = [];
    for tn in autos {
        t = tools.get(tn);
        params = _parse_sig(t.get("sig"))[0] if isinstance(t, dict) else [];
        sig = _j(", ", [(_safe(p) + ": str") for p in params]);
        callargs = _j(", ", [_safe(p) for p in params]);
        out.append(
            f"def {_safe(tn)}({sig}) -> str {{ return str("
                + _toolfn_prefix(tn)
                + f"({callargs})); }}",
        );
        doc = (t.get("doc") if isinstance(t, dict) else "") or ("invoke the " + str(tn) + " tool");
        out.append(f"sem {_safe(tn)} = {_q(doc)};");
    }
    return _j("\n", out);
}

impl _emit_knowledge(ir: any) -> str {
    out: list[any] = [];
    for kv in _items(ir.get("knowledge")) {
        name = kv[0];
        k = kv[1];
        if not isinstance(k, dict) {
            continue;
        }
        for key in ["pattern", "template", "fix", "body"] {
            if k.get(key) {
                gname = _safe(name).upper();
                out.append(f"glob {gname}: str =\n{_block_lit(k[key])};");
                break;
            }
        }
    }
    return _j("\n", out);
}

impl _emit_types(ir: any) -> str {
    out: list[any] = [];
    types = ir.get("types");
    for kv in _items(types) {
        name = kv[0];
        t = kv[1];
        if not isinstance(t, dict) {
            continue;
        }
        kind = t.get("kind");
        if kind == "enum" {
            members = _list(t.get("members"));
            out.append(f"enum {name} {{ {_j(', ', members)} }}");
            if t.get("doc") {
                out.append(f"sem {name} = {_q(t['doc'])};");
            }
        } elif kind == "object" {
            out.append(f"obj {name} {{");
            for fkv in _items(t.get("fields")) {
                fname = fkv[0];
                f = fkv[1];
                ftype = f.get("type") if isinstance(f, dict) else f;
                jt = _jac_type(ftype, types);
                ft = jt[0];
                fd = jt[1];
                if ft == "any" {
                    ft = "str";
                    fd = "\"\"";
                } elif "any" in ft {
                    ft = ft.replace("any", "str");
                }
                out.append(f"    has {_safe(fname)}: {ft} = {fd};");
            }
            out.append("}");
            if t.get("doc") {
                out.append(f"sem {name} = {_q(t['doc'])};");
            }
            for fkv2 in _items(t.get("fields")) {
                fname2 = fkv2[0];
                f2 = fkv2[1];
                if isinstance(f2, dict) and f2.get("doc") {
                    out.append(f"sem {name}.{_safe(fname2)} = {_q(f2['doc'])};");
                }
            }
        }
    }
    aliases: list[str] = [];
    for kva in _items(types) {
        if isinstance(kva[1], dict) and (kva[1].get("kind") == "object") {
            pairs = [
                (_q(_safe(str(fa[0]))) + ": " + _q(str(fa[0])))
                for fa in _items(kva[1].get("fields"))
                if _safe(str(fa[0])) != str(fa[0])
            ];
            if pairs {
                aliases.append(_q(str(kva[0])) + ": {" + _j(", ", pairs) + "}");
            }
        }
    }
    if aliases {
        out.append("glob _SIGIL_FIELD_ALIASES: dict[str, any] = {" + _j(", ", aliases) + "};");
    }
    for kv3 in _items(types) {
        cname = kv3[0];
        ct = kv3[1];
        if not isinstance(ct, dict) {
            continue;
        }
        if ct.get("kind") == "enum" {
            out.append(f"def _sigil_as_{cname}(v: any, cur: {cname}) -> {cname} {{");
            out.append(f"    if isinstance(v, {cname}) {{ return v; }}");
            out.append("    nm = str(getattr(v, \"name\", v)).strip();");
            for m in _list(ct.get("members")) {
                out.append(f"    if nm == {_q(str(m))} {{ return {cname}.{m}; }}");
            }
            out.append("    return cur;");
            out.append("}");
        } elif ct.get("kind") == "object" {
            out.append(f"def _sigil_as_{cname}(v: any, cur: {cname}) -> {cname} {{");
            out.append(f"    if isinstance(v, {cname}) {{ v = _sigil_obj_fields(v); }}");
            out.append("    if not isinstance(v, dict) { return cur; }");
            out.append(f"    made = {cname}();");
            for fkv3 in _items(ct.get("fields")) {
                fn3 = fkv3[0];
                fdef = fkv3[1];
                ft3 = str(
                    _jac_type(fdef.get("type") if isinstance(fdef, dict) else fdef, types)[0]
                );
                fs = _safe(fn3);
                got = "v[" + _q(str(fn3)) + "]";
                if ft3 == "str" {
                    rhs = f"str(_sigil_str({got}))";
                } elif ft3 == "int" {
                    rhs = f"int(_as_num({got}, made.{fs}, True))";
                } elif ft3 == "float" {
                    rhs = f"float(str(_as_num({got}, made.{fs}, False)))";
                } elif ft3 == "bool" {
                    rhs = f"bool(_sigil_bool({got}))";
                } elif (ft3 in types) and (types[ft3].get("kind") in ["enum", "object"]) {
                    rhs = f"_sigil_as_{ft3}({got}, made.{fs})";
                } else {
                    rhs = "";
                }
                fin = _list_inner_declared(
                    fdef.get("type") if isinstance(fdef, dict) else fdef, types
                );
                if fin {
                    out.append(
                        "    if isinstance(v.get("
                            + _q(str(fn3))
                            + "), (list, tuple)) { setattr(made, "
                            + _q(str(fs))
                            + ", [_sigil_as_"
                            + fin
                            + "(_e, "
                            + str(_jac_type(fin, types)[1])
                            + ") for _e in list("
                            + got
                            + ")]); }",
                    );
                    continue;
                }
                if rhs {
                    out.append(
                        "    if ("
                            + _q(str(fn3))
                            + " in v) and ("
                            + got
                            + " is not None) { made."
                            + fs
                            + " = "
                            + rhs
                            + "; }",
                    );
                } else {
                    out.append(
                        "    if ("
                            + _q(str(fn3))
                            + " in v) and ("
                            + got
                            + " is not None) { setattr(made, "
                            + _q(str(fs))
                            + ", "
                            + got
                            + "); }",
                    );
                }
            }
            out.append("    return made;");
            out.append("}");
        }
    }
    return _j("\n", out);
}

impl _node_index(ir: any) -> dict[str, any] {
    types = ir.get("types");
    idx: dict[str, any] = {};
    for n in _list(ir.get("nodes")) {
        if isinstance(n, dict) and n.get("id") {
            idx[n["id"]] = [_arch(n["id"], types), n];
        }
    }
    return idx;
}

impl _render_val(v: any) -> str {
    if v is None {
        return "";
    }
    if isinstance(v, str) {
        return str(v);
    }
    if isinstance(v, list) {
        rows: list[any] = [];
        for x in v {
            rows.append("- " + _render_val(x));
        }
        return _j("\n", rows);
    }
    if isinstance(v, dict) {
        rows2: list[any] = [];
        for kv in v.items() {
            rows2.append(str(kv[0]) + ": " + _render_val(kv[1]));
        }
        return _j("\n", rows2);
    }
    return str(v);
}

impl _render_knowledge(name: any, k: any) -> str {
    parts: list[any] = [];
    if k.get("doc") {
        parts.append(str(k.get("doc")));
    }
    for kv in k.items() {
        key = str(kv[0]);
        if key in ["resident_on", "doc", "modality", "summary_for"] {
            continue;
        }
        rv = _render_val(kv[1]);
        if rv.strip() {
            parts.append(key + ":\n" + rv);
        }
    }
    return "[" + str(name) + "]\n" + _j("\n", parts);
}

impl _slot_seed(ir: any, nid: any) -> str {
    blocks: list[any] = [];
    for kv in _items(ir.get("knowledge")) {
        k = kv[1];
        if not isinstance(k, dict) {
            continue;
        }
        if nid not in list(_aslist(k.get("resident_on"))) {
            continue;
        }
        blocks.append(_render_knowledge(str(kv[0]), k));
    }
    if not blocks {
        return "";
    }
    return "\n\n"
        "Resources resident on this node — USE these (owned helpers must be imported, not "
        "reinvented; rules/data are authoritative):\n\n"
        + _j("\n\n", blocks);
}

impl _slot_args(creads: any, carries: any, types: any) -> str {
    parts: list[any] = [];
    for r in creads {
        c = carries.get(r) if isinstance(carries, dict) else None;
        jt = str(_jac_type(c.get("type"), types)[0]) if isinstance(c, dict) else "";
        if jt.startswith("list") {
            parts.append(f"list(_cap_seq(self.{_safe(r)}))");
        } elif jt.startswith("dict") {
            parts.append(f"dict(_cap_seq(self.{_safe(r)}))");
        } elif "any" in jt {
            parts.append(f"str(_cap_in(self.{_safe(r)}))");
        } elif jt == "str" {
            parts.append(f"str(_cap_in(self.{_safe(r)}))");
        } else {
            parts.append(f"self.{_safe(r)}");
        }
    }
    return _j(", ", parts);
}

impl _schematizable(t: str) -> str {
    s = str(t).strip();
    if (s == "dict") or (s == "dict[str, any]") {
        return "dict[str, str]";
    }
    if s == "list" {
        return "list[str]";
    }
    return s;
}

impl _consumer_hint(ir: any, carry: str) -> str {
    import ast;
    for kv in _items(ir.get("tools")) {
        t = kv[1];
        if not isinstance(t, dict) {
            continue;
        }
        body = textwrap.dedent(str(t.get("body") or ""));
        if not body.strip() {
            continue;
        }
        try {
            tree = ast.parse(body);
        } except Exception {
            continue;
        }
        for st in tree.body {
            if not (isinstance(st, ast.FunctionDef) or isinstance(st, ast.AsyncFunctionDef)) {
                continue;
            }
            for a in st.args.args {
                if str(a.arg) != str(carry) {
                    continue;
                }
                ann = a.annotation;
                if ann is None {
                    continue;
                }
                if isinstance(ann, ast.Name) and (str(ann.id) in ["dict", "list"]) {
                    return _schematizable(str(ann.id));
                }
            }
        }
    }
    return "";
}

impl _guard_literals(ir: any, carries: any) -> dict[str, any] {
    import re;
    out: dict[str, any] = {};
    for e in _list(ir.get("edges")) {
        g = str(e.get("guard") or "");
        m = re.match(r"\s*(?:not\s+)?([A-Za-z_]\w*)\s*==\s*(.+)$", g);
        if not m {
            continue;
        }
        fld = str(m.group(1));
        rhs: str = str(m.group(2)).strip();
        if not (rhs.startswith("\"") or rhs.startswith("'")) {
            rhs = str(re.split(r"[\s(]", rhs, maxsplit=1)[0]);
        }
        val = rhs.strip("\"'");
        if not val {
            continue;
        }
        if val.lower() in ["true", "false"] {
            continue;
        }
        if re.match(r"^-?\d+(\.\d+)?$", val) {
            continue;
        }
        if val in list(carries) {
            continue;
        }
        cur: list[any] = list(out.get(fld, []));
        if val not in cur {
            cur.append(val);
        }
        out[fld] = cur;
    }
    return out;
}

impl _is_deliverable_node(ir: any, n: any) -> bool {
    writes = _list(n.get("writes"));
    if not writes {
        return False;
    }
    w0 = str(writes[0]);
    for m in _list(ir.get("nodes")) {
        if not isinstance(m, dict) {
            continue;
        }
        if w0 in _list(m.get("reads")) and str(m.get("type", "")) in ["ACT", "RETURN"] {
            return True;
        }
    }
    consumed = False;
    for m in _list(ir.get("nodes")) {
        if isinstance(m, dict) and m.get("id") != n.get("id") and w0 in _list(m.get("reads")) {
            consumed = True;
        }
    }
    return not consumed;
}

impl _emit_slots(ir: any) -> str {
    out: list[any] = [];
    types = ir.get("types");
    wlk = _dict(ir.get("walker"));
    carries = _dict(wlk.get("carries"));
    gl_map = _guard_literals(ir, carries);
    for n in _list(ir.get("nodes")) {
        if not isinstance(n, dict) {
            continue;
        }
        nt = str(n.get("type", ""));
        if nt == "PARALLEL" {
            wname = _spawn_worker(n["id"]);
            wtools = "";
            wau = _dict(n.get("autonomy"));
            if isinstance(wau, dict) and wau.get("tools") {
                wreal = [
                    tt
                    for tt in _list(wau.get("tools"))
                    if str(tt).upper() not in PSEUDO_TOOLS
                ];
                if wreal {
                    wtools = f"(tools=[{_j(', ', [_safe(tt) for tt in wreal])}, *_skill_tools()])";
                }
            }
            _wopts: list[any] = [];
            if wtools {
                _wopts.append(str(wtools)[1:-1]);
            }
            _wbud = _slot_budget("str", types);
            if _wbud > 0 {
                _wopts.append(f"max_tokens={_wbud}");
            }
            _wllm = ("(" + _j(", ", _wopts) + ")") if _wopts else "";
            out.append(f"def {wname}(task: str) -> str by llm{_wllm};");
            wdoc = str(n.get("doc") or "").strip();
            wsem = (wdoc + " " if wdoc else "")
                + "You are ONE parallel worker handling a single sub-task from a larger fan-out. "
                    "Do just this sub-task fully and return a short result of what you did and "
                    "where any output landed.";
            out.append(f"sem {wname} = {_q(wsem)};");
            continue;
        }
        if nt not in GEN_TYPES {
            continue;
        }
        legacy_call = str(n.get("from_legacy") or "") == "CALL";
        slot = _slot_name(n["id"], carries);
        creads = [r for r in _list(n.get("reads")) if r in list(carries)][:SLOT_ARITY_CAP];
        if legacy_call and (not creads) and ("task" in list(carries)) {
            creads = ["task"];
        }
        params: list[any] = [];
        for r in creads {
            jt = _jac_type(carries[r].get("type"), types);
            pt = str(jt[0]);
            if "any" in pt {
                pt = pt.replace("any", "str");
            }
            params.append(f"{_safe(r)}: {pt}");
        }
        outt = n.get("output");
        ret = "str";
        if legacy_call {
            ret = "str";
        } elif outt and (outt in types) {
            ret = str(outt);
        } elif n.get("writes") {
            wf = _list(n.get("writes"))[0];
            if wf in carries {
                jt2 = _jac_type(carries[wf].get("type"), types);
                ret = str(jt2[0]);
            }
        }
        _mw = _multi_writes(n, carries, types);
        if "any" in ret {
            hint = "";
            _w0 = "";
            if n.get("writes") {
                _w0 = str(_list(n.get("writes"))[0]);
                hint = _consumer_hint(ir, _w0);
            }
            if _single_record_item(n, carries, types) {
                ret = "list["
                    + _emit_record_obj(
                        out, n["id"], _record_fields_for(n, _w0, carries, types), types
                    )
                    + "]";
            } else {
                ret = hint or ret.replace("any", "str");
            }
        }
        ret = _schematizable(ret);
        if _mw {
            _oname = _multi_out_type(n["id"], types);
            _fields: list[any] = [];
            for _w in _mw {
                _jt = _jac_type(carries[_w].get("type"), types);
                _pt = str(_jt[0]);
                _dv = str(_jt[1]);
                if _pt == "list[any]" {
                    _wrf = _record_fields_for(n, str(_w), carries, types);
                    _pt = ("list[" + _emit_record_obj(out, n["id"], _wrf, types) + "]")
                        if _wrf
                        else "list[str]";
                    _dv = "[]";
                } elif "any" in _pt and _pt.startswith("dict") {
                    _pt = "dict[str, str]";
                    _dv = "{}";
                } elif "any" in _pt {
                    _wh = _consumer_hint(ir, str(_w));
                    if _wh {
                        _pt = _wh;
                        _dv = "{}" if _wh.startswith("dict") else "[]";
                    } else {
                        _pt = "str";
                        _dv = "\"\"";
                    }
                }
                _pt = _schematizable(_pt);
                if _pt.startswith("dict") {
                    _dv = "{}";
                }
                if _pt.startswith("list") {
                    _dv = "[]";
                }
                _fields.append(f"    has {_safe(_w)}: {_pt} = {_dv};");
            }
            out.append(f"obj {_oname} {{");
            for _fl in _fields {
                out.append(_fl);
            }
            out.append("}");
            ret = _oname;
        }
        tools = "";
        au = _dict(n.get("autonomy"));
        if isinstance(au, dict) and au.get("tools") {
            real = [tt for tt in _list(au.get("tools")) if str(tt).upper() not in PSEUDO_TOOLS];
            if real {
                names = _j(", ", [_safe(tt) for tt in real]);
                tools = f"(tools=[{names}, *_skill_tools()])";
            }
        }
        psig = _j(", ", params);
        _opts: list[any] = [];
        if tools {
            _opts.append(str(tools)[1:-1]);
        }
        _bud = _slot_budget(ret, types);
        if _bud > 0 {
            _opts.append(f"max_tokens={_bud}");
        }
        _llmopts = ("(" + _j(", ", _opts) + ")") if _opts else "";
        out.append(f"def {slot}({psig}) -> {ret} by llm{_llmopts};");
        seed = _slot_seed(ir, n["id"]);
        doc = str(n.get("doc") or "");
        semtext = doc + seed;
        if ("task" in creads) and (not legacy_call) and (not _is_deliverable_node(ir, n)) {
            semtext = semtext
                + " SCOPE: `task` is background context for THIS step only. Do exactly this step "
                    "and return only its result. Any output-format or 'required content / literal "
                    "strings' checklist inside the task applies to the FINAL deliverable, not to "
                    "this step — do not produce the deliverable here.";
        }
        if (ret == "str") and n.get("writes") {
            wf0 = str(_list(n.get("writes"))[0]);
            lits = list(gl_map.get(wf0) or []);
            if lits {
                semtext = semtext
                    + " Answer with EXACTLY one of: "
                    + ", ".join(["'" + str(x) + "'" for x in lits])
                    + " — that exact string, nothing else.";
            }
        }
        if semtext.strip() {
            if seed {
                out.append(f"sem {slot} =\n{_block_lit(semtext)};");
            } else {
                out.append(f"sem {slot} = {_q(semtext)};");
            }
        }
        _esrc = _edit_source(n, carries, types, creads);
        if _esrc and (ret == "str") {
            out.append(f"def {slot}_edits({psig}) -> str by llm{_llmopts};");
            out.append(f"sem {slot}_edits =\n{_block_lit(semtext + _edit_mode_sem(_esrc))};");
        }
    }
    if "script" in list(carries) {
        out.append("def repair_script(script: str, error: str) -> str by llm;");
        out.append(
            "sem repair_script = \"The authored script failed at runtime with the given error. "
            "Return a COMPLETE, corrected, self-contained replacement script that fixes the error "
            "(and only what the error requires) — output runnable code only, no prose, no markdown "
            "fences.\";",
        );
    }
    return _j("\n", out);
}

impl _join_cond(lab: str, route_conds: dict[str, any], m2e: any, carries: any, types: any) -> str {
    if lab.startswith("__default__:") {
        sib = _list(route_conds.get(lab[len("__default__:"):], []));
        if not sib {
            return "";
        }
        alts: list[any] = [];
        for g in sib {
            c = _guard_to_cond(g, m2e, carries, types);
            if c {
                alts.append("(" + str(c) + ")");
            }
        }
        if not alts {
            return "";
        }
        return "not (" + _j(" or ", alts) + ")";
    }
    if lab.startswith("__nth__:") {
        rest = lab[len("__nth__:"):];
        idx = int(rest.split(":", 1)[0]);
        sibs = _list(route_conds.get(rest.split(":", 1)[1], []));
        if idx >= len(sibs) {
            return "";
        }
        mine = str(_guard_to_cond(sibs[idx], m2e, carries, types));
        if not mine {
            return "";
        }
        earlier: list[any] = [];
        for g2 in sibs[:idx] {
            c2 = _guard_to_cond(g2, m2e, carries, types);
            if c2 {
                earlier.append("(" + str(c2) + ")");
            }
        }
        if not earlier {
            return mine;
        }
        return "(" + mine + ") and not (" + _j(" or ", earlier) + ")";
    }
    return str(_guard_to_cond(lab, m2e, carries, types));
}

impl _guard_to_cond(
    guard: any, member_to_enum: any, carries: any = None, types: any = None
) -> str {
    g = str(guard).strip();
    m: any = re.match(r"(\w+)\s+in\s+\{(.+)\}\s*$", g);
    if m {
        fld = _safe(m.group(1));
        joined = _guard_set(str(m.group(1)), str(m.group(2)), member_to_enum, carries, types);
        return f"self.{fld} in [{joined}]";
    }
    m2: any = re.match(r"(\w+)\s*==\s*(['\"]?)(\w+)\2\s*$", g);
    if m2 {
        fld2 = _safe(m2.group(1));
        mem2 = str(m2.group(3));
        bt = _bool_guard(fld2, mem2, "==", carries, types);
        if bt {
            return bt;
        }
        cd2: any = carries or {};
        if m2.group(2) or (mem2 not in list(cd2)) {
            ev = _guard_value(str(m2.group(1)), str(m2.group(2)) + mem2 + str(m2.group(2)), member_to_enum, carries, types);
            if re.match(r"^[A-Za-z_]\w*\.\w+$", ev) and (not ev.startswith("self.")) {
                return f"self.{fld2} == {ev}";
            }
        }
    }
    cd: any = carries or {};
    subj: any = re.match(r"^(?:not\s+)?([A-Za-z_]\w*)", g);
    if cd and subj and (_safe(str(subj.group(1))) not in list(cd)) {
        return "True";
    }
    return _guard_expr(g, member_to_enum, carries, types);
}

impl _bool_guard(fld: str, rhs: str, op: str, carries: any, types: any) -> str {
    rl = str(rhs).strip().lower();
    if rl not in ["true", "false"] {
        return "";
    }
    want = (rl == "true");
    if op == "!=" {
        want = not want;
    }
    cd: any = carries or {};
    ct = "";
    if fld in list(cd) {
        ct = str(_jac_type(cd[fld].get("type"), (types or {}))[0]);
    }
    if ct == "bool" {
        return (f"self.{fld}") if want else (f"not self.{fld}");
    }
    if ct in ["str", "any"] {
        cmp = "==" if want else "!=";
        return f"str(self.{fld}).lower() {cmp} \"true\"";
    }
    return (f"self.{fld} == True") if want else (f"self.{fld} == False");
}

impl _guard_path_type(path: str, carries: any, types: any) -> str {
    cd: any = carries or {};
    td: any = types or {};
    steps = str(path).strip().split(".");
    if (not steps) or (steps[0] not in list(cd)) or (not isinstance(cd[steps[0]], dict)) {
        return "";
    }
    t = str(cd[steps[0]].get("type") or "").strip();
    for step in steps[1:] {
        od: any = td.get(t);
        fields: any = od.get("fields") if isinstance(od, dict) and (od.get("kind") == "object") else None;
        if (not isinstance(fields, dict)) or (step not in fields) {
            return "";
        }
        fdef: any = fields[step];
        t = str((fdef.get("type") if isinstance(fdef, dict) else fdef) or "").strip();
    }
    return "" if t in ["", "any"] else t;
}

impl _guard_value(path: str, tok: str, m2e: any, carries: any, types: any) -> str {
    t = str(tok).strip();
    td: any = types or {};
    pt = _guard_path_type(path, carries, types);
    ptd: any = td.get(pt);
    members: list[str] = [str(x) for x in _list(ptd.get("members"))]
        if isinstance(ptd, dict) and (ptd.get("kind") == "enum")
        else [];
    if (len(t) >= 2) and (t[0] in ["'", "\""]) and (t[-1] == t[0]) {
        return (pt + "." + t[1:-1]) if (t[1:-1] in members) else t;
    }
    tl = t.lower();
    if tl == "true" {
        return "True";
    }
    if tl == "false" {
        return "False";
    }
    if t in ["null", "None", "none"] {
        return "None";
    }
    if re.match(r"^-?\d+(\.\d+)?$", t) {
        return t;
    }
    de: any = re.match(r"^([A-Za-z_]\w*)\.(\w+)$", t);
    if de and isinstance(td.get(str(de.group(1))), dict) and (td[str(de.group(1))].get("kind") == "enum") {
        for mem in _list(td[str(de.group(1))].get("members")) {
            if str(mem).lower() == str(de.group(2)).lower() {
                return (_q(str(mem)) if (pt and (pt != str(de.group(1)))) else (str(de.group(1)) + "." + str(mem)));
            }
        }
    }
    if carries and (re.split(r"[.\[]", t)[0] in list(carries)) {
        return "self." + t;
    }
    if members or pt {
        return (pt + "." + t) if (t in members) else _q(t);
    }
    if t in m2e {
        return str(m2e[t]) + "." + t;
    }
    return _q(t);
}

impl _guard_set(path: str, body: str, m2e: any, carries: any, types: any) -> str {
    toks: list[str] = [
        str(x).strip()
        for x in re.findall(r"\s*('[^']*'|\"[^\"]*\"|[^,]+)\s*(?:,|$)", str(body))
        if str(x).strip()
    ];
    return _j(", ", [_guard_value(path, x, m2e, carries, types) for x in toks]);
}

impl _guard_expr(g: any, m2e: any, carries: any = None, types: any = None) -> str {
    s = str(g).strip();
    mi: any = re.match(r"(" + GUARD_PATH + r")\s+in\s+\{(.+)\}$", s);
    if mi {
        fp = str(mi.group(1));
        fld = _safe(fp) if re.match(r"^\w+$", fp) else fp;
        return f"self.{fld} in [{_guard_set(fp, str(mi.group(2)), m2e, carries, types)}]";
    }
    mc: any = re.match(r"(not\s+)?(" + GUARD_PATH + r")\s*(==|!=|>=|<=|>|<)\s*(.+)$", s);
    if mc {
        neg = "not " if mc.group(1) else "";
        left = "self." + str(mc.group(2));
        op = str(mc.group(3));
        rt: str = str(mc.group(4)).strip();
        if not (rt.startswith("\"") or rt.startswith("'")) {
            rt = str(re.split(r"[\s(]", rt, maxsplit=1)[0]);
        }
        if (op in ["==", "!="]) and re.match(r"^\w+$", str(mc.group(2))) {
            bg = _bool_guard(_safe(str(mc.group(2))), rt.strip("\"'"), op, carries, types);
            if bg {
                return neg + bg;
            }
        }
        rv = _guard_value(str(mc.group(2)), rt, m2e, carries, types);
        return f"{neg}{left} {op} {rv}";
    }
    mb: any = re.match(r"(not\s+)?(" + GUARD_PATH + r")$", s);
    if mb {
        neg = "not " if mb.group(1) else "";
        return neg + "self." + str(mb.group(2));
    }
    return "True";
}

impl _loop_cap(n: any) -> int {
    if not isinstance(n, dict) {
        return 0;
    }
    for k in ["cap", "max_iterations", "max_iters", "max_attempts", "bound", "limit"] {
        v = n.get(k);
        if (v is None) and isinstance(n.get("loop"), dict) {
            v = n["loop"].get(k);
        }
        try {
            if (v is not None) and (int(v) > 0) {
                return int(v);
            }
        } except Exception {}
    }
    return 0;
}

impl _loop_exits(nid: any, out_edges: any, edges: any) -> list[any] {
    outs: dict[str, list[str]] = {};
    for e in _list(edges) {
        if isinstance(e, dict) and (str(e.get("modality") or "").lower() != "forbidden") {
            outs.setdefault(str(e.get("from") or ""), []).append(str(e.get("to") or ""));
        }
    }
    exits: list[any] = [];
    for e2 in _list(out_edges) {
        seen: list[str] = [];
        stack: list[str] = [str(e2.get("to") or "")];
        back = False;
        while stack {
            x = stack.pop();
            if x == str(nid) {
                back = True;
                break;
            }
            if x in seen {
                continue;
            }
            seen.append(x);
            stack.extend(outs.get(x, []));
        }
        if not back {
            exits.append(e2);
        }
    }
    return exits;
}

impl _loop_exit_flow(exits: any, nidx: any, m2e: any, carries: any, types: any) -> str {
    guarded: list[any] = [];
    deflt = "";
    first = "";
    for e in _list(exits) {
        ti = nidx.get(e.get("to"));
        if not ti {
            continue;
        }
        tgt = str(ti[0]);
        first = first or tgt;
        g = str(e.get("guard") or "");
        if g.strip().lower() not in GUARD_SENTINELS {
            guarded.append([g, tgt]);
        } elif not deflt {
            deflt = tgt;
        }
    }
    last = deflt or first;
    if not last {
        return "";
    }
    if (not guarded) or ((not deflt) and (len(guarded) == 1)) {
        return f"visit [-->][?:{last}];";
    }
    parts: list[str] = [];
    i = 0;
    for gp in guarded {
        gpp: any = gp;
        kw = "if" if i == 0 else "elif";
        parts.append(f"{kw} {_guard_expr(gpp[0], m2e, carries, types)} {{ visit [-->][?:{gpp[1]}]; }}");
        i += 1;
    }
    parts.append(f"else {{ visit [-->][?:{last}]; }}");
    return " ".join(parts);
}

impl _emit_flow(
    out_edges: any, nid: any, nidx: any, m2e: any, carries: any = None, types: any = None
) -> list[any] {
    lines: list[any] = [];
    guarded: list[any] = [];
    fwd_all: list[any] = [];
    fwd_default = "";
    first_fwd = "";
    sentinels = GUARD_SENTINELS;
    for e in out_edges {
        ti = nidx.get(e.get("to"));
        if not ti {
            continue;
        }
        tgt = str(ti[0]);
        g = str(e.get("guard") or "");
        real = g if (g.strip().lower() not in sentinels) else "";
        if real {
            guarded.append([real, tgt]);
        }
        if str(e.get("to")) != str(nid) {
            if not first_fwd {
                first_fwd = tgt;
            }
            if (not real) and (not fwd_default) {
                fwd_default = tgt;
            }
            if (not real) and (tgt not in fwd_all) {
                fwd_all.append(tgt);
            }
        }
    }
    deflt = fwd_default or first_fwd;
    if guarded {
        i = 0;
        for gp in guarded {
            gpp: any = gp;
            kw = "if" if i == 0 else "elif";
            lines.append(
                f"        {kw} {_guard_expr(gpp[0], m2e, carries, types)} {{ visit "
                f"[-->][?:{gpp[1]}]; }}",
            );
            i += 1;
        }
        if deflt {
            lines.append(f"        else {{ visit [-->][?:{deflt}]; }}");
        } else {
            lines.append("        else { disengage; }");
        }
    } elif len(fwd_all) > 1 {
        for t in fwd_all {
            lines.append(f"        visit [-->][?:{t}];");
        }
    } elif deflt {
        lines.append(f"        visit [-->][?:{deflt}];");
    } else {
        lines.append("        visit [-->];");
    }
    return lines;
}

impl _exec_repair_lines(tgt: any, aarg: str, tt: str) -> list[any] {
    asn = "";
    if tgt and ((tt == "str") or (tt == "any")) {
        asn = "self." + _safe(str(tgt)) + " = str(_r[\"path\"]); ";
    }
    return [
        "        _att = 0; _ok = False;",
        "        while (_att <= 2) and (not _ok) {",
        "            _r = _exec_script_try(self.script" + aarg + ");",
        "            if _r[\"ok\"] { " + asn + "_ok = True; }",
        "            elif _att < 2 { self.script = str(_strip_fences(repair_script(self.script, "
        "str(_r[\"error\"])))); }",
        "            _att += 1;",
        "        }",
    ];
}

impl _emit_walker(ir: any) -> list[any] {
    wlk = _dict(ir.get("walker"));
    fm = _dict(ir.get("_frontmatter"));
    name = wlk.get("name") or (_camel(fm.get("name", "agent")) + "Agent");
    carries = _dict(wlk.get("carries"));
    types = ir.get("types");
    nidx = _node_index(ir);
    edges = _list(ir.get("edges"));

    code_owned = _code_written_carries(ir);
    member_to_enum: dict[str, any] = {};
    for kv in _items(types) {
        td = kv[1];
        if isinstance(td, dict) and td.get("kind") == "enum" {
            for mem in _list(td.get("members")) {
                member_to_enum[mem] = kv[0];
            }
        }
    }

    out: list[any] = [f"walker {name} {{"];
    out.append("    has task: str;");
    for kv2 in _items(carries) {
        if kv2[0] == "task" {
            continue;
        }
        c2 = kv2[1];
        jt2 = _jac_type(c2.get("type"), types);
        out.append(f"    has {_safe(kv2[0])}: {jt2[0]} = {jt2[1]};");
    }
    ckeys = list(carries);
    gflds: list[any] = [];
    for e0 in edges {
        g0 = e0.get("guard");
        if not g0 {
            continue;
        }
        gm: any = re.match(r"\s*(\w+)\s*(?:in|==)\s", str(g0));
        if not gm {
            gm = re.match(r"^\s*(?:not\s+)?([A-Za-z_]\w*)\s*$", str(g0));
            if gm and (str(gm.group(1)).strip().lower() in GUARD_SENTINELS) {
                gm = None;
            }
        }
        if gm {
            gf = _safe(gm.group(1));
            if (gf not in ckeys) and (gf not in gflds) and (gf != "task") {
                gflds.append(gf);
            }
        }
    }
    for gf2 in gflds {
        out.append(f"    has {gf2}: any = None;");
        ckeys.append(gf2);
    }
    out.append("    has `report: str = \"\";");
    out.append("");

    route_field = "op";
    for kv3 in _items(carries) {
        c3 = kv3[1];
        base = str(c3.get("type", "")).split("[")[0].strip();
        if (base in types) and types[base].get("kind") == "enum" {
            route_field = str(kv3[0]);
            break;
        }
    }

    _ntype_of: dict[str, any] = {};
    for _jn in _list(ir.get("nodes")) {
        if isinstance(_jn, dict) {
            _ntype_of[str(_jn.get("id"))] = str(_jn.get("type") or "").upper();
        }
    }
    _succ: dict[str, any] = {};
    for _je in edges {
        if not isinstance(_je, dict) {
            continue;
        }
        _succ.setdefault(str(_je.get("from")), []).append(str(_je.get("to")));
    }
    _entry_id: str = "";
    for _jn0 in _list(ir.get("nodes")) {
        if isinstance(_jn0, dict) {
            _entry_id = str(_jn0.get("id"));
            break;
        }
    }
    _elabel: dict[tuple[str, str], str] = {};
    _route_conds: dict[str, any] = {};
    for _je2 in edges {
        if not isinstance(_je2, dict) {
            continue;
        }
        _g2 = _je2.get("guard") if (_je2.get("guard") is not None) else _je2.get("when");
        _gl = str(_g2 or "").strip();
        _fr = str(_je2.get("from"));
        _to = str(_je2.get("to"));
        if _gl and (_gl.lower() not in GUARD_SENTINELS) {
            _elabel[(_fr, _to)] = _gl;
            if _ntype_of.get(_fr, "") in ["BRANCH", "LOOP"] {
                _route_conds.setdefault(_fr, []).append(_gl);
                _elabel[(_fr, _to)] = "__nth__:" + str(len(_route_conds[_fr]) - 1) + ":" + _fr;
            }
        } elif _ntype_of.get(_fr, "") in ["BRANCH", "LOOP"] {
            _elabel[(_fr, _to)] = "__default__:" + _fr;
        } else {
            _elabel[(_fr, _to)] = "";
        }
    }
    _ctx: dict[str, any] = {};
    _stk: list[any] = [[_entry_id, []]];
    _walked = 0;
    while _stk {
        _cur = _stk.pop();
        _cx = str(_cur[0]);
        _cg = sorted(set(_cur[1]));
        _seenl = _ctx.setdefault(_cx, []);
        if _cg in _seenl {
            continue;
        }
        _seenl.append(_cg);
        _walked += 1;
        if _walked > 20000 {
            break;
        }
        for _nx in _succ.get(_cx, []) {
            _lab = str(_elabel.get((_cx, str(_nx)), ""));
            _stk.append([str(_nx), list(_cg) + ([_lab] if _lab else [])]);
        }
    }
    join_indeg: dict[str, any] = {};
    for _jn2 in _list(ir.get("nodes")) {
        if not isinstance(_jn2, dict) {
            continue;
        }
        _jid = str(_jn2.get("id"));
        _ins = [_e for _e in edges if isinstance(_e, dict) and str(_e.get("to")) == _jid];
        if len(_ins) < 2 {
            continue;
        }
        _ok = True;
        _terms: list[any] = [];
        for _ie in _ins {
            _fr2 = str(_ie.get("from"));
            _lab2 = str(_elabel.get((_fr2, _jid), ""));
            _mod = str(_ie.get("modality") or "mandatory");
            if _fr2 == _jid {
                _ok = False;
                break;
            }
            if (_mod != "mandatory") and (not _lab2) {
                _ok = False;
                break;
            }
            _sets = _ctx.get(_fr2);
            if not _sets {
                continue;
            }
            _terms.append([[sorted(set(_st)) for _st in _sets], _lab2]);
        }
        if (not _ok) or (len(_terms) < 2) {
            continue;
        }
        _seen: list[any] = [];
        _stack: list[any] = list(_succ.get(_jid, []));
        _cyc = False;
        while _stack {
            _x = _stack.pop();
            if _x == _jid {
                _cyc = True;
                break;
            }
            if _x in _seen {
                continue;
            }
            _seen.append(_x);
            for _y in _succ.get(_x, []) {
                _stack.append(_y);
            }
        }
        if _cyc {
            continue;
        }
        _parts: list[any] = [];
        _dyn = False;
        for _t2 in _terms {
            _conds: list[any] = [];
            _alts: list[any] = [];
            _always = False;
            _routes: list[any] = _list(_t2[0]);
            if len(_routes) > 8 {
                _shared: any = set(_list(_routes[0]));
                for _r9 in _routes[1:] {
                    _shared = _shared & set(_list(_r9));
                }
                _routes = [sorted(_shared)];
            }
            for _route in _routes {
                _rc: list[any] = [];
                for _lab3 in _list(_route) {
                    _c = _join_cond(str(_lab3), _route_conds, member_to_enum, carries, types);
                    if _c {
                        _rc.append("(" + _c + ")");
                    }
                }
                if not _rc {
                    _always = True;
                    break;
                }
                _alts.append("(" + _j(" and ", _rc) + ")");
            }
            _alts = list(dict.fromkeys(_alts));
            if (not _always) and _alts {
                _conds.append(_alts[0] if len(_alts) == 1 else "(" + _j(" or ", _alts) + ")");
            }
            _own = str(_t2[1]);
            if _own {
                _c2 = _join_cond(_own, _route_conds, member_to_enum, carries, types);
                if _c2 {
                    _conds.append("(" + _c2 + ")");
                } elif not _own.startswith("__default__:") {
                    _ok = False;
                    break;
                }
            }
            if _conds {
                _parts.append("(1 if (" + _j(" and ", _conds) + ") else 0)");
                _dyn = True;
            } else {
                _parts.append("1");
            }
        }
        if not _ok {
            continue;
        }
        if not _dyn {
            join_indeg[_jid] = str(len(_parts));
            continue;
        }
        join_indeg[_jid] = "max(1, " + _j(" + ", _parts) + ")";
    }

    spawn_sibs: list[any] = [];
    for n in _list(ir.get("nodes")) {
        if not isinstance(n, dict) {
            continue;
        }
        nid = n["id"];
        arch = _arch(nid, types);
        ntype = n.get("type");
        writes = _list(n.get("writes"));
        reads = _list(n.get("reads"));
        out_edges = [e for e in edges if e.get("from") == nid];
        out.append(f"    can n_{_safe(nid)} with {arch} entry {{");
        if str(nid) in join_indeg {
            out.append(
                f"        if not _join_arrive({_q(str(nid))}, {join_indeg[str(nid)]}) {{ return; }}"
            );
        }
        out.append(f"        _progress({_q(nid)});");

        if ntype == "RETURN" {
            out.append(f"        self.report = {_terminal_report(name, ir, carries, types)};");
            out.append("        disengage;");
            out.append("    }");
            out.append("");
            continue;
        }

        body: list[any] = [];
        can_dispatch = ("args" in ckeys) and (route_field in ckeys);
        if (ntype == "DELEGATE") and (str(n.get("from_legacy") or "") == "CALL") {
            tgtc = writes[0] if writes else None;
            slot = _slot_name(nid, carries);
            ccreads = [r for r in reads if r in ckeys][:SLOT_ARITY_CAP];
            if (not ccreads) and ("task" in ckeys) {
                ccreads = ["task"];
            }
            callc = f"{slot}({_slot_args(ccreads, carries, types)})";
            if "script" in ckeys {
                body.append(f"        self.script = str(_strip_fences({callc}));");
                ttc = str(_jac_type(carries[tgtc].get("type"), types)[0])
                    if (tgtc and (tgtc in ckeys))
                    else "str";
                for fl in _exec_repair_lines(tgtc, "", ttc) {
                    body.append(fl);
                }
            } else {
                body.append(_slot_assign(tgtc, callc, carries, types, code_owned));
            }
        } elif ntype in GEN_TYPES {
            creads = [r for r in reads if r in ckeys][:SLOT_ARITY_CAP];
            call_args = _slot_args(creads, carries, types);
            call = f"{_slot_name(nid, carries)}({call_args})";
            tgt = writes[0] if writes else None;
            mw = _multi_writes(n, carries, types);
            if mw {
                body.append(_llm_trace_in(_slot_name(nid, carries), creads));
                body.append(f"        _rw = {call};");
                body.append("        _tui_llm_out(str(_rw));");
                for _w in mw {
                    _wt = str(_jac_type(carries[_w].get("type"), types)[0]);
                    if (str(_w) in list(code_owned)) and (_wt != "str") {
                        continue;
                    }
                    _fx = f"_field(_rw, {_q(str(_w))})";
                    if _wt == "str" {
                        _fx = f"_strip_fences({_fx})";
                    }
                    if _wt.startswith("list") {
                        _fx = f"_record_items(_clean_strlist(_as_list_carry({_fx})))";
                        if (_wt == "list[any]") and _record_fields_for(n, str(_w), carries, types) {
                            _fx = f"_record_dicts({_fx}, {_q(_arch(nid, types) + 'Item')})";
                        }
                    }
                    body.append(_assign_carry(str(_w), _fx, carries, types));
                }
            } elif tgt and (tgt in ckeys) {
                tt = _jac_type(carries[tgt].get("type"), types)[0];
                val = call;
                if tt == "str" {
                    val = f"str(_strip_fences({call}))";
                }
                if str(tt).startswith("list") {
                    val = f"_record_items(_clean_strlist(_as_list_carry({call})))";
                    _ri = _single_record_item(n, carries, types);
                    if _ri {
                        val = f"_record_dicts({val}, {_q(_ri)})";
                    }
                    val = f"list({val})";
                }
                body.append(_llm_trace_in(_slot_name(nid, carries), creads));
                if (str(tgt) in list(code_owned)) and (str(tt) != "str") {
                    body.append(
                        f"        {call};  # advisory only: '{tgt}' is code-produced — model text "
                        f"must not clobber the object",
                    );
                    body.append("        _tui_llm_out(\"(advisory)\");");
                } else {
                    _esrc2 = _edit_source(n, carries, types, creads) if tt == "str" else "";
                    if _esrc2 {
                        _es = _safe(_esrc2);
                        body.append(f"        if len(str(self.{_es})) >= {EDIT_MODE_MIN_CHARS} {{");
                        body.append(
                            f"            _ed = str({_slot_name(nid, carries)}_edits({call_args}));"
                        );
                        body.append(f"            _ap = str(_apply_edits(str(self.{_es}), _ed));");
                        body.append(
                            f"            if _ap {{ self.{_safe(tgt)} = _ap; }} else {{ "
                            f"self.{_safe(tgt)} = {val}; }}",
                        );
                        body.append(f"        }} else {{ self.{_safe(tgt)} = {val}; }}");
                    } else {
                        body.append(f"        self.{_safe(tgt)} = {val};");
                    }
                    if tt == "str" {
                        body.append(
                            f"        if not str(self.{_safe(tgt)}).strip() {{ _nothink_push(); "
                            f"self.{_safe(tgt)} = {val}; _nothink_pop(); }}",
                        );
                    }
                    body.append(f"        _tui_llm_out(self.{_safe(tgt)});");
                    xi = 1;
                    for xw in writes[1:] {
                        if (str(xw) not in ckeys) or (str(xw) in list(code_owned)) {
                            continue;
                        }
                        body.append(
                            _assign_carry(
                                str(xw),
                                f"_unwrap(self.{_safe(tgt)}, {_q(str(xw))}, {xi}, False)",
                                carries,
                                types,
                            ),
                        );
                        xi += 1;
                    }
                }
                if (ntype in ["GENERATE", "DELEGATE"]) and (tgt == "script") {
                    au_fold = _dict(n.get("autonomy"));
                    runtool = "";
                    for tt in _list(au_fold.get("tools")) {
                        tl = str(tt).lower();
                        if ("run" in tl) or ("exec" in tl) {
                            runtool = _toolfn_prefix(str(tt));
                        }
                    }
                    if runtool {
                        datacarry = "";
                        for w3 in writes {
                            if (str(w3) != "script") and (w3 in ckeys) and (not datacarry) {
                                dt = _jac_type(carries[w3].get("type"), types)[0];
                                if str(dt).startswith("list") {
                                    datacarry = str(w3);
                                }
                            }
                        }
                        if datacarry {
                            body.append(
                                f"        self.{_safe(datacarry)} = list(_unstash({_q(datacarry)}) "
                                f"or _exec_var(self.script, {_q(datacarry)}));",
                            );
                        } else {
                            body.append(f"        {runtool}(self.script);");
                        }
                    } else {
                        aarg = ", self.args" if ("args" in ckeys) else "";
                        artW = "";
                        for w2 in writes {
                            if (w2 != "script") and (w2 in ckeys) and (not artW) {
                                artW = str(w2);
                            }
                        }
                        if artW {
                            w2t = str(_jac_type(carries[artW].get("type"), types)[0]);
                            for fl in _exec_repair_lines(artW, aarg, w2t) {
                                body.append(fl);
                            }
                        }
                    }
                }
            } else {
                body.append(f"        {call};");
            }
        } elif ntype == "ESCALATE" {
            ansE = str(writes[0]) if writes else "";
            stE = str(escalate_status_carry(nid));
            atE = str(carries[ansE].get("type") or "str") if (ansE and (ansE in ckeys)) else "str";
            optE = "None";
            if (atE in types)
                and isinstance(types[atE], dict)
                and (types[atE].get("kind") == "enum")
            {
                optE = "[" + _j(", ", [_q(str(m)) for m in _list(types[atE].get("members"))]) + "]";
            } elif atE.strip().lower() == "bool" {
                optE = "[\"yes\", \"no\"]";
            }
            opsE = _j(
                ", ",
                [
                    ("[" + _q(str(r)) + ", self." + _safe(str(r)) + "]")
                    for r in reads
                    if (r in ckeys) and (str(r) != "task")
                ],
            );
            toE = "None";
            if n.get("timeout") is not None {
                try {
                    toE = str(float(str(n.get("timeout"))));
                } except Exception {
                    toE = "None";
                }
            }
            body.append(
                f"        _esc = _sigil_escalate({_q(str(nid))}, {_q(str(n.get('doc') or ''))}, "
                f"[{opsE}], {optE}, {toE}, {_q(atE)});",
            );
            if stE in ckeys {
                body.append(_assign_carry(stE, "_field(_esc, \"status\")", carries, types));
            }
            if ansE and (ansE in ckeys) {
                body.append("        if str(_field(_esc, \"status\")) == \"answered\" {");
                body.append(
                    "    " + _assign_carry(ansE, "_field(_esc, \"answer\")", carries, types)
                );
                body.append("        }");
            }
        } elif ntype == "BRANCH" {
            stR = _node_tool(ir, nid, n);
            if stR and writes {
                exprR = _toolfn_prefix(str(stR[0]))
                    + "("
                    + _bind_args(stR[1], reads, carries, types)
                    + ")";
                for alR in _assign_writes(writes, exprR, carries, types) {
                    body.append(alR);
                }
            }
            branches: list[any] = [];
            default_target = "";
            for e in out_edges {
                tinfo = nidx.get(e.get("to"));
                if not tinfo {
                    continue;
                }
                tgt2 = tinfo[0];
                g = e.get("guard");
                if g and (str(g).strip().lower() not in GUARD_SENTINELS) {
                    branches.append([_guard_to_cond(g, member_to_enum, carries, types), tgt2]);
                } else {
                    default_target = str(tgt2);
                }
            }
            for (i, br) in enumerate(branches) {
                brc: any = br;
                kw = "if" if i == 0 else "elif";
                body.append(f"        {kw} {brc[0]} {{ visit [-->][?:{brc[1]}]; }}");
            }
            if default_target {
                if branches {
                    body.append(f"        else {{ visit [-->][?:{default_target}]; }}");
                } else {
                    body.append(f"        visit [-->][?:{default_target}];");
                }
            } elif len(list(branches)) > 1 {
                genR = str(n.get("_generated") or "");
                baseR = genR[len("recover:"):] if genR.startswith("recover:") else "";
                if baseR and (str(nid) == baseR + "__check") {
                    errR = "";
                    for nR in _list(ir.get("nodes")) {
                        if isinstance(nR, dict) and (str(nR.get("id")) == baseR) {
                            errR = str(nR.get("outcome_error") or "");
                        }
                    }
                    detR = (" + \": \" + str(self." + _safe(errR) + ")[:300]")
                        if (errR and (errR in ckeys))
                        else "";
                    body.append(
                        f"        else {{ raise RuntimeError(\"unrecovered failure: '{baseR}' "
                        f"failed and its recovery is exhausted\"{detR}); }}",
                    );
                } else {
                    body.append(
                        f"        else {{ raise RuntimeError(\"route dead-end at {nid}: no guard "
                        f"matched — discriminator value outside the route's guard set\"); }}",
                    );
                }
            } elif branches {
                only_target = str(branches[0][1]);
                body.append(f"        else {{ visit [-->][?:{only_target}]; }}");
            }
            if (not branches) and (not default_target) {
                body.append("        visit [-->];");
            }
        } elif ntype == "OBSERVE" {
            tgt3 = writes[0] if writes else None;
            st3 = _node_tool(ir, nid, n);
            if st3 {
                expr3 = _toolfn_prefix(str(st3[0]))
                    + "("
                    + _bind_args(st3[1], reads, carries, types)
                    + ")";
                for al3 in _assign_writes(writes, expr3, carries, types, bool(n.get("outcome"))) {
                    body.append(al3);
                }
            } elif can_dispatch and tgt3 and (tgt3 in ckeys) {
                body.append(
                    f"        self.{_safe(tgt3)} = _run_sense(self.{route_field}.name, self.args);"
                );
            } else {
                body.append(f"        # OBSERVE {nid} (no recognized tool dispatch)");
            }
        } elif ntype == "ACT" {
            tgt5 = writes[0] if writes else "artifact";
            wt5 = str(tgt5);
            if (not writes) and (wt5 == "artifact") {
                for rc0 in reads {
                    if (rc0 in ckeys) and (wt5 == "artifact") {
                        wt5 = str(rc0);
                    }
                }
            }
            tt5 = "str";
            if tgt5 in ckeys {
                tt5 = str(_jac_type(carries[tgt5].get("type"), types)[0]);
            }
            canA = (tt5 == "str") or (tt5 == "any");
            wl = "str(" if (tt5 == "str") else "";
            wr = ")" if (tt5 == "str") else "";
            expr = "";
            exprlines: list[any] = [];
            if ("script" in reads) and ("script" in ckeys) and (tgt5 in ckeys) {
                aarg = ", self.args" if ("args" in ckeys) else "";
                exprlines = _exec_repair_lines(tgt5, aarg, tt5);
            } elif ("data" in reads)
                and ("data" in ckeys)
                and ("args" in ckeys)
                and (tgt5 in ckeys)
            {
                expr = "_emit(self.data, self.args)";
            } elif can_dispatch
                and (tgt5 in ckeys)
                and (str(n.get("owner_declared") or "") != "model")
            {
                expr = "_run_act(self." + route_field + ".name, self.args)";
            }
            stA = _node_tool(ir, nid, n);
            tool_exprA = False;
            if (not expr) and stA {
                expr = _toolfn_prefix(str(stA[0]))
                    + "("
                    + _bind_args(stA[1], reads, carries, types, wt5)
                    + ")";
                tool_exprA = True;
            }
            if (not expr) {
                _dest5 = "";
                for rd5 in reads {
                    if (rd5 in ckeys)
                        and _is_input_carry(str(rd5), carries)
                        and _out_path_name(str(rd5))
                        and (str(wt5) not in _INTERMEDIATES)
                    {
                        _dest5 = "self." + _safe(str(rd5));
                        break;
                    }
                }
                for rc in reads {
                    if (rc in ckeys)
                        and (rc != "artifact")
                        and (not expr)
                        and (str(rc) != str(_dest5)[5:])
                    {
                        if str(_jac_type(carries[rc].get("type"), types)[0]) == "str" {
                            _on5 = "_outname(self.task, " + _q(_safe(str(rc)) + ".out") + ")";
                            if _dest5 {
                                _on5 = "(" + _dest5 + " or " + _on5 + ")";
                            }
                            expr = f"_write_artifact(str(self.{_safe(str(rc))}), {_on5})";
                        }
                    }
                }
            }
            if exprlines {
                for el in exprlines {
                    body.append(el);
                }
            } elif expr and tool_exprA {
                for alA in _assign_writes(writes, expr, carries, types, bool(n.get("outcome"))) {
                    body.append(alA);
                }
            } elif expr {
                body.append(_assign_carry(tgt5, expr, carries, types));
            } else {
                body.append(f"        # ACT {nid} (no recognized tool dispatch)");
            }
        } elif ntype == "CALL" {
            proc = str(n.get("procedure") or "").strip();
            tgtP = writes[0] if writes else None;
            stP = _node_tool(ir, proc, {"tool": proc}) if proc else [];
            if stP {
                exprP = _toolfn_prefix(str(stP[0]))
                    + "("
                    + _bind_args(stP[1], reads, carries, types)
                    + ")";
                for alP in _assign_writes(writes, exprP, carries, types, bool(n.get("outcome"))) {
                    body.append(alP);
                }
            } elif proc {
                argP = "self.task";
                for rP in reads {
                    if (rP in ckeys) and (argP == "self.task") {
                        argP = "str(self." + _safe(str(rP)) + ")";
                    }
                }
                exprP2 = f"_call_skill({_q(proc)}, {argP})";
                if tgtP and (tgtP in ckeys) {
                    body.append(_assign_carry(tgtP, exprP2, carries, types));
                } else {
                    body.append(f"        {exprP2};");
                }
            } else {
                body.append(f"        # CALL {nid} (no procedure named)");
            }
        } elif ntype == "LOOP" {
            stL = _node_tool(ir, nid, n);
            if stL {
                expr = _toolfn_prefix(str(stL[0]))
                    + "("
                    + _bind_args(stL[1], reads, carries, types)
                    + ")";
                for alL in _assign_writes(writes, expr, carries, types) {
                    body.append(alL);
                }
            } else {
                body.append(f"        # LOOP {nid}");
            }
        } elif ntype == "PARALLEL" {
            sib_name = str(name) + _camel(nid) + "Sib";
            worker = _spawn_worker(nid);
            spawn_sibs.append([sib_name, worker]);
            conc = _dict(n.get("concurrency"));
            iso = str(conc.get("isolation") or "shared_read");
            list_src = "";
            for r in reads {
                if (r in ckeys) and str(carries[r].get("type") or "").strip().startswith("list") {
                    list_src = str(r);
                    break;
                }
            }
            if list_src {
                tasks_expr = f"[str(_x) for _x in self.{_safe(list_src)}]";
            } elif isinstance(conc.get("spawn"), list) and conc.get("spawn") {
                tasks_expr = "[" + _j(", ", [_q(str(s)) for s in _list(conc.get("spawn"))]) + "]";
            } else {
                tasks_expr = "[self.task]";
            }
            body.append(
                f"        # PARALLEL {nid}: fan out workers concurrently (isolation: {iso}; "
                f"siblings write-isolated by idx, worktree isolation deferred to host runtime)",
            );
            body.append(f"        _tasks = {tasks_expr};");
            body.append(
                f"        _futs = [flow (root spawn {sib_name}(task=_t, idx=_i)) for (_i, _t) in "
                f"enumerate(_tasks)];",
            );
            body.append("        _sibs = [wait _f for _f in _futs];");
            agg = str(writes[0]) if writes else "";
            if agg and (agg in ckeys) {
                if str(_jac_type(carries[agg].get("type"), types)[0]) == "str" {
                    body.append(
                        f"        self.{_safe(agg)} = \"\\n\\n\".join([str(_s.result) for _s in "
                        f"_sibs]);",
                    );
                } else {
                    body.append(_assign_carry(agg, "[_s.result for _s in _sibs]", carries, types));
                }
            } else {
                body.append("        _spawn_results = [_s.result for _s in _sibs];");
            }
        } elif ntype == "COMPUTE" {
            stC = _node_tool(ir, nid, n);
            if stC {
                surfC = str(stC[2]) if len(list(stC)) > 2 else "";
                wtC = "";
                if surfC.startswith("ACT") {
                    wtC = str(writes[0]) if writes else "";
                    if not wtC {
                        for rcC in reads {
                            if (rcC in ckeys) and (not wtC) {
                                wtC = str(rcC);
                            }
                        }
                    }
                }
                expr = _toolfn_prefix(str(stC[0]))
                    + "("
                    + _bind_args(stC[1], reads, carries, types, wtC)
                    + ")";
                for alC in _assign_writes(writes, expr, carries, types, bool(n.get("outcome"))) {
                    body.append(alC);
                }
            } elif n.get("body") {
                tgtC = writes[0] if writes else None;
                inb = textwrap.dedent(str(n.get("body"))).strip();
                if tgtC and ("\n" not in inb) and inb.startswith("self.") {
                    body.append("        " + inb + ";");
                } else {
                    body.append(f"        # COMPUTE {nid} (inline body not lowerable)");
                }
            } else {
                body.append(f"        # COMPUTE {nid}");
            }
        }

        okO = str(n.get("outcome") or "");
        errO = str(n.get("outcome_error") or "");
        if okO and (okO in ckeys) and body {
            cutO = len(body);
            for (iO, blO0) in enumerate(body) {
                if (cutO == len(body)) and str(blO0).strip().startswith("_rw = ") {
                    cutO = iO + 1;
                }
            }
            fitO: list[any] = body[cutO:];
            wrapO: list[any] = ["        try {"];
            for blO in body[:cutO] {
                wrapO.append("    " + str(blO).replace("\n", "\n    "));
            }
            wrapO.append(f"            self.{_safe(okO)} = True;");
            if errO and (errO in ckeys) {
                wrapO.append(f"            self.{_safe(errO)} = \"\";");
            }
            wrapO.append("        } except Exception as _rec_e {");
            wrapO.append(f"            self.{_safe(okO)} = False;");
            if errO and (errO in ckeys) {
                wrapO.append(
                    f"            self.{_safe(errO)} = type(_rec_e).__name__ + \": \" + "
                    f"str(_rec_e)[:300];",
                );
            }
            wrapO.append("        }");
            if fitO {
                wrapO.append(f"        if self.{_safe(okO)} {{");
                wrapO.append("            try {");
                for flO in fitO {
                    wrapO.append("        " + str(flO).replace("\n", "\n        "));
                }
                wrapO.append("            } except Exception {");
                wrapO.append("                _rw = None;");
                wrapO.append("            }");
                wrapO.append("        }");
            }
            body = wrapO;
        }
        has_flow = False;
        for b in body {
            if ("visit" in b) or ("disengage" in b) {
                has_flow = True;
            }
        }
        _xg = _extractor_writes(n, carries, types) if ntype in GEN_TYPES else [];
        if _xg and body and (not has_flow) {
            _xcond = " and ".join(["str(self." + _safe(str(_w2)) + ").strip()" for _w2 in _xg]);
            _gbody: list[any] = ["        if not (" + _xcond + ") {"];
            for _bl in body {
                _gbody.append("    " + str(_bl).replace("\n", "\n    "));
            }
            _gbody.append("        }");
            body = _gbody;
        }
        if not has_flow {
            flow_lines: list[any] = _emit_flow(
                out_edges, nid, nidx, member_to_enum, carries, types
            );
            lcap = _loop_cap(n) if str(ntype or "").upper() == "LOOP" else 0;
            ladv = _loop_exit_flow(_loop_exits(nid, out_edges, edges), nidx, member_to_enum, carries, types)
                if lcap
                else "";
            if lcap and ladv and (len(list(out_edges)) > 1) {
                body.append(f"        if _sigil_loop_tick({_q(str(nid))}) >= {lcap} {{ {ladv} }}");
                body.append("        else {");
                for fl in flow_lines {
                    body.append("    " + str(fl).replace("\n", "\n    "));
                }
                body.append("        }");
            } else {
                for fl in flow_lines {
                    body.append(fl);
                }
            }
        }
        for b2 in body {
            out.append(b2);
        }
        out.append("    }");
        out.append("");
    }
    out.append("}");
    for sp in spawn_sibs {
        spp: any = sp;
        out.append("");
        out.append(f"walker {spp[0]} {{");
        out.append("    has task: str;");
        out.append("    has idx: int = 0;");
        out.append("    has result: str = \"\";");
        out.append("    has ok: bool = True;");
        out.append("    can run with Root entry {");
        out.append("        try {");
        out.append(f"            self.result = str({spp[1]}(self.task));");
        out.append("        } except Exception as _e {");
        out.append("            self.result = \"spawn worker error: \" + str(_e)[:200];");
        out.append("            self.ok = False;");
        out.append("        }");
        out.append("    }");
        out.append("}");
    }
    return [_j("\n", out), name];
}

impl _emit_nodes(ir: any) -> str {
    types = ir.get("types");
    out: list[any] = [];
    for n in _list(ir.get("nodes")) {
        if isinstance(n, dict) and n.get("id") {
            out.append(f"node {_arch(n['id'], types)} {{}}");
        }
    }
    return _j("\n", out);
}

impl _emit_run(ir: any, walker_name: any, env: bool = False) -> str {
    types = ir.get("types");
    edges = _list(ir.get("edges"));
    nodes = _list(ir.get("nodes"));
    out: list[any] = [
        "def run(task: str, model: Model, skill: str, params: dict[str, any] = {}) -> str {",
        "    _run_reset();",
        "    llm = model;",
        f"    _sigil_note_caps(model, {_user_slot_budget()});",
        "",
    ];
    if env {
        out.append("    _env_preflight();");
        out.append("");
    }
    var: dict[str, any] = {};
    for n in nodes {
        nid = n.get("id");
        if not nid {
            continue;
        }
        v = "n_" + _safe(nid);
        var[nid] = v;
        out.append(f"    {v} = {_arch(nid, types)}();");
    }
    out.append("");
    first = nodes[0]["id"] if nodes else "";
    if first {
        out.append(f"    root ++> {var[first]};");
    }
    for e in edges {
        ef = e.get("from");
        et = e.get("to");
        if (ef in var) and (et in var) {
            out.append(f"    {var[ef]} ++> {var[et]};");
        }
    }
    out.append("");
    if first {
        wcar = (ir.get("walker") or {}).get("carries");
        _ir_nodes = _list(ir.get("nodes"));
        _entry_reads: list[any] = [
            str(r)
            for r in _list((_ir_nodes[0] if _ir_nodes else {}).get("reads"))
        ];
        extra_in: list[any] = [];
        _from_task = False;
        pkeys: list[any] = [];
        pdocs: dict[str, any] = {};
        _n_path_inputs: int = 0;
        for _kv0 in _items(wcar) {
            _k0 = str(_kv0[0]);
            _m0 = _kv0[1];
            if (_k0 == "task") or (not isinstance(_m0, dict)) {
                continue;
            }
            if str(_m0.get("role")) != "input" {
                continue;
            }
            if _m0.get("produced_by") {
                continue;
            }
            if _pathish_carry(_k0) {
                _n_path_inputs += 1;
            }
        }
        for kv in _items(wcar) {
            k = str(kv[0]);
            meta = kv[1];
            if (k == "task") or (not isinstance(meta, dict)) {
                continue;
            }
            if str(meta.get("role")) != "input" {
                continue;
            }
            if meta.get("produced_by") {
                continue;
            }
            _jt = str(_jac_type(meta.get("type"), types)[0]);
            _jd = str(_jac_type(meta.get("type"), types)[1]);
            if (_jt == "any")
                or (
                    _jt not in ["str", "int", "float", "bool", "dict", "list"]
                    and not _jt.startswith("list[")
                )
            {
                continue;
            }
            sk = _safe(k);
            pkeys.append(sk);
            _pd = str(meta.get("doc") or "").strip();
            if _pd {
                pdocs[sk] = _pd[:240];
            }
            if (str(meta.get("type") or "").strip() == "str")
                and (k in _entry_reads)
                and (not _pathish_carry(k))
            {
                extra_in.append(
                    str(sk)
                        + "=str(_text_or_file(params.get('"
                        + str(sk)
                        + "', (_task_file_for('"
                        + str(sk)
                        + "', task) or _input_or_task('"
                        + str(sk)
                        + "', task)))))",
                );
                _from_task = True;
            } elif _pathish_carry(k) and (_jt == "str") and (_n_path_inputs == 1) {
                extra_in.append(f"{sk}=str(params.get('{sk}', _inname(task)))");
            } elif (_jt == "str") and (not _pathish_carry(k)) and (not is_path_param(str(k))) {
                extra_in.append(f"{sk}=str(_text_or_file(params.get('{sk}', '')))");
            } elif _jt == "str" {
                extra_in.append(f"{sk}=str(params.get('{sk}', ''))");
            } else {
                _cast = "bool";
                if _jt == "int" {
                    _cast = "int";
                } elif _jt == "float" {
                    _cast = "float";
                } elif (_jt == "dict") or _jt.startswith("dict[") {
                    _cast = "dict";
                } elif _jt == "list" or _jt.startswith("list[") {
                    _cast = "list";
                }
                _wrap = f"_as_param(params.get('{sk}', ''), {_jd})";
                if _cast == "float" {
                    _wrap = f"str({_wrap})";
                }
                extra_in.append(f"{sk}={_cast}({_wrap})");
            }
        }
        for _xn in _ir_nodes {
            _xw = _extractor_writes(_xn, wcar, types);
            if not _xw {
                continue;
            }
            for _w in _xw {
                _sw = _safe(_w);
                if _sw in pkeys {
                    continue;
                }
                pkeys.append(_sw);
                _wm = wcar.get(_w) if isinstance(wcar, dict) else None;
                _wd = str((_wm.get("doc") if isinstance(_wm, dict) else "") or "").strip();
                pdocs[_sw] = (
                    (_wd + " - " if _wd else "")
                    + "OPTIONAL: pass the value itself when you already know it. If every value "
                        "step '"
                    + str(_xn.get("id"))
                    + "' extracts ("
                    + ", ".join(_xw)
                    + ") is supplied, that model call is skipped; otherwise it is read from the "
                        "task."
                )[:240];
                extra_in.append(f"{_sw}=str(params.get('{_sw}', ''))");
            }
        }
        _seed_pairs: list[any] = [];
        for kv in _items(wcar) {
            k = str(kv[0]);
            meta = kv[1];
            if (k == "task") or (not isinstance(meta, dict)) {
                continue;
            }
            _pb = meta.get("produced_by");
            if not _pb {
                continue;
            }
            _ty = str(meta.get("type") or "");
            _pn: any = None;
            for _nd in _ir_nodes {
                if str(_nd.get("id")) == str(_pb) {
                    _pn = _nd;
                }
            }
            if not isinstance(_pn, dict) {
                continue;
            }
            if [str(r) for r in _list(_pn.get("reads"))] != ["task"] {
                continue;
            }
            _is_coll = (_ty == "list")
                or (_ty == "dict")
                or _ty.startswith("list[")
                or _ty.startswith("dict[");
            _kl = str(k).lower();
            _is_spec = (_ty == "str")
                and (
                    _kl.endswith("_spec")
                    or _kl.endswith("_ids")
                    or _kl.endswith("_list")
                    or _kl.endswith("_request")
                    or _kl.endswith("_params")
                );
            _doc_ext = [
                "bib",
                "csv",
                "json",
                "md",
                "txt",
                "html",
                "yaml",
                "yml",
                "xml",
                "py",
                "tex",
                "rst",
                "tsv",
            ];
            _is_doc = (_ty == "str")
                and any([(_tk in _doc_ext) for _tk in re.split(r"[^a-z0-9]+", _kl) if _tk]);
            if str(_pn.get("owner", "")) == "code" {
                if not (_is_coll or _is_spec) {
                    continue;
                }
            } elif not (_is_coll or _is_doc) {
                continue;
            }
            sp = _safe(k) + "_path";
            if sp in pkeys {
                continue;
            }
            pkeys.append(sp);
            pdocs[sp] = (
                "OPTIONAL file to READ when the task points at a file for '"
                + k
                + "' instead of listing the values inline; its contents are handed to the "
                    "extractor together with the task. Pass the exact path the task names."
            )[:240];
            _seed_pairs.append([k, sp]);
        }
        _path_keys = [
            str(_pk)
            for _pk in pkeys
            if is_path_param(str(_pk))
                and not str(_pk).startswith("output")
                and not str(_pk).startswith("dest")
                and not _out_path_name(str(_pk))
        ];
        if _path_keys {
            out.append(
                f"    for _ipk in {_path_keys} {{ _note_input_path(params.get(_ipk, '')); }}"
            );
        }
        out.append("    _note_input_path(_inname(task));");
        out.append("    _note_task_files(task, params.get('output_path', ''));");
        if _seed_pairs {
            out.append(
                "    # seed files: splice each supplied <carry>_path file into the task text;"
            );
            out.append(
                "    # default = the file the carry name points at, else the ONE input document "
                "the task names",
            );
            out.append("    _seed_txt: str = \"\";");
            for _spair in _seed_pairs {
                out.append(
                    "    _sv_"
                        + str(_spair[1])
                        + ": str = str(_seed_file_text(params.get('"
                        + str(_spair[1])
                        + "', '') or _task_file_path_for('"
                        + str(_spair[0])
                        + "', task)) or _seed_file_text(_task_input_file(task, "
                            "params.get('output_path', '')), 8000));",
                );
                out.append(
                    f"    if _sv_{_spair[1]} {{ _seed_txt = str(_seed_txt + \"\\n\\n[{_spair[0]} - "
                    f"contents of \" + str(params.get('{_spair[1]}', '') or "
                    f"_task_file_path_for('{_spair[0]}', task) or _task_input_file(task, "
                    f"params.get('output_path', ''))) + \"]\\n\" + _sv_{_spair[1]}); }}",
                );
            }
            out.append("    if _seed_txt { task = str(task) + _seed_txt; }");
        }
        out.append("    task = str(_note_task_text(_format_contract(task)));");
        out.append("    _join_reset();");
        sargs = _j(", ", ["task=task"] + extra_in);
        if _from_task {
            out.insert(0, INPUT_FROM_TASK);
        }
        out.insert(0, f"glob _EJ_PARAM_KEYS: list[any] = {pkeys};");
        out.insert(1, f"glob _EJ_PARAM_DOCS: dict[str, any] = {pdocs};");
        _fm = ir.get("_frontmatter") if isinstance(ir.get("_frontmatter"), dict) else {};
        _purpose = " ".join(
            str(ir.get("description") or _fm.get("description") or "").split()
        )[:400];
        _steps = [
            str(_sn.get("id"))
            for _sn in _list(ir.get("nodes"))
            if isinstance(_sn, dict)
                and str(_sn.get("type") or "").upper() not in ("BRANCH", "RETURN")
                and str(_sn.get("id") or "") not in ("done", "end", "terminal")
        ][:24];
        out.insert(2, f"glob _EJ_PURPOSE: str = {_q(_purpose)};");
        out.insert(3, f"glob _EJ_STEPS: list[any] = {_steps};");
        out.append(f"    agent = {var[first]} spawn {walker_name}({sargs});");
        out.append("    if not agent.report {");
        out.append("        # loud, not silent: an empty report means the walker stopped at a");
        out.append("        # dead-end/escape-hatch node without reaching RETURN (see the");
        out.append("        # AGIR_PROGRESS trace for the exact node).");
        out.append(
            "        return \"INCOMPLETE: traversal ended without reaching RETURN — no deliverable "
            "was produced\";",
        );
        out.append("    }");
        out.append("    return agent.report;");
    } else {
        out.append("    return \"\";");
    }
    out.append("}");
    return _j("\n", out);
}

impl _widen_repair_reads(ir: any) {
    nodes = _list(ir.get("nodes"));
    ck = list(_dict(_dict(ir.get("walker")).get("carries")));
    for n in nodes {
        if str(n.get("type")) != "MUTATE" {
            continue;
        }
        writes = [str(w) for w in _list(n.get("writes"))];
        if not writes {
            continue;
        }
        reads: list[any] = [str(r) for r in _list(n.get("reads"))];
        extra: list[any] = [];
        for p in nodes {
            if str(p.get("id")) == str(n.get("id")) {
                continue;
            }
            pw = [str(w) for w in _list(p.get("writes"))];
            shared = False;
            for w in writes {
                if w in pw {
                    shared = True;
                }
            }
            if not shared {
                continue;
            }
            for r in _list(p.get("reads")) {
                rr = str(r);
                if (rr in ck) and (rr not in reads) and (rr not in extra) and (rr not in writes) {
                    extra.append(rr);
                }
            }
        }
        if extra {
            n["reads"] = extra + reads;
        }
    }
}

impl _alias_when_guards(ir: any) {
    for e in _list(ir.get("edges")) {
        if isinstance(e, dict) and (not e.get("guard")) and e.get("when") {
            e["guard"] = e.get("when");
        }
    }
}

impl _transpile(ir_text: str, name: str, model_name: str = "") -> str {
    ir = _load_ir(ir_text);
    agir_expand(ir);
    for _sec in ["types", "tools", "knowledge"] {
        if not isinstance(ir.get(_sec), (dict, list)) {
            ir[_sec] = {};
        }
    }
    _alias_when_guards(ir);
    _normalize_builtins(ir);
    _widen_repair_reads(ir);
    fm = _dict(ir.get("_frontmatter"));
    _FALLBACKS.clear();
    _INTERMEDIATES.clear();
    for _ic in _intermediate_carries(ir) {
        _INTERMEDIATES.append(_ic);
    }
    tools_block = _emit_tools(ir);
    wk = _emit_walker(ir);
    walker_block = wk[0];
    walker_name = wk[1];

    parts: list[any] = [];
    sk = fm.get("name", name);
    shape = ir.get("shape", "?");
    parts.append(
        f"\"\"\"OSP agent — transpiled from agent.ir by agir-playground/transpiler.jac.\n\n"
        f"Skill: {sk}\n"
        f"Shape: {shape}\n"
        f"Mechanical lowering of the IR as written (not the hand-tuned production agent).\n"
        f"\"\"\"",
    );
    parts.append("import from jaclang.byllm.lib { Model }");
    parts.append(tools_block);
    envs = preflight_src(extract_manifest(ir));
    if envs {
        parts.append(
            "# ===== ENVIRONMENT (binding manifest + preflight; SkillRT AOT pass 2) =====\n" + envs
        );
    }
    if exec_subprocess_tools(ir.get("tools")) {
        parts.append(
            "# ===== IN-PROCESS PYTHON (a spawned interpreter cannot see .jac/pydeps) =====\n"
                + runpy_src(),
        );
    }
    kn = _emit_knowledge(ir);
    if kn {
        parts.append("# ===== KNOWLEDGE (static globs) =====\n" + kn);
    }
    mn = model_name or "gpt-4o-mini";
    parts.append(f"glob llm: Model = Model(model_name=\"{mn}\");");
    ty = _emit_types(ir);
    if ty {
        parts.append("# ===== TYPES =====\n" + ty);
    }
    tw = _emit_tool_wrappers(ir);
    if tw {
        parts.append("# ===== AUTONOMY TOOL WRAPPERS (typed + sem for byLLM) =====\n" + tw);
    }
    sl = _emit_slots(ir);
    if sl {
        parts.append(
            "# ===== COGNITIVE SLOTS (SELECT / EXTRACT / MUTATE / GENERATE / DELEGATE) =====\n" + sl
        );
    }
    if _FALLBACKS {
        gs: list[any] = ["# ===== EMBODIMENT FALLBACK (scoped author for un-embodied tools) ====="];
        gs.append("def _gen_scoped(context: str) -> str by llm();");
        gs.append(
            "sem _gen_scoped = \"You are given ONE specific sub-task and its inputs. Author a "
            "COMPLETE, self-contained Python script that performs exactly that sub-task and writes "
            "its output file(s) to the current working directory. Ground the script strictly in "
            "the described job; do not add unrelated steps. Return ONLY the script — no prose, no "
            "explanation, no markdown fences.\";",
        );
        parts.append(_j("\n", gs));
    }
    parts.append("# ===== NODES =====\n" + _emit_nodes(ir));
    parts.append("# ===== WALKER =====\n" + walker_block);
    parts.append("# ===== ENTRYPOINT =====\n" + _emit_run(ir, walker_name, env=bool(envs)));
    return _j("\n\n", parts) + "\n";
}

impl transpile_ir(ir_text: str, name: str, model_name: str = "") -> str {
    return embed_py_blocks(_transpile(ir_text, name, model_name));
}

impl ir_input_shape(ir_text: str) -> list[any] {
    try {
        ir = _load_ir(ir_text);
    } except Exception as ex {
        return [];
    }
    has_image = False;
    has_file = False;
    img_hint = "";
    file_hint = "";
    for kv in _items(ir.get("tools")) {
        n = str(kv[0]).lower();
        if "image" in n {
            has_image = True;
            img_hint = str(kv[0]);
        } elif ("read" in n) or ("load" in n) or ("unpack" in n) or ("extract" in n) {
            has_file = True;
            file_hint = str(kv[0]);
        }
    }
    for tkv in _items(ir.get("types")) {
        td = tkv[1];
        if not isinstance(td, dict) {
            continue;
        }
        for fkv in _items(td.get("fields")) {
            fl = str(fkv[0]).lower();
            if ("image" in fl) and (("path" in fl) or ("file" in fl) or (fl == "image")) {
                has_image = True;
            }
            if fl in ["input", "inputs", "file", "source_path", "in_path", "src"] {
                has_file = True;
            }
        }
    }
    wk = _dict(ir.get("walker"));
    for ckv in _items(wk.get("carries")) {
        cl = str(ckv[0]).lower();
        if cl in ["uploaded", "image", "img"] {
            has_image = True;
        }
    }
    out: list[any] = [];
    if has_image {
        out.append({
            "kind": "image",
            "label": "Image (upload or paste)",
            "hint": img_hint or "the agent can use an uploaded image",
        });
    }
    if has_file {
        out.append({
            "kind": "file",
            "label": "Input file",
            "hint": file_hint or "the agent reads an input file",
        });
    }
    return out;
}

impl ir_graph(ir_text: str) -> dict[str, any] {
    try {
        ir = _load_ir(ir_text);
    } except Exception as ex {
        return {"ok": False, "error": str(ex), "name": "", "shape": "", "nodes": [], "edges": []};
    }
    nodes: list[any] = [];
    for n in _list(ir.get("nodes")) {
        if isinstance(n, dict) {
            au = _dict(n.get("autonomy"));
            nodes.append({
                "id": str(n.get("id", "")),
                "type": str(n.get("type", "")),
                "owner": str(n.get("owner", "")),
                "doc": str(n.get("doc", "")),
                "surface": str(n.get("surface", "")),
                "output": str(n.get("output", "")),
                "tool": str(n.get("tool", "")),
                "autonomy": _aslist(au.get("tools")),
                "reads": _aslist(n.get("reads")),
                "writes": _aslist(n.get("writes")),
            });
        }
    }
    edges: list[any] = [];
    for e in _list(ir.get("edges")) {
        if isinstance(e, dict) {
            edges.append({
                "from": str(e.get("from", "")),
                "to": str(e.get("to", "")),
                "modality": str(e.get("modality", "")),
                "guard": str(e.get("guard", "")),
            });
        }
    }
    carries: list[any] = [];
    wk = _dict(ir.get("walker"));
    for kv in _items(wk.get("carries")) {
        c = kv[1];
        pb = c.get("produced_by") if isinstance(c, dict) else None;
        carries.append({"name": str(kv[0]), "produced_by": _aslist(pb)});
    }
    knowledge: list[any] = [];
    for kv2 in _items(ir.get("knowledge")) {
        k = kv2[1];
        ro = k.get("resident_on") if isinstance(k, dict) else None;
        kcontent = _render_knowledge(str(kv2[0]), k) if isinstance(k, dict) else "";
        knowledge.append({"name": str(kv2[0]), "resident_on": _aslist(ro), "content": kcontent});
    }
    tools: list[any] = [];
    for kv3 in _items(ir.get("tools")) {
        t = kv3[1];
        if isinstance(t, dict) {
            tools.append({
                "name": str(kv3[0]),
                "surface": str(t.get("surface", "")),
                "serves": _aslist(t.get("serves")),
                "sig": str(t.get("sig", "")),
            });
        }
    }
    fm = _dict(ir.get("_frontmatter"));
    return {
        "ok": True,
        "error": "",
        "name": str(fm.get("name", "")),
        "shape": str(ir.get("shape", "")),
        "nodes": nodes,
        "edges": edges,
        "carries": carries,
        "knowledge": knowledge,
        "tools": tools,
    };
}

impl _repo_root -> str {
    this_dir = os.path.dirname(os.path.abspath(__file__));
    return os.path.dirname(this_dir);
}

impl _main {
    repo = _repo_root();
    out_dir = os.path.join(repo, "agir-playground", "generated");
    os.makedirs(out_dir, exist_ok=True);
    irs = sorted(_glob.glob(os.path.join(repo, "**", "agent*.ir"), recursive=True));
    print(f"found {len(irs)} agent.ir files\n");
    ok = 0;
    for p in irs {
        rel = os.path.relpath(p, repo);
        skill = os.path.basename(os.path.dirname(p));
        base = os.path.basename(p).replace("agent", "").replace(".ir", "").strip(".");
        gen_name = skill + (("_" + base) if base else "");
        try {
            with open(p) as f {
                src = _transpile(str(f.read()), gen_name);
            }
            with open(os.path.join(out_dir, gen_name + ".jac"), "w") as f2 {
                f2.write(src);
            }
            fb = ""
                if not _FALLBACKS
                else f"   [embodiment-fallback: {len(_FALLBACKS)} un-embodied tool(s) -> scoped "
                    f"author: {_j(', ', _FALLBACKS)}]";
            print(f"  [gen]  {rel}  ->  generated/{gen_name}.jac{fb}");
            ok += 1;
        } except Exception as ex {
            print(f"  [FAIL] {rel}: {str(ex)}");
            traceback.print_exc();
        }
    }
    print(f"\ntranspiled {ok}/{len(irs)} (jac check separately to verify compile)");
}
