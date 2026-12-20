"""The panels around the canvas. Each edits the document through `onDoc(next, key)`:
`key` names the edit so keystrokes in one field collapse into one undo step."""

import from "./agir.js" {
    PALETTE, OPCODES, CLASSES, GUARD_SENTINELS, PRIMITIVE_TYPES, BUILTIN_TOOLS,
    nodeById, updateNode, renameNode, removeNodes, updateEdge, removeEdges, addEdge,
    setEntry, removeEntry, renameEntry, syncCarries, options, newTool, colorOf, classOf,
    listAdd, listDrop, csv, serializeAgir, parseAgir, slug
}
import from "./ui.js" { dragStart, makeEntry, duplicateNode, plural, val, parseFields, fieldsText, tabInsert, cat, withKey, runFailure }

# ------------------------------------------------------------------ small parts

def:pub Field(label: str, hint: str = "", children: any = None) -> JsxElement {
    <label className="field">
        <span className="field-label">{label}{hint and <em>{hint}</em>}</span>
        {children}
    </label>
}

# Chips with an x, and an input that adds one (Enter, or picking a suggestion).
def:pub ChipList(items: list[str], suggest: list[str], cls: str, placeholder: str,
                 onChange: Callable[[list[str]], None], onHover: any = None) -> JsxElement {
    has draft: str = "";
    listId = "dl-" + cls + "-" + placeholder.replace(" ", "-");
    def add(v: str) -> None {
        name = slug(v) if v.strip() else "";
        if name { onChange(listAdd(items, name)); }
        draft = "";
    }
    def key(e: KeyboardEvent) -> None {
        if e.key == "Enter" { e.preventDefault(); add(draft); }
        elif e.key == "Backspace" and draft == "" and len(items) > 0 { onChange(items[:-1]); }
    }
    def change(e: ChangeEvent) -> None {
        v = e.target.value;
        # Picking from the datalist fills the whole name at once: take it.
        if v in suggest and v not in items { add(v); } else { draft = v; }
    }
    <div className="chips-edit">
        {for it in items {
            <span key={it} className={"chip " + cls}
                  onMouseEnter={lambda (e: MouseEvent) -> None { if onHover { onHover(it); } }}
                  onMouseLeave={lambda (e: MouseEvent) -> None { if onHover { onHover(""); } }}>
                {it}
                <button className="x" onClick={lambda (e: MouseEvent) -> None { onChange(listDrop(items, it)); }}>×</button>
            </span>
        }}
        <input className="chip-input" value={draft} placeholder={placeholder} list={listId}
               onChange={change} onKeyDown={key} onBlur={lambda (e: FocusEvent) -> None { if draft { add(draft); } }}/>
        <datalist id={listId}>
            {for s in suggest { if s not in items { <option key={s} value={s}/> } }}
        </datalist>
    </div>
}

# ------------------------------------------------------------------ palette

def:pub Palette(onAdd: Callable[[str], None], outline: list[any], selected: str,
                onPick: Callable[[str], None]) -> JsxElement {
    has q: str = "";
    ql = q.lower().strip();
    <aside className="palette">
        <input className="search" placeholder="Search instructions…" value={q}
               onChange={lambda (e: ChangeEvent) -> None { q = e.target.value; }}/>
        {for grp in PALETTE {
            ops = [op for op in grp["ops"] if (not ql) or (ql in op.lower()) or (ql in OPCODES[op]["blurb"].lower())];
            if len(ops) > 0 {
                <div key={grp["cls"]} className="pal-group">
                    <div className="pal-title" style={{"color": grp["color"]}}>{grp["label"]}</div>
                    {for op in ops {
                        <div key={op} className="pal-item" draggable={True} style={{"--c": grp["color"]}}
                             title={OPCODES[op]["blurb"] + "  (drag onto the canvas, or click to add)"}
                             onDragStart={lambda (e: DragEvent) -> None { dragStart(e, op); }}
                             onClick={lambda (e: MouseEvent) -> None { onAdd(op); }}>
                            <span className="pal-op">{op}</span>
                            <span className="pal-blurb">{OPCODES[op]["blurb"]}</span>
                        </div>
                    }}
                </div>
            }
        }}
        <div className="pal-title outline-title">Outline</div>
        <div className="outline">
            {for n in outline {
                <div key={n["id"]} className={"out-item" + (" sel" if n["id"] == selected else "")}
                     style={{"--c": colorOf(n["type"])}} onClick={lambda (e: MouseEvent) -> None { onPick(n["id"]); }}>
                    <span className="out-op">{n["type"]}</span> {n["id"]}
                </div>
            }}
        </div>
    </aside>
}

