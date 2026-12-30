impl _gate_aliases(name: str) -> list[str] {
    n = str(name).strip().upper();
    names: list[str] = [n];
    grp: any = re.match(r"^(G\d)_[A-Z_]+$", n);
    if grp {
        names.append(str(grp.group(1)));
    }
    for old in _LEGACY_GATE_IDS {
        if str(_LEGACY_GATE_IDS[old]) == n {
            names.append(str(old));
        }
    }
    return names;
}

impl gate_enabled(name: str) -> bool {
    names = _gate_aliases(name);
    for nm in names {
        one = str(os.environ.get("SIGIL_GATE_" + nm, "")).strip().lower();
        if one in ["0", "false", "no", "off"] {
            return False;
        }
    }
    off = str(os.environ.get("SIGIL_GATES_OFF", ""));
    for tok in re.split(r"[,\s]+", off) {
        if str(tok).strip().upper() in names {
            return False;
        }
    }
    return True;
}

impl _model_owned(op: any) -> bool {
    o = canonical_opcode(op);
    return o in _MODEL_OPCODES or o not in _OPCODES;
}

impl _count(v: any) -> int {
    if v is None {
        return 0;
    }
    return len(v) if isinstance(v, list) else 1;
}

impl det_overloaded(ir_text: str) -> list[str] {
    out: list[str] = [];
    if not gate_enabled("G2_OVERLOAD") {
        return out;
    }
    ir: any = load_agir(str(ir_text or ""));
    if not isinstance(ir, dict) {
        return out;
    }
    for n in (ir.get("nodes") or []) {
        if not isinstance(n, dict) or not _model_owned(n.get("type", "GENERATE")) {
            continue;
        }
        k = _count(n.get("traces_to"));
        if k > DET_MAX_MANDATES {
            out.append(
                "G2_OVERLOAD: node '"
                    + str(n.get("id", ""))
                    + "' folds "
                    + str(k)
                    + " mandates into ONE owner=model slot (max "
                    + str(DET_MAX_MANDATES)
                    + "). DECOMPOSE: give each independently-checkable mandate its own"
                    + " node; prefer an owner=code gate for mechanical ones (exact"
                    + " values, required-element checklists, format rules).",
            );
        }
    }
    return out;
}

impl _jac_bin -> str {
    env = os.environ.get("SIGIL_JAC", "");
    if env and os.path.isfile(env) {
        return env;
    }
    w = shutil.which("jac");
    if w {
        return str(w);
    }
    home = os.path.expanduser("~/.local/bin/jac");
    if os.path.isfile(home) {
        return home;
    }
    return "jac";
}

impl _ty_base(t: any) -> str {
    s = str(t or "").strip().rstrip("?").strip();
    if not s {
        return "";
    }
    s = s.split("|")[0].strip();
    if s.startswith("enum{") {
        return "str";
    }
    b = s.split("[")[0].strip();
    if b == "path" {
        return "str";
    }
    if b in _TY_SCALARS {
        return b;
    }
    if b in ["list", "dict", "any"] {
        return b;
    }
    return "";
}

impl _ty_class(t: any) -> str {
    b = _ty_base(t);
    if b in _TY_SCALARS {
        return "scalar";
    }
    if b in ["list", "dict"] {
        return b;
    }
    return "";
}

impl _ann_type(ann: any) -> str {
    if isinstance(ann, ast.Name) {
        nm = str(ann.id);
        if nm in ["str", "int", "float", "bool", "list", "dict"] {
            return nm;
        }
        return "";
    }
    if isinstance(ann, ast.Subscript) and isinstance(ann.value, ast.Name) {
        base = str(ann.value.id).lower();
        if base == "list" {
            sl = ann.slice;
            if isinstance(sl, ast.Name) and (str(sl.id) in ["str", "int"]) {
                return "list[" + str(sl.id) + "]";
            }
            return "list";
        }
        if base == "dict" {
            return "dict";
        }
    }
    return "";
}

