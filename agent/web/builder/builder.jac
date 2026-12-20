"""The Studio editor: one agent's AG-IR on a canvas you change by hand, while the
chat beside it (web/chat.jac) changes the same document when you ask.

The document lives here, in `h` (undo history over the parsed AG-IR). Every edit,
yours or the chat's, goes through `edit(next, key)`: one undo step, and a working
copy in localStorage per agent, so a reload or a trip to another agent never loses
unsaved work. The page hears about each change through `onDoc` (the chat sends the
current text with every message) and hands chat edits back through `incoming`
({text, n, gate, note}), which lands as one undoable step with the touched steps
lit up.

Sigil does the judging, never this page: Validate and Save run the same gate as
`sigil-agent gate` (src/sigil_builder.jac), and Run starts a job whose node trace lights
the canvas as the agent walks it.
"""

import "./builder.css";
import from react { useEffect }
import from "@xyflow/react" { ReactFlowProvider }
import from src.sigil_console { api_console }
import from "./agir.js" {
    emptyDoc, parseAgir, serializeAgir, autoLayout, needsLayout, lint, issuesByNode, gateFindings,
    nodeChanges, edgeChanges, addEdge, addNode, removeNodes, removeEdges, nextPosition, sleep,
    nodeById, newTool, slug, camel
}
import from "./ui.js" {
    history, commit, reset, undo, redo, canUndo, canRedo, addConnected, insertOnEdge, duplicateNode,
    makeEntry, view, stats, onKeys, stash, unstash, forget, isNum, now, focusSoon, later, plural, cat,
    withKey, adopt, changedNodes
}
import from .canvas { Canvas }
import from .panels { Palette, NodeInspector, EdgeInspector, DataPanel, ToolsPanel, YamlPanel, RunPanel, Problems }
import from .dialogs { CommandPalette, HelpDialog, ContextMenu, Toasts }

glob TABS: list[list[str]] = [["inspect", "Inspect"], ["data", "Data"], ["tools", "Tools"], ["yaml", "YAML"], ["run", "Run"]];
glob IDLE: dict[str, any] = {"state": "idle", "findings": [], "report": ""};