# ------------------------------------------------------------------ inspector: an instruction

def:pub NodeInspector(doc: any, id: str, issues: list[any], onDoc: Callable[[any, str], None],
                      onSelect: Callable[[str], None], onTool: Callable[[str], None],
                      onHover: Callable[[str], None]) -> JsxElement {
    has name: str = id;
    has renameErr: str = "";
    n = nodeById(doc, id);
    if not n { return <div className="muted pad">That step is gone.</div>; }
    op = n["type"];
    spec = OPCODES[op] or {"fields": [], "blurb": "", "cls": "control"};
    fields: any = spec["fields"];
    opts = options(doc);
    color = colorOf(op);
    semantic = classOf(op) in ["semantic", "delegated"];
    outs = [(i, e) for (i, e) in enumerate(doc["edges"]) if e["from"] == id];
    mine = [f for f in issues if f["node"] == id];

    def set(patch: dict[str, any], key: str) -> None { onDoc(updateNode(doc, id, patch), key + ":" + id); }
    def set_list(k: str) -> Callable[[list[str]], None] {
        return lambda (xs: list[str]) -> None { onDoc(syncCarries(updateNode(doc, id, withKey({}, k, xs))), k + ":" + id); };
    }
    def rename() -> None {
        r = renameNode(doc, id, name);
        if r["error"] { renameErr = r["error"]; return; }
        renameErr = "";
        if r["id"] != id { onDoc(r["doc"], ""); onSelect(r["id"]); }
    }
    def bind_tool() -> None {
        r = newTool(doc, id);
        onDoc(r["doc"], "");
        onTool(r["name"]);
    }

    <div className="insp" style={{"--c": color}}>
        <div className="insp-head">
            <select className="op-select" value={op}
                    onChange={lambda (e: ChangeEvent) -> None { set({"type": e.target.value}, ""); }}>
                {for o in OPCODES.keys() { <option key={o} value={o}>{o}</option> }}
            </select>
            <span className="insp-cls">{CLASSES[spec["cls"]]["label"]} · runs as {CLASSES[spec["cls"]]["unit"]}</span>
        </div>
        <p className="blurb">{spec["blurb"]}</p>
        <Field label="Name">
            <input value={name} onChange={lambda (e: ChangeEvent) -> None { name = e.target.value; }}
                   onBlur={lambda (e: FocusEvent) -> None { rename(); }}
                   onKeyDown={lambda (e: KeyboardEvent) -> None { if e.key == "Enter" { rename(); } }}/>
        </Field>
        {renameErr and <div className="err">{renameErr}</div>}
        <Field label={"Prompt" if semantic else "What it does"} hint={" · compiled into the model's slot" if semantic else ""}>
            <textarea rows={4 if semantic else 2} value={n["doc"] or ""}
                      placeholder={"Tell the model exactly what to decide or write." if semantic else "One line for the reader."}
                      onChange={lambda (e: ChangeEvent) -> None { set({"doc": e.target.value}, "doc"); }}/>
        </Field>
        {("reads" in fields) and <Field label="Reads" hint=" · carries or knowledge, in order">
            <ChipList items={n["reads"] or []} suggest={cat(opts["carries"], opts["knowledge"])} cls="in"
                      placeholder="add input" onChange={set_list("reads")} onHover={onHover}/>
        </Field>}
        {("writes" in fields) and <Field label="Writes" hint=" · new names become carries">
            <ChipList items={n["writes"] or []} suggest={opts["carries"]} cls="out"
                      placeholder="add output" onChange={set_list("writes")} onHover={onHover}/>
        </Field>}
        {("output" in fields) and <Field label="Result type">
            <select value={n["output"] or ""} onChange={lambda (e: ChangeEvent) -> None { set({"output": e.target.value or None}, ""); }}>
                <option value="">(from the carry it writes)</option>
                {for t in opts["types"] { <option key={t} value={t}>{t}</option> }}
            </select>
        </Field>}
        {("tool" in fields) and <Field label="Tool">
            <div className="row">
                <select value={n["tool"] or ""} onChange={lambda (e: ChangeEvent) -> None { set({"tool": e.target.value or None}, ""); }}>
                    <option value="">(none)</option>
                    {for t in opts["tools"] { <option key={t} value={t}>{t}</option> }}
                </select>
                {(n["tool"] and (n["tool"] in doc["tools"])) and
                    <button className="ghost" onClick={lambda (e: MouseEvent) -> None { onTool(n["tool"]); }}>edit</button>}
                <button className="ghost" onClick={lambda (e: MouseEvent) -> None { bind_tool(); }}>+ new</button>
            </div>
        </Field>}
        {("surface" in fields) and <Field label="Surface" hint=" · artifact: the user sees it">
            <select value={n["surface"] or "artifact"} onChange={lambda (e: ChangeEvent) -> None { set({"surface": e.target.value}, ""); }}>
                <option value="artifact">artifact</option>
                <option value="workspace">workspace</option>
            </select>
        </Field>}
        {("autonomy" in fields) and <Field label="Tools it may use" hint=" · its whole tool surface">
            <ChipList items={(n["autonomy"] or {})["tools"] or []} suggest={opts["tools"]} cls="tool" placeholder="add tool"
                      onChange={lambda (xs: list[str]) -> None { set({"autonomy": {**(n["autonomy"] or {}), "tools": xs}}, "auto"); }}/>
        </Field>}
        {("concurrency" in fields) and <Field label="Isolation">
            <select value={(n["concurrency"] or {})["isolation"] or ""}
                    onChange={lambda (e: ChangeEvent) -> None { set({"concurrency": {**(n["concurrency"] or {}), "isolation": e.target.value}}, ""); }}>
                <option value="private_write">private_write: each worker writes its own</option>
                <option value="shared_read">shared_read: read shared, write nothing shared</option>
                <option value="orchestrator_owned">orchestrator_owned: one write after the join</option>
            </select>
        </Field>}
        {("procedure" in fields) and <Field label="Procedure">
            <input value={n["procedure"] or ""} placeholder="the compiled skill it calls"
                   onChange={lambda (e: ChangeEvent) -> None { set({"procedure": e.target.value}, "proc"); }}/>
        </Field>}
        {("body" in fields) and <Field label="Inline body" hint=" · one expression">
            <input className="mono" value={n["body"] or ""} placeholder="e.g. len(rows)"
                   onChange={lambda (e: ChangeEvent) -> None { set({"body": e.target.value or None}, "body"); }}/>
        </Field>}
        <div className="sub">Next steps</div>
        {(len(outs) == 0) and <div className="muted">None yet: drag from the bottom handle, or press + on the card.</div>}
        {for (i, e) in outs {
            <div key={str(i)} className="edge-row">
                <span className="to" onClick={lambda (ev: MouseEvent) -> None { onSelect(e["to"]); }}>→ {e["to"]}</span>
                <input className="mono guard" value={e["guard"] or ""} placeholder={"guard (else/otherwise)" if op == "BRANCH" else "guard"}
                       list="dl-guards"
                       onChange={lambda (ev: ChangeEvent) -> None { onDoc(updateEdge(doc, i, {"guard": ev.target.value or None}), "guard:" + str(i)); }}/>
                <button className="x" title="remove this edge"
                        onClick={lambda (ev: MouseEvent) -> None { onDoc(removeEdges(doc, [i]), ""); }}>×</button>
            </div>
        }}
        <datalist id="dl-guards">{for g in GUARD_SENTINELS { if g { <option key={g} value={g}/> } }}</datalist>
        {(len(mine) > 0) and <div className="sub">Problems</div>}
        {for f in mine { <div key={f["code"] + f["message"]} className={"issue " + f["severity"]}><b>{f["code"]}</b> {f["message"]}</div> }}
        <div className="actions">
            <button className="ghost" onClick={lambda (e: MouseEvent) -> None { onDoc(makeEntry(doc, id), ""); }}
                    disabled={doc["nodes"][0]["id"] == id}>Make entry</button>
            <button className="ghost" onClick={lambda (e: MouseEvent) -> None { r = duplicateNode(doc, id); onDoc(r["doc"], ""); onSelect(r["id"]); }}>Duplicate</button>
            <button className="danger" onClick={lambda (e: MouseEvent) -> None { onDoc(removeNodes(doc, [id]), ""); onSelect(""); }}>Delete</button>
        </div>
    </div>
}