impl _g9_refine_list(guard_test: any, param: str) -> str {
    for nd in ast.walk(guard_test) {
        if not (
            isinstance(nd, ast.Call)
            and isinstance(nd.func, ast.Name)
            and (str(nd.func.id) == "all")
        ) {
            continue;
        }
        if not nd.args {
            continue;
        }
        gen = nd.args[0];
        if not isinstance(gen, ast.GeneratorExp) {
            continue;
        }
        elt = gen.elt;
        iters_param = False;
        for comp in gen.generators {
            if isinstance(comp.iter, ast.Name) and (str(comp.iter.id) == param) {
                iters_param = True;
            }
        }
        if not iters_param {
            continue;
        }
        if isinstance(elt, ast.Call)
            and isinstance(elt.func, ast.Name)
            and (str(elt.func.id) == "isinstance")
            and (len(elt.args) == 2)
        {
            it = _ann_type(elt.args[1]);
            if it in ["str", "int"] {
                return "list[" + it + "]";
            }
        }
    }
    return "list";
}

impl _g9_guard_demands(fn: any) -> list[any] {
    out: list[any] = [];
    for st in ast.walk(fn) {
        guard_test: any = None;
        if isinstance(st, ast.If) {
            raises = [b for b in st.body if isinstance(b, ast.Raise)];
            if raises {
                guard_test = st.test;
            }
        } elif isinstance(st, ast.Assert) {
            guard_test = st.test;
        }
        if guard_test is None {
            continue;
        }
        for nd in ast.walk(guard_test) {
            neg = isinstance(nd, ast.UnaryOp) and isinstance(nd.op, ast.Not);
            call: any = getattr(nd, "operand") if neg else nd;
            if neg == isinstance(st, ast.Assert) {
                continue;
            }
            if not (
                isinstance(call, ast.Call)
                and isinstance(call.func, ast.Name)
                and (str(call.func.id) == "isinstance")
                and (len(call.args) == 2)
            ) {
                continue;
            }
            if not isinstance(call.args[0], ast.Name) {
                continue;
            }
            pname = str(call.args[0].id);
            t = _ann_type(call.args[1]);
            if not t {
                continue;
            }
            if t == "list" {
                t = _g9_refine_list(guard_test, pname);
            }
            out.append([pname, t]);
        }
    }
    return out;
}

impl _g9_tool_params(td: any) -> list[any] {
    body = td.get("body") if isinstance(td, dict) else None;
    if not body {
        return [];
    }
    tree: any = None;
    try {
        tree = ast.parse(textwrap.dedent(str(body)));
    } except Exception {
        return [];
    }
    for st in tree.body {
        if not (isinstance(st, ast.FunctionDef) or isinstance(st, ast.AsyncFunctionDef)) {
            continue;
        }
        demands: dict[str, any] = {};
        for d in _g9_guard_demands(st) {
            if str(d[0]) not in demands {
                demands[str(d[0])] = str(d[1]);
            }
        }
        out: list[any] = [];
        for a in st.args.args {
            t = _ann_type(a.annotation) if (a.annotation is not None) else "";
            if not t {
                t = str(demands.get(str(a.arg), ""));
            }
            out.append([str(a.arg), t]);
        }
        return out;
    }
    return [];
}

impl _g9_tool_for(ir: any, nd: any) -> list[any] {
    tools = ir.get("tools");
    if not isinstance(tools, dict) {
        return [];
    }
    nid = nd.get("id");
    tn = nd.get("tool");
    if isinstance(tn, list) {
        tn = tn[0] if tn else None;
    }
    if isinstance(tn, str) and (tn in tools) {
        return [str(tn), tools[tn]];
    }
    for k in tools {
        t = tools[k];
        if isinstance(t, dict) and (nid in list(t.get("serves") or [])) {
            return [str(k), t];
        }
    }
    if nid in tools {
        return [str(nid), tools[nid]];
    }
    return [];
}