def:pub Builder(sig: str, dark: bool, incoming: any,
                onDoc: Callable[[any], None], onSaved: Callable[[str], None],
                onClose: Callable[[], None], onAsk: Callable[[str], None]) -> JsxElement {
    has h: any = history(emptyDoc("untitled_agent"));
    has selected: str = "";
    has selEdge: int = -1;
    has tab: str = "inspect";
    has toolOpen: str = "";
    has hover: str = "";
    has cmd: any = None;
    has cmdN: int = 0;
    has signature: str = "";
    has version: int = 0;
    has savedText: str = "";
    has gate: any = IDLE;
    has gates: dict[str, any] = {};
    has saving: bool = False;
    has run: any = None;
    has runJob: str = "";
    has modal: str = "";
    has pal: any = None;
    has menu: any = None;
    has toasts: list[any] = [];
    has probOpen: bool = False;
    has palOpen: bool = False;
    has changed: list[str] = [];
    has loading: bool = False;
    has loadErr: str = "";
    has want: Ref[any] = Ref("");

    doc = h["present"];
    text = serializeAgir(doc);
    dirty = text != savedText;

    # -------------------------------------------------------------- plumbing

    async def call(op: str, args: dict[str, any]) -> any {
        try {
            r = root spawn api_console(op=op, args=args);
            if r.reports { return r.reports[0]; }
        } except Exception as e {
            return {"ok": False, "error": str(e)};
        }
        return {"ok": False, "error": "no response from Sigil"};
    }

    def toast(msg: str, kind: str = "info") {
        tid = now();
        toasts = [t for t in toasts if t["text"] != msg] + [{"id": tid, "text": msg, "kind": kind}];
        later(4500 if kind != "error" else 9000, lambda { drop_toast(tid); });
    }
    def drop_toast(tid: int) { toasts = [t for t in toasts if t["id"] != tid]; }

    def edit(next: any, key: str = "") {
        h = commit(h, next, key);
        changed = [];
        t = serializeAgir(next);
        stash(t, signature, version, t == savedText);
    }
    def keep() {
        t = serializeAgir(h["present"]);
        stash(t, signature, version, t == savedText);
    }
    def drive(kind: str, nid: str = "") {
        cmdN = cmdN + 1;
        cmd = {"kind": kind, "id": nid, "n": cmdN};
    }
    def select(nid: str, center: bool = False) {
        selected = nid;
        selEdge = -1;
        if nid { tab = "inspect"; }
        if nid and center { drive("focus", nid); }
    }
    def set_hover(c: str) { hover = c; }
    # `clean`: the document IS the library's copy of `s`, so it starts saved; a
    # restored working copy may not be.
    def load(d: any, s: str, ver: int, clean: bool = True) {
        laid = autoLayout(d) if needsLayout(d) else d;
        h = reset(h, laid);
        signature = s;
        version = ver;
        savedText = serializeAgir(laid) if (s and clean) else "";
        selected = ""; selEdge = -1; run = None; runJob = ""; changed = [];
        gate = IDLE;
        later(60, lambda { drive("fit"); });
    }

    # Open `s` from the library, or bring back this agent's unsaved working copy.
    async def open_sig(s: str) {
        w: any = unstash(s);
        loadErr = "";
        if not s {
            if w {
                d = parseAgir(w["text"]);
                if (not d["error"]) and len(d["nodes"]) > 0 {
                    load(d, "", 0, False);
                    toast("Restored the agent you were building");
                    return;
                }
            }
            load(emptyDoc("untitled_agent"), "", 0);
            return;
        }
        loading = True;
        m: any = await call("skill_detail", {"signature": s});
        loading = False;
        if want.current != s { return; }
        if not (m and m["ok"]) { loadErr = str(m["error"] if m else "no response from Sigil"); return; }
        ver = int(m["version"] or 1);
        if w and (not w["clean"]) and int(w["version"] or 0) == ver {
            dw = parseAgir(w["text"]);
            if not dw["error"] {
                load(dw, s, ver, False);
                toast("Restored your unsaved changes to " + s);
                return;
            }
        }
        if not m["agir"] { loadErr = "This skill has no stored AG-IR to edit."; return; }
        d = parseAgir(str(m["agir"]));
        if d["error"] { loadErr = "Its AG-IR does not parse: " + str(d["error"]); return; }
        load(d, s, ver, True);
    }

    useEffect(lambda {
        want.current = sig;
        # Saving under a new name moves the page here; the document is already loaded.
        if sig and (sig == signature) { return; }
        open_sig(sig);
    }, [sig]);

    # The page (and so the chat) always knows what is on the canvas.
    useEffect(lambda {
        onDoc({"text": text, "signature": signature, "selected": selected, "name": doc["name"],
               "dirty": dirty, "steps": len(doc["nodes"])});
    }, [text, selected, signature]);

    # An edit from the chat: one undo step, steps it touched lit up, its gate verdict kept.
    useEffect(lambda {
        if not incoming { return; }
        d = parseAgir(str(incoming["text"]));
        if d["error"] { toast("The chat's edit does not parse: " + str(d["error"]), "error"); return; }
        before = h["present"];
        placed = adopt(before, d);
        touched = changedNodes(before, placed);
        h = commit(h, placed, "");
        t = serializeAgir(placed);
        stash(t, signature, version, t == savedText);
        changed = touched;
        g: any = incoming["gate"];
        if g {
            verdict = {"state": "ok" if g["ok"] else "fail", "findings": gateFindings(placed, bool(g["ok"]), str(g["report"])),
                       "report": str(g["report"])};
            gates = withKey(gates, t, verdict);
            if not g["ok"] { probOpen = True; }
        }
        msg = (str(incoming["note"]) + ": ") if incoming["note"] else "The chat ";
        toast(msg + ("changed " + plural(len(touched), "step") if len(touched) else "edited the agent") + " · Ctrl Z undoes it", "ok");
        if len(touched) == 1 { select(touched[0], True); }
        later(8000, lambda { changed = []; });
    }, [incoming["n"] if incoming else 0]);

    # -------------------------------------------------------------- canvas gestures

    def on_nodes(changes: list[any]) {
        r = nodeChanges(h["present"], changes);
        if r["changed"] {
            moving = len(changes) > 0 and changes[0]["type"] == "position";
            edit(r["doc"], ("move:" + changes[0]["id"]) if moving else "");
        }
        sl = r["selected"];
        if sl { select(sl); }
    }
    def on_edges(changes: list[any]) {
        r = edgeChanges(h["present"], changes);
        if r["changed"] { edit(r["doc"], ""); }
        if isNum(r["selectedEdge"]) and r["selectedEdge"] >= 0 { selEdge = r["selectedEdge"]; selected = ""; tab = "inspect"; }
    }
    def on_connect(c: any) { edit(addEdge(h["present"], c["source"], c["target"]), ""); }
    def drop_op(op: str, pos: any) {
        r = addNode(h["present"], op, pos);
        edit(r["doc"], "");
        select(r["id"]);
    }
    def add_op(op: str) {
        d = h["present"];
        r = addConnected(d, op, selected, None) if (selected and nodeById(d, selected)) else addNode(d, op, nextPosition(d));
        edit(r["doc"], "");
        select(r["id"], True);
    }
    def plus(nid: str, x: float, y: float) {
        pal = {"addOnly": True, "from": nid, "pos": None, "edge": -1, "x": x - 140, "y": y + 16, "title": "Add the step after " + nid + "…"};
    }
    def quick_add(src: str, x: float, y: float, pos: any) {
        pal = {"addOnly": True, "from": src, "pos": pos, "edge": -1, "x": x - 140, "y": y + 8,
               "title": ("Add the step after " + src + "…") if src else "Add a step here…"};
    }
    def pick(it: any) {
        p = pal;
        pal = None;
        if it["kind"] == "action" { act(it["id"]); return; }
        if p and p["edge"] >= 0 {
            r = insertOnEdge(h["present"], p["edge"], it["id"]);
            edit(r["doc"], ""); select(r["id"]);
        } elif p and (p["from"] or p["pos"]) {
            r = addConnected(h["present"], it["id"], p["from"], p["pos"]);
            edit(r["doc"], ""); select(r["id"]);
        } else { add_op(it["id"]); }
    }

    # -------------------------------------------------------------- right-click

    def node_menu(nid: str, x: float, y: float) { select(nid); menu = {"kind": "node", "id": nid, "x": x, "y": y}; }
    def edge_menu(i: int, x: float, y: float) { selEdge = i; selected = ""; menu = {"kind": "edge", "index": i, "x": x, "y": y}; }
    def pane_menu(x: float, y: float, pos: any) { menu = {"kind": "pane", "x": x, "y": y, "pos": pos}; }
    def menu_items() -> list[any] {
        if not menu { return []; }
        if menu["kind"] == "node" {
            return [{"id": "ask", "label": "Ask the chat about this step"}, {"id": "edit", "label": "Edit prompt", "keys": "E"},
                    {"id": "add", "label": "Add next step…", "keys": "+"}, {"id": "tool", "label": "Bind a new tool"},
                    {"id": "entry", "label": "Make entry"}, {"id": "dup", "label": "Duplicate", "keys": "Ctrl D"},
                    {"id": "-", "label": "s1"}, {"id": "del", "label": "Delete", "keys": "Del", "danger": True}];
        }
        if menu["kind"] == "edge" {
            return [{"id": "insert", "label": "Insert a step here…"}, {"id": "guard", "label": "Edit guard"},
                    {"id": "-", "label": "s1"}, {"id": "del", "label": "Delete edge", "keys": "Del", "danger": True}];
        }
        return [{"id": "add", "label": "Add a step here…", "keys": "dbl-click"}, {"id": "chat", "label": "Ask the chat to change the agent"},
                {"id": "layout", "label": "Tidy layout", "keys": "L"}, {"id": "fit", "label": "Fit to screen", "keys": "F"},
                {"id": "validate", "label": "Validate", "keys": "Ctrl ↵"}];
    }
    def menu_pick(a: str) {
        m = menu;
        menu = None;
        d = h["present"];
        if m["kind"] == "node" {
            nid = m["id"];
            if a == "ask" { onAsk(nid); }
            elif a == "edit" { act("edit"); }
            elif a == "add" { plus(nid, m["x"] + 140, m["y"]); }
            elif a == "tool" { r = newTool(d, nid); edit(r["doc"], ""); toolOpen = r["name"]; tab = "tools"; }
            elif a == "entry" { edit(makeEntry(d, nid), ""); }
            elif a == "dup" { r = duplicateNode(d, nid); edit(r["doc"], ""); select(r["id"]); }
            elif a == "del" { edit(removeNodes(d, [nid]), ""); select(""); }
        } elif m["kind"] == "edge" {
            i = m["index"];
            if a == "insert" { pal = {"addOnly": True, "from": "", "pos": None, "edge": i, "x": m["x"] - 140, "y": m["y"] + 8, "title": "Insert a step on this edge…"}; }
            elif a == "guard" { selEdge = i; tab = "inspect"; focusSoon(".sb .insp input.mono"); }
            elif a == "del" { edit(removeEdges(d, [i]), ""); selEdge = -1; }
        } else {
            if a == "add" { quick_add("", m["x"], m["y"], m["pos"]); } else { act(a); }
        }
    }

    # -------------------------------------------------------------- Sigil

    def verdict(d: any, g: any) -> any {
        ok = bool(g and g["ok"]);
        said = str(g["report"] if (g and g["report"]) else (g["error"] if (g and g["error"]) else ""));
        return {"state": "ok" if ok else "fail", "findings": gateFindings(d, ok, said), "report": said};
    }
    async def do_validate() {
        snap = text;
        d = doc;
        gate = {"state": "running", "findings": [], "report": ""};
        r: any = await call("builder_gate", {"agir": snap});
        gate = verdict(d, r);
        gates = withKey(gates, snap, gate);
        if gate["state"] == "ok" { toast("Gate passed: it compiles and type-checks", "ok"); }
        else { toast("The gate found problems", "error"); probOpen = True; }
    }
    async def do_save() -> bool {
        if saving { return False; }
        saving = True;
        snap = text;
        d = doc;
        was = signature;
        gate = {"state": "running", "findings": [], "report": ""};
        r: any = await call("builder_save", {"agir": snap});
        saving = False;
        gate = verdict(d, r["gate"] if (r and r["gate"]) else {"ok": False, "report": str(r["error"] if r else "")});
        gates = withKey(gates, snap, gate);
        if r and r["ok"] {
            signature = str(r["signature"]);
            version = int(r["version"]);
            savedText = snap;
            stash(snap, signature, version, True);
            if not was { forget(""); }
            toast("Saved " + signature + " v" + str(version) + " to the library", "ok");
            onSaved(signature);
            return True;
        }
        toast(str(r["error"] if (r and r["error"]) else "Save failed"), "error");
        probOpen = True;
        return False;
    }
    async def do_run(task: str) {
        if not task.strip() { tab = "run"; return; }
        if dirty or (not signature) {
            ok = await do_save();
            if not ok { return; }
        }
        r: any = await call("builder_run_start", {"signature": signature, "task": task});
        if not (r and r["ok"]) { toast(str(r["error"] if r else "Could not start the run"), "error"); return; }
        job = str(r["job"]);
        runJob = job;
        run = {"done": False, "trace": [], "result": "", "log": "", "succeeded": False, "error": ""};
        tab = "run";
        while runJob == job {
            await sleep(700);
            s: any = await call("builder_run_status", {"job": job});
            if runJob != job { break; }
            if not (s and s["ok"]) { run = {**run, "done": True, "error": str(s["error"] if s else "lost the run")}; break; }
            run = s;
            if s["done"] {
                toast("Run succeeded" if s["succeeded"] else "The run stopped; the Run tab says why", "ok" if s["succeeded"] else "error");
                break;
            }
        }
    }

    # -------------------------------------------------------------- actions (keys, palette, menus)

    def act(a: str) {
        if a == "escape" {
            if pal { pal = None; } elif menu { menu = None; } elif modal { modal = ""; }
            else { selected = ""; selEdge = -1; hover = ""; }
        }
        elif a == "undo" { h = undo(h); changed = []; keep(); }
        elif a == "redo" { h = redo(h); changed = []; keep(); }
        elif a == "save" { do_save(); }
        elif a == "validate" { do_validate(); }
        elif a == "run" { tab = "run"; focusSoon(".sb .tab-body textarea"); }
        elif a == "palette" { pal = {"addOnly": False, "from": "", "pos": None, "edge": -1, "x": 0, "y": 0, "title": "Add a step or run an action…"}; }
        elif a == "chat" { onAsk(selected); }
        elif a == "new" { forget(""); onClose(); }
        elif a == "help" { modal = "help"; }
        elif a == "fit" { drive("fit"); }
        elif a == "layout" { edit(autoLayout(h["present"]), ""); later(30, lambda { drive("fit"); }); }
        elif a == "duplicate" {
            if selected { r = duplicateNode(h["present"], selected); edit(r["doc"], ""); select(r["id"]); }
        }
        elif a == "edit" {
            if selected { tab = "inspect"; focusSoon(".sb .insp textarea"); }
        }
    }

    # Re-bound every render, so a key always acts on the current state.
    useEffect(lambda { return onKeys(act); });

    # -------------------------------------------------------------- derived view

    # The gate's verdict belongs to the text it judged: undo back to a judged
    # version and its verdict comes back; any other text has not been judged.
    gv: any = gate if gate["state"] == "running" else (gates[text] if gates[text] else IDLE);
    findings = cat(lint(doc), gv["findings"]);
    issues = issuesByNode(findings);
    trace: list[str] = (run["trace"] if run else []) or [];
    running = bool(run) and (not run["done"]);
    failed = bool(run) and bool(run["done"]) and (not run["succeeded"]);
    fv = view(doc, {"selected": selected, "selectedEdge": selEdge, "trace": trace, "issues": issues, "changed": changed,
                    "hoverCarry": hover, "running": running, "failed": failed, "onHover": set_hover, "onPlus": plus});
    st = stats(doc);
    errs = len([f for f in findings if f["severity"] == "error"]);

    if loadErr {
        return <div className="sb studio"><div className="pad"><div className="err">{loadErr}</div>
            <button className="ghost" onClick={lambda (e: MouseEvent) { onClose(); }}>Back</button></div></div>;
    }

    return <div className="sb studio">
        <header className="top">
            <input className="agent-name" value={doc["name"]} title="the agent's name: its signature in the library"
                   onChange={lambda (e: ChangeEvent) {
                       v = slug(e.target.value) if e.target.value else "";
                       edit({**doc, "name": v, "walker": {**doc["walker"], "name": camel(v or "agent")}}, "name");
                   }}/>
            <span className={"save-state" + (" dirty" if (dirty and signature) else "")}>
                {("Loading…" if loading else (("unsaved" if dirty else ("v" + str(version) + " saved")) if signature else ("not saved yet" if len(doc["nodes"]) else "")))}
            </span>
            <div className="grow"></div>
            <button className="icon" disabled={not canUndo(h)} title="Undo (Ctrl Z)" onClick={lambda (e: MouseEvent) { act("undo"); }}>↶</button>
            <button className="icon" disabled={not canRedo(h)} title="Redo (Ctrl Shift Z)" onClick={lambda (e: MouseEvent) { act("redo"); }}>↷</button>
            <button className="icon" title="Tidy layout (L)" onClick={lambda (e: MouseEvent) { act("layout"); }}>⊞</button>
            <button className={"icon" + (" on" if palOpen else "")} title="Show the instruction palette"
                    onClick={lambda (e: MouseEvent) { palOpen = not palOpen; }}>☰</button>
            <button className="cmdk-btn" onClick={lambda (e: MouseEvent) { act("palette"); }}>Add a step… <kbd>/</kbd></button>
            <span className="sep"></span>
            <button className={"ghost gate-btn " + gv["state"]} disabled={gate["state"] == "running"}
                    onClick={lambda (e: MouseEvent) { do_validate(); }} title="Ctrl Enter">
                {"Checking…" if gate["state"] == "running" else "Validate"}
            </button>
            <button className="ghost" disabled={saving or len(doc["nodes"]) == 0} onClick={lambda (e: MouseEvent) { do_save(); }} title="Ctrl S">
                {"Saving…" if saving else "Save"}
            </button>
            <button className="primary" disabled={len(doc["nodes"]) == 0} onClick={lambda (e: MouseEvent) { act("run"); }}>
                {"Running…" if running else "Run"}
            </button>
            <button className="ghost" title="Back to the read-only view" onClick={lambda (e: MouseEvent) { onClose(); }}>Done</button>
        </header>

        <div className={"main" + (" with-palette" if palOpen else "")}>
            {palOpen and <Palette onAdd={add_op} outline={doc["nodes"]} selected={selected}
                                  onPick={lambda (nid: str) { select(nid, True); }}/>}
            <ReactFlowProvider>
                <Canvas nodes={fv["nodes"]} edges={fv["edges"]} cmd={cmd} stats={st} dark={dark}
                        onNodes={on_nodes} onEdges={on_edges} onConnect={on_connect} onDropOp={drop_op}
                        onQuickAdd={quick_add} onNodeMenu={node_menu} onEdgeMenu={edge_menu}
                        onPane={lambda { selected = ""; selEdge = -1; }} onPaneMenu={pane_menu}/>
            </ReactFlowProvider>
            <aside className="side">
                <nav className="tabs">
                    {for t in TABS {
                        <button key={t[0]} className={"tab" + (" on" if tab == t[0] else "")}
                                onClick={lambda (e: MouseEvent) { tab = t[0]; }}>
                            {t[1]}{(t[0] == "run" and running) and <span className="pulse"></span>}
                        </button>
                    }}
                </nav>
                <div className="tab-body">
                    {if tab == "inspect" {
                        if selected and nodeById(doc, selected) {
                            <NodeInspector key={selected} doc={doc} id={selected} issues={findings} onDoc={edit}
                                           onSelect={lambda (nid: str) { select(nid, True); }}
                                           onTool={lambda (name: str) { toolOpen = name; tab = "tools"; }}
                                           onHover={set_hover}/>
                        } elif selEdge >= 0 and selEdge < len(doc["edges"]) {
                            <EdgeInspector key={"e" + str(selEdge)} doc={doc} index={selEdge} onDoc={edit}
                                           onDone={lambda { selEdge = -1; }}/>
                        } else {
                            <div className="pad agent">
                                <div className="sub">Agent</div>
                                <label className="field"><span className="field-label">What it is for<em> · the library's description</em></span>
                                    <textarea rows={3} value={doc["description"] or ""} placeholder="One or two sentences."
                                              onChange={lambda (e: ChangeEvent) { edit({**doc, "description": e.target.value}, "desc"); }}/>
                                </label>
                                <div className="kv"><span>walker</span><b className="mono">{doc["walker"]["name"]}</b></div>
                                <div className="kv"><span>steps</span><b>{st["nodes"]} ({st["model"]} model, {st["code"]} code)</b></div>
                                <div className="kv"><span>problems</span><b className={"bad" if errs else ""}>{plural(errs, "error")}</b></div>
                                <div className="sub">Tips</div>
                                <ul className="tips">
                                    <li>Ask the chat beside this to add, change, wire or explain steps. Its edits land here, and Ctrl Z undoes each one.</li>
                                    <li>Select a step to edit it; drag between handles to connect.</li>
                                    <li>Hover a carry chip to see the data flow.</li>
                                    <li>Right-click anything for more; <kbd>?</kbd> lists every shortcut.</li>
                                </ul>
                            </div>
                        }
                    } elif tab == "data" {
                        <DataPanel doc={doc} onDoc={edit} onHover={set_hover} hot={hover}/>
                    } elif tab == "tools" {
                        <ToolsPanel doc={doc} open={toolOpen} onOpen={lambda (k: str) { toolOpen = k; }} onDoc={edit}/>
                    } elif tab == "yaml" {
                        <YamlPanel doc={doc} onDoc={edit}/>
                    } else {
                        <RunPanel signature={signature} dirty={dirty} run={run} onRun={do_run}
                                  onStop={lambda { runJob = ""; run = {**run, "done": True}; }}/>
                    }}
                </div>
            </aside>
        </div>

        <Problems findings={findings} open={probOpen} gate={gv}
                  onToggle={lambda { probOpen = not probOpen; }}
                  onPick={lambda (nid: str) { select(nid, True); }}/>

        {pal and <CommandPalette addOnly={pal["addOnly"]} title={pal["title"]} x={pal["x"]} y={pal["y"]}
                                 onPick={pick} onClose={lambda { pal = None; }}/>}
        {menu and <ContextMenu x={menu["x"]} y={menu["y"]} items={menu_items()} onPick={menu_pick}
                               onClose={lambda { menu = None; }}/>}
        {(modal == "help") and <HelpDialog onClose={lambda { modal = ""; }}/>}
        <Toasts items={toasts} onDrop={drop_toast}/>
    </div>;
}