# ------------------------------------------------------------------ inspector: an edge

def:pub EdgeInspector(doc: any, index: int, onDoc: Callable[[any, str], None], onDone: Callable[[], None]) -> JsxElement {
    e = doc["edges"][index];
    if not e { return <div className="muted pad">That edge is gone.</div>; }
    <div className="insp">
        <div className="insp-head"><span className="op-code">EDGE</span>
            <span className="insp-cls">{e["from"]} → {e["to"]}</span></div>
        <p className="blurb">A transition. A guard makes it conditional; a BRANCH takes the first edge whose guard holds, and the default edge (else / otherwise) when none does.</p>
        <Field label="Guard" hint=" · a Python expression over carries">
            <input className="mono" value={e["guard"] or ""} list="dl-guards2" placeholder="e.g. verdict == 'pass'"
                   onChange={lambda (ev: ChangeEvent) -> None { onDoc(updateEdge(doc, index, {"guard": ev.target.value or None}), "guard:" + str(index)); }}/>
            <datalist id="dl-guards2">{for g in GUARD_SENTINELS { if g { <option key={g} value={g}/> } }}</datalist>
        </Field>
        <Field label="Modality" hint=" · the source's deontic force">
            <select value={e["modality"] or "mandatory"}
                    onChange={lambda (ev: ChangeEvent) -> None { onDoc(updateEdge(doc, index, {"modality": ev.target.value}), ""); }}>
                <option value="mandatory">mandatory: must</option>
                <option value="discretionary">discretionary: may</option>
                <option value="forbidden">forbidden: must not</option>
            </select>
        </Field>
        <div className="actions">
            <button className="danger" onClick={lambda (ev: MouseEvent) -> None { onDoc(removeEdges(doc, [index]), ""); onDone(); }}>Delete edge</button>
        </div>
    </div>
}