impl _g9_evidence(ir: any) -> list[any] {
    wlk = ir.get("walker") if isinstance(ir.get("walker"), dict) else {};
    carries = wlk.get("carries") if isinstance(wlk.get("carries"), dict) else {};
    producers: dict[str, any] = {};
    demands: dict[str, any] = {};
    for nd in list(ir.get("nodes") or []) {
        if not isinstance(nd, dict) {
            continue;
        }
        for w in list(nd.get("writes") or []) {
            cur: list[any] = list(producers.get(str(w), []));
            cur.append(nd);
            producers[str(w)] = cur;
        }
        if str(nd.get("owner", "")) != "code" {
            continue;
        }
        bound = _g9_tool_for(ir, nd);
        if not bound {
            continue;
        }
        params = _g9_tool_params(bound[1]);
        rl = list(nd.get("reads") or []);
        i = 0;
        for p in params {
            pname = str(p[0]);
            ptype = str(p[1]);
            carry = "";
            if pname in carries {
                carry = pname;
            } elif (i < len(rl)) and (str(rl[i]) in carries) {
                carry = str(rl[i]);
            }
            i += 1;
            if (not carry) or (not ptype) {
                continue;
            }
            cur2: list[any] = list(demands.get(carry, []));
            cur2.append([str(bound[0]), pname, ptype]);
            demands[carry] = cur2;
        }
    }
    return [carries, producers, demands];
}

impl _g9_is_model(nd: any) -> bool {
    return isinstance(nd, dict) and (str(nd.get("owner", "")) == "model");
}

impl gate_type_unification(ir_text: str) -> list[str] {
    issues: list[any] = [];
    ir: any = {};
    try {
        ir = _load_ir(ir_text);
    } except Exception {
        return [];
    }
    ev = _g9_evidence(ir);
    carries: dict[str, any] = ev[0] if isinstance(ev[0], dict) else {};
    producers: dict[str, any] = ev[1] if isinstance(ev[1], dict) else {};
    demands: dict[str, any] = ev[2] if isinstance(ev[2], dict) else {};

    for cname in carries {
        c = carries[cname];
        if not isinstance(c, dict) {
            continue;
        }
        declared = str(c.get("type") or "");
        dcls = _ty_class(declared);
        dm: list[any] = list(demands.get(str(cname), []));
        prods: list[any] = list(producers.get(str(cname), []));
        model_prod = [p for p in prods if _g9_is_model(p)];

        classes: list[any] = [];
        for d in dm {
            cl = _ty_class(d[2]);
            if cl and (cl not in classes) {
                classes.append(cl);
            }
        }
        if len(classes) > 1 {
            spans = "; ".join([
                "tool '" + str(d[0]) + "' param '" + str(d[1]) + "' wants '" + str(d[2]) + "'"
                for d in dm
            ]);
            issues.append(
                "G4: carry '"
                    + str(cname)
                    + "' has CONFLICTING consumer contracts ("
                    + spans
                    + ") — the tools themselves disagree; align the tool bodies before typing the "
                        "carry",
            );
            continue;
        }
        if dm and classes {
            want = str(dm[0][2]);
            for d in dm {
                if len(str(d[2])) > len(want) {
                    want = str(d[2]);
                }
            }
            if dcls and (dcls != classes[0]) {
                issues.append(
                    "G4: carry '"
                        + str(cname)
                        + "' is declared '"
                        + declared
                        + "' but tool '"
                        + str(dm[0][0])
                        + "' requires '"
                        + want
                        + "' for param '"
                        + str(dm[0][1])
                        + "' — the walker crashes at this boundary at runtime. Set walker.carries."
                        + str(cname)
                        + ".type: "
                        + want
                        + " (autofix adopts the consumer's type; the producing"
                        + " slot's return schema then enforces the shape at generation)",
                );
            } elif (not declared.strip()) or (_ty_base(declared) == "any") {
                issues.append(
                    "G4: carry '"
                        + str(cname)
                        + "' is untyped ('"
                        + (declared or "missing")
                        + "') but tool '"
                        + str(dm[0][0])
                        + "' requires '"
                        + want
                        + "' — untyped lowers the walker field to `any`, so jac check cannot see "
                            "the mismatch."
                        + " Set walker.carries."
                        + str(cname)
                        + ".type: "
                        + want,
                );
            }
        } elif model_prod and ((not declared.strip()) or (_ty_base(declared) == "any")) {
            code_readers: list[any] = [];
            for nd2 in list(ir.get("nodes") or []) {
                if not isinstance(nd2, dict) {
                    continue;
                }
                if str(cname) not in list(nd2.get("reads") or []) {
                    continue;
                }
                if (str(nd2.get("owner", "")) == "code") and _g9_tool_for(ir, nd2) {
                    code_readers.append(str(nd2.get("id")));
                }
            }
            if code_readers {
                issues.append(
                    "G4: carry '"
                        + str(cname)
                        + "' crosses model->code untyped — slot '"
                        + str(model_prod[0].get("id"))
                        + "' returns whatever shape the model chose and code node(s) ["
                        + ", ".join(code_readers)
                        + "] consume it blind. Declare walker.carries."
                        + str(cname)
                        + ".type",
                );
            }
        }
    }

    for nd3 in list(ir.get("nodes") or []) {
        if not isinstance(nd3, dict) {
            continue;
        }
        if str(nd3.get("type", "")) != "ACT" {
            continue;
        }
        embodied = False;
        b3 = _g9_tool_for(ir, nd3);
        if b3
            and isinstance(b3[1], dict)
            and (str(b3[1].get("body") or "").strip() or str(b3[1].get("command") or "").strip())
        {
            embodied = True;
        }
        if (not embodied) and list(nd3.get("reads") or []) {
            embodied = True;
        }
        if not embodied {
            continue;
        }
        for rd3 in list(nd3.get("reads") or []) {
            rc = str(rd3);
            if (rc not in carries) or (rc == "task") {
                continue;
            }
            cdef = carries[rc] if isinstance(carries[rc], dict) else {};
            if str(cdef.get("role", "")) == "input" {
                continue;
            }
            if not list(producers.get(rc, [])) {
                issues.append(
                    "G4: ACT '"
                        + str(nd3.get("id"))
                        + "' writes its artifact from carry '"
                        + rc
                        + "' which NO node produces — at runtime the carry holds its seed/default, "
                            "so the"
                        + " deliverable is disconnected from the pipeline. Wire a producer or mark "
                            "the carry role: input",
                );
            }
        }
    }
    nlist: list[any] = [
        n
        for n in list(ir.get("nodes") or [])
        if isinstance(n, dict) and n.get("id")
    ];
    if nlist and gate_enabled("G4_REACH") {
        ids: list[str] = [str(n.get("id")) for n in nlist];
        adj: dict[str, any] = {};
        for e in list(ir.get("edges") or []) {
            if not isinstance(e, dict) {
                continue;
            }
            a = str(e.get("from") or "");
            b = str(e.get("to") or "");
            if a and b {
                adj.setdefault(a, []).append(b);
            }
        }
        entry_id: str = str(ids[0]);
        seen: dict[str, any] = {};
        stack: list[str] = [entry_id];
        while stack {
            cur: str = str(stack.pop());
            if cur in seen {
                continue;
            }
            seen[cur] = True;
            nxts: list[str] = [str(x) for x in list(adj.get(cur, []))];
            for nxt in nxts {
                stack.append(str(nxt));
            }
        }
        unreached: list[str] = [i for i in ids if i not in seen];
        if unreached {
            shown: str = ", ".join([str(x) for x in unreached[:6]]);
            if len(unreached) > 6 {
                shown = shown + ", ...";
            }
            n_un: int = len(unreached);
            n_all: int = len(ids);
            issues.append(
                "G4: "
                    + str(n_un)
                    + " of "
                    + str(n_all)
                    + " nodes are unreachable from entry '"
                    + entry_id
                    + "' ("
                    + shown
                    + ") — no edge path"
                    + " reaches them, so they are authored and lowered but never execute. Wire "
                        "them into"
                    + " the edge chain, or remove them and the obligations they claim",
            );
        }
    }
    return issues;
}