# ------------------------------------------------------------------ data: carries and types

def:pub DataPanel(doc: any, onDoc: Callable[[any, str], None], onHover: Callable[[str], None], hot: str) -> JsxElement {
    has newCarry: str = "";
    has newType: str = "";
    carries: dict[str, any] = doc["walker"]["carries"] or {};
    types: dict[str, any] = doc["types"] or {};
    opts = options(doc);
    def set_c(k: str, patch: dict[str, any], key: str) -> None {
        onDoc(setEntry(doc, "carries", k, {**carries[k], **patch}), key + ":" + k);
    }
    def add_carry() -> None {
        k = slug(newCarry);
        if k and (k not in carries) { onDoc(setEntry(doc, "carries", k, {"type": "str", "role": "input"}), ""); }
        newCarry = "";
    }
    def add_type() -> None {
        k = slug(newType);
        if k and (k not in types) { onDoc(setEntry(doc, "types", k, {"kind": "enum", "members": ["yes", "no"]}), ""); }
        newType = "";
    }
    <div className="pad">
        <div className="sub">Carries <em>the walker's state; inputs arrive with the task</em></div>
        <table className="tbl">
            <thead><tr><th>name</th><th>type</th><th>source</th><th></th></tr></thead>
            <tbody>
            {for k in carries.keys() {
                c = carries[k];
                <tr key={k} className={"hot" if hot == k else ""}
                    onMouseEnter={lambda (e: MouseEvent) -> None { onHover(k); }}
                    onMouseLeave={lambda (e: MouseEvent) -> None { onHover(""); }}>
                    <td><input className="mono" defaultValue={k}
                               onBlur={lambda (e: FocusEvent) -> None { if val(e) != k { onDoc(renameEntry(doc, "carries", k, val(e)), ""); } }}/></td>
                    <td><input className="mono" value={c["type"] or ""} list="dl-types"
                               onChange={lambda (e: ChangeEvent) -> None { set_c(k, {"type": e.target.value}, "ctype"); }}/></td>
                    <td>
                        <select value={"input" if c["role"] == "input" else (c["produced_by"] or "")}
                                onChange={lambda (e: ChangeEvent) -> None {
                                    v = e.target.value;
                                    if v == "input" { set_c(k, {"role": "input", "produced_by": None}, ""); }
                                    else { set_c(k, {"role": None, "produced_by": v or None}, ""); }
                                }}>
                            <option value="input">input</option>
                            <option value="">(unset)</option>
                            {for nid in opts["nodes"] { <option key={nid} value={nid}>{nid}</option> }}
                        </select>
                    </td>
                    <td><button className="x" onClick={lambda (e: MouseEvent) -> None { onDoc(removeEntry(doc, "carries", k), ""); }}>×</button></td>
                </tr>
            }}
            </tbody>
        </table>
        <datalist id="dl-types">{for t in opts["types"] { <option key={t} value={t}/> }}</datalist>
        <div className="row add">
            <input placeholder="new input carry" value={newCarry} onChange={lambda (e: ChangeEvent) -> None { newCarry = e.target.value; }}
                   onKeyDown={lambda (e: KeyboardEvent) -> None { if e.key == "Enter" { add_carry(); } }}/>
            <button className="ghost" onClick={lambda (e: MouseEvent) -> None { add_carry(); }}>Add</button>
        </div>

        <div className="sub">Types <em>enums for SELECT, objects for EXTRACT</em></div>
        {for t in types.keys() {
            ty = types[t];
            is_enum = ty["kind"] == "enum" or ("members" in ty);
            <div key={t} className="type-card">
                <div className="row">
                    <input className="mono" defaultValue={t}
                           onBlur={lambda (e: FocusEvent) -> None { if val(e) != t { onDoc(renameEntry(doc, "types", t, val(e)), ""); } }}/>
                    <select value={"enum" if is_enum else "object"}
                            onChange={lambda (e: ChangeEvent) -> None {
                                if e.target.value == "enum" { onDoc(setEntry(doc, "types", t, {"kind": "enum", "members": ["a", "b"]}), ""); }
                                else { onDoc(setEntry(doc, "types", t, {"kind": "object", "fields": {"value": "str"}}), ""); }
                            }}>
                        <option value="enum">enum</option>
                        <option value="object">object</option>
                    </select>
                    <button className="x" onClick={lambda (e: MouseEvent) -> None { onDoc(removeEntry(doc, "types", t), ""); }}>×</button>
                </div>
                {is_enum and <ChipList items={[str(m) for m in (ty["members"] or [])]} suggest={[]} cls="enum" placeholder="add member"
                                       onChange={lambda (xs: list[str]) -> None { onDoc(setEntry(doc, "types", t, {**ty, "members": xs}), "members:" + t); }}/>}
                {(not is_enum) and <textarea className="mono" rows={3}
                        defaultValue={fieldsText(ty["fields"])}
                        placeholder="field: type, one per line"
                        onBlur={lambda (e: FocusEvent) -> None {
                            onDoc(setEntry(doc, "types", t, {**ty, "fields": parseFields(val(e), slug)}), "");
                        }}/>}
            </div>
        }}
        <div className="row add">
            <input placeholder="new type" value={newType} onChange={lambda (e: ChangeEvent) -> None { newType = e.target.value; }}
                   onKeyDown={lambda (e: KeyboardEvent) -> None { if e.key == "Enter" { add_type(); } }}/>
            <button className="ghost" onClick={lambda (e: MouseEvent) -> None { add_type(); }}>Add</button>
        </div>
    </div>
}