impl autofix_carry_types(ir_text: str) -> dict[str, any] {
    fixes: list[str] = [];
    ir: any = {};
    try {
        ir = _load_ir(ir_text);
    } except Exception {
        return {"ir_text": ir_text, "fixes": []};
    }
    if not isinstance(ir, dict) {
        return {"ir_text": ir_text, "fixes": []};
    }
    ev = _g9_evidence(ir);
    carries: dict[str, any] = ev[0] if isinstance(ev[0], dict) else {};
    demands: dict[str, any] = ev[2] if isinstance(ev[2], dict) else {};
    for cname in carries {
        c = carries[cname];
        if not isinstance(c, dict) {
            continue;
        }
        dm: list[any] = list(demands.get(str(cname), []));
        if not dm {
            continue;
        }
        classes: list[str] = [];
        for d in dm {
            cl = _ty_class(d[2]);
            if cl and (cl not in classes) {
                classes.append(cl);
            }
        }
        if len(classes) != 1 {
            continue;
        }
        want = str(dm[0][2]);
        for d in dm {
            if len(str(d[2])) > len(want) {
                want = str(d[2]);
            }
        }
        declared = str(c.get("type") or "");
        dcls = _ty_class(declared);
        if dcls == classes[0] {
            continue;
        }
        if declared.strip() and (_ty_base(declared) == "") {
            continue;
        }
        c["type"] = want;
        fixes.append(
            "carry '"
                + str(cname)
                + "': type '"
                + (declared or "missing")
                + "' -> '"
                + want
                + "' (required by tool '"
                + str(dm[0][0])
                + "' param '"
                + str(dm[0][1])
                + "')"
        );
    }
    if not fixes {
        return {"ir_text": ir_text, "fixes": []};
    }
    return {"ir_text": dump_agir(ir), "fixes": fixes};
}

impl _diagnostic(out: str, budget: int = 2400) -> str {
    blocks: list[str] = re.split(
        r"\n(?=" + chr(0x2716) + r" Error: |" + chr(0x26A0) + r" warning\[)", out
    );
    errs: list[str] = [b for b in blocks if re.search(r"error\[E\d+\]", b)];
    if not errs {
        return out[-budget:];
    }
    kept: list[str] = [];
    used = 0;
    for b in errs {
        if used + len(b) > budget {
            break;
        }
        kept.append(b);
        used += len(b);
    }
    if not kept {
        kept = [errs[0][:budget]];
    }
    dropped = len(errs) - len(kept);
    tail = ("\n\n... and " + str(dropped) + " more error(s)") if dropped > 0 else "";
    return "\n".join(kept).strip() + tail;
}

impl compile_gate(ir_text: str, name: str, check: bool = True) -> CompileVerdict {
    osp = "";
    try {
        osp = str(transpile_ir(ir_text, name));
    } except Exception as e {
        return CompileVerdict(
            ok=False, errors="transpile failed: " + str(traceback.format_exc())[-1200:]
        );
    }
    if "def run(" not in osp {
        return CompileVerdict(
            ok=False, module_src=osp, errors="lowered module has no run() entrypoint"
        );
    }
    if "can n_" not in osp {
        return CompileVerdict(
            ok=False, module_src=osp, errors="lowered module has no nodes (empty/unparseable IR)"
        );
    }
    _bad: list[str] = unparseable_tools(osp);
    if _bad {
        return CompileVerdict(ok=False, module_src=osp, errors="\n".join(_bad));
    }
    if not check {
        return CompileVerdict(ok=True, module_src=osp);
    }
    tmp = tempfile.mkdtemp(prefix="sigil_g4_");
    path = os.path.join(tmp, re.sub(r"[^0-9a-zA-Z_]", "_", str(name)) + ".jac");
    try {
        with open(path, "w", encoding="utf-8") as f {
            f.write(osp);
        }
        (jac_argv, jac_env) = jac_command();
        if not jac_argv {
            jac_argv = [_jac_bin()];
            jac_env = dict(os.environ);
        }
        r = subprocess.run(
            jac_argv + ["check", path], capture_output=True, text=True, timeout=180, env=jac_env
        );
        out = str(r.stdout) + "\n" + str(r.stderr);
        n_err = len(re.findall(r"error\[E\d+\]", out));
        if (n_err > 0) or ("FAILED" in out and "PASSED" not in out) {
            return CompileVerdict(
                ok=False, module_src=osp, errors=f"jac check: {n_err} error(s)\n{_diagnostic(out)}"
            );
        }
        if r.returncode != 0 {
            return CompileVerdict(
                ok=False,
                module_src=osp,
                errors="jac check could not type-check: "
                    + " ".join(jac_argv)
                    + " exited "
                    + str(r.returncode)
                    + " with no diagnostic\n"
                    + out.strip()[-1200:],
            );
        }
        return CompileVerdict(ok=True, module_src=osp);
    } except Exception as e {
        return CompileVerdict(
            ok=False, module_src=osp, errors="jac check could not run: " + str(e)[:400]
        );
    } finally {
        try {
            shutil.rmtree(tmp);
        } except Exception {}
    }
}