# ------------------------------------------------------------------ tools

def:pub ToolsPanel(doc: any, open: str, onOpen: Callable[[str], None], onDoc: Callable[[any, str], None]) -> JsxElement {
    has newName: str = "";
    tools: dict[str, any] = doc["tools"] or {};
    opts = options(doc);
    def set_t(k: str, patch: dict[str, any], key: str) -> None {
        onDoc(setEntry(doc, "tools", k, {**tools[k], **patch}), key + ":" + k);
    }
    def add() -> None {
        k = slug(newName);
        if k and (k not in tools) {
            onDoc(setEntry(doc, "tools", k, {"sig": "() -> str", "surface": "OBSERVE", "doc": "",
                                             "body": "def " + k + "():\n    return \"\"\n"}), "");
            onOpen(k);
        }
        newName = "";
    }
    <div className="pad">
        <div className="sub">Tools <em>code the program runs; built-ins need no body</em></div>
        <div className="builtins">{for b in BUILTIN_TOOLS { <span key={b} className="chip tool">{b}</span> }}</div>
        {for k in tools.keys() {
            t = tools[k];
            users = [n["id"] for n in doc["nodes"] if n["tool"] == k];
            <div key={k} className={"tool-card" + (" open" if open == k else "")}>
                <div className="tool-head" onClick={lambda (e: MouseEvent) -> None { onOpen("" if open == k else k); }}>
                    <span className="chip tool">⚙ {k}</span>
                    <span className="mono muted">{t["sig"] or ""}</span>
                    <span className="muted">{plural(len(users), "user")}</span>
                </div>
                {(open == k) and <div className="tool-body">
                    <Field label="Name">
                        <input className="mono" defaultValue={k}
                               onBlur={lambda (e: FocusEvent) -> None { if val(e) != k { onDoc(renameEntry(doc, "tools", k, val(e)), ""); onOpen(slug(val(e))); } }}/>
                    </Field>
                    <Field label="Signature" hint=" · (params) -> type">
                        <input className="mono" value={t["sig"] or ""} onChange={lambda (e: ChangeEvent) -> None { set_t(k, {"sig": e.target.value}, "sig"); }}/>
                    </Field>
                    <Field label="Surface">
                        <select value={t["surface"] or "OBSERVE"} onChange={lambda (e: ChangeEvent) -> None { set_t(k, {"surface": e.target.value}, ""); }}>
                            <option value="OBSERVE">OBSERVE: reads the world</option>
                            <option value="ACT">ACT: changes the world</option>
                            <option value="ACT·artifact">ACT·artifact: writes what the user sees</option>
                            <option value="COMPUTE">COMPUTE: pure</option>
                        </select>
                    </Field>
                    <Field label="What it does">
                        <input value={t["doc"] or ""} onChange={lambda (e: ChangeEvent) -> None { set_t(k, {"doc": e.target.value}, "tdoc"); }}/>
                    </Field>
                    <Field label="Python body">
                        <textarea className="mono code" rows={9} spellCheck={False} value={t["body"] or ""}
                                  onKeyDown={lambda (e: KeyboardEvent) -> None {
                                      v = tabInsert(e);
                                      if v != None { set_t(k, {"body": v}, "body"); }
                                  }}
                                  onChange={lambda (e: ChangeEvent) -> None { set_t(k, {"body": e.target.value}, "body"); }}/>
                    </Field>
                    <Field label="…or a shell command">
                        <input className="mono" value={t["command"] or ""} placeholder="instead of a body"
                               onChange={lambda (e: ChangeEvent) -> None { set_t(k, {"command": e.target.value or None}, "cmd"); }}/>
                    </Field>
                    <div className="actions">
                        <button className="danger" onClick={lambda (e: MouseEvent) -> None { onDoc(removeEntry(doc, "tools", k), ""); }}>Delete tool</button>
                    </div>
                </div>}
            </div>
        }}
        <div className="row add">
            <input placeholder="new tool" value={newName} onChange={lambda (e: ChangeEvent) -> None { newName = e.target.value; }}
                   onKeyDown={lambda (e: KeyboardEvent) -> None { if e.key == "Enter" { add(); } }}/>
            <button className="ghost" onClick={lambda (e: MouseEvent) -> None { add(); }}>Add</button>
        </div>
    </div>
}

# ------------------------------------------------------------------ YAML, both ways

def:pub YamlPanel(doc: any, onDoc: Callable[[any, str], None]) -> JsxElement {
    has text: str = "";
    has editing: bool = False;
    has err: str = "";
    shown = text if editing else serializeAgir(doc);
    def change(e: ChangeEvent) -> None {
        text = e.target.value;
        editing = True;
        d = parseAgir(text);
        if d["error"] { err = d["error"]; }
        else {
            err = "";
            # Keep the canvas positions the text does not mention.
            if not d["studio"]["layout"] or len(d["studio"]["layout"].keys()) == 0 { d["studio"] = doc["studio"]; }
            onDoc(d, "yaml");
        }
    }
    <div className="yaml">
        <div className="yaml-bar">
            <span className="muted">{"editing: the canvas follows as you type" if editing else "live: edits on the canvas show here"}</span>
            {editing and <button className="ghost" onClick={lambda (e: MouseEvent) -> None { editing = False; err = ""; }}>Done</button>}
        </div>
        {err and <div className="err">{err}</div>}
        <textarea className="mono code" spellCheck={False} value={shown}
                  onFocus={lambda (e: FocusEvent) -> None { if not editing { text = serializeAgir(doc); editing = True; } }}
                  onChange={change}
                  onBlur={lambda (e: FocusEvent) -> None { if not err { editing = False; } }}/>
    </div>
}

# ------------------------------------------------------------------ run

def:pub RunPanel(signature: str, dirty: bool, run: any, onRun: Callable[[str], None], onStop: Callable[[], None]) -> JsxElement {
    has task: str = "";
    busy = run and (not run["done"]);
    trace: list[str] = (run["trace"] if run else []) or [];
    why: list[str] = runFailure(run["log"]) if (run and run["done"] and (not run["succeeded"])) else [];
    <div className="pad">
        <div className="sub">Run <em>{("as " + signature) if signature else "save first: a run uses the library copy"}</em></div>
        <textarea rows={4} placeholder="The task, as a user would type it" value={task}
                  onChange={lambda (e: ChangeEvent) -> None { task = e.target.value; }}
                  onKeyDown={lambda (e: KeyboardEvent) -> None { if (e.ctrlKey or e.metaKey) and e.key == "Enter" { e.stopPropagation(); onRun(task); } }}/>
        <div className="row">
            <button className="primary" disabled={busy or (not task.strip())} onClick={lambda (e: MouseEvent) -> None { onRun(task); }}>
                {("Running…" if busy else ("Save & run" if (dirty or not signature) else "Run"))}
            </button>
            {busy and <button className="ghost" onClick={lambda (e: MouseEvent) -> None { onStop(); }}>Stop watching</button>}
        </div>
        {run and <div className="trace">
            {(len(why) > 0) and <div className="run-fail">
                <b>Stopped{(" at " + trace[len(trace) - 1]) if len(trace) > 0 else ""}</b>
                {for (i, w) in enumerate(why) { <div key={str(i)} className="mono">{w}</div> }}
            </div>}
            <div className="sub">Trace <em>{plural(len(trace), "step")}{(" · running" if busy else (" · succeeded" if run["succeeded"] else " · did not finish"))}</em></div>
            <ol>
                {for (i, s) in enumerate(trace) {
                    <li key={str(i)} className={"cur" if (busy and i == len(trace) - 1) else ""}>{s}</li>
                }}
            </ol>
            {(run["done"] and run["result"]) and <div><div className="sub">Result</div><pre className="result">{run["result"]}</pre></div>}
            {(run["done"] and run["log"]) and <details><summary>Run log</summary><pre className="log">{run["log"]}</pre></details>}
            {run["error"] and <div className="err">{run["error"]}</div>}
        </div>}
    </div>
}

# ------------------------------------------------------------------ problems

def:pub Problems(findings: list[any], open: bool, gate: any, onToggle: Callable[[], None], onPick: Callable[[str], None]) -> JsxElement {
    errs = len([f for f in findings if f["severity"] == "error"]);
    warns = len(findings) - errs;
    <div className={"problems" + (" open" if open else "")}>
        <div className="prob-bar" onClick={lambda (e: MouseEvent) -> None { onToggle(); }}>
            <span className={"count err" if errs else "count"}>● {plural(errs, "error")}</span>
            <span className={"count warn" if warns else "count"}>▲ {plural(warns, "warning")}</span>
            <span className={"gate " + gate["state"]}>
                {("gate: checking…" if gate["state"] == "running" else ("gate: passed" if gate["state"] == "ok" else ("gate: failed" if gate["state"] == "fail" else "gate: not run (Ctrl+Enter)")))}
            </span>
            <span className="grow"></span>
            <span className="muted">{"▾" if open else "▴"}</span>
        </div>
        {open and <div className="prob-list">
            {(len(findings) == 0) and <div className="muted pad">No problems. Lint runs as you edit; the gate runs when you validate or save.</div>}
            {for (i, f) in enumerate(findings) {
                <div key={str(i)} className={"issue " + f["severity"] + (" link" if f["node"] else "")}
                     onClick={lambda (e: MouseEvent) -> None { if f["node"] { onPick(f["node"]); } }}>
                    <b>{f["code"]}</b> {f["message"]}{f["node"] and <span className="muted"> · {f["node"]}</span>}
                </div>
            }}
            {(gate["report"] and gate["state"] == "fail") and <details><summary>Gate report</summary><pre className="log">{gate["report"]}</pre></details>}
        </div>}
    </div>
}
