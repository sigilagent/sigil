"""The canvas: one React Flow surface and the instruction card drawn on it.

The document is the only state that matters; the canvas draws whatever the App
hands it and reports gestures back (move, select, connect, drop, delete). What
the canvas alone knows, the measured size of each card, it keeps itself, so a
re-derived node list never makes React Flow re-measure (and blink).
"""

import from "@xyflow/react" { ReactFlow, Background, Controls, MiniMap, Panel, Position, useReactFlow }
import from "./ui.js" { FlowHandle, dragOver, dropped, pointer, endedOnPane, plural, withSizes, sizesFrom, minimapColor }

# ------------------------------------------------------------------ the card

def:pub OpNode(id: str, data: any, selected: bool = False) -> JsxElement {
    reads: list[str] = data["reads"] or [];
    writes: list[str] = data["writes"] or [];
    state = (" failed" if data["failed"] else (" current" if data["current"] else (" visited" if data["visited"] else "")))
        + (" sel" if selected else "")
        + (" flow-" + data["flow"] if data["flow"] else "")
        + (" has-issue" if data["issue"] else "")
        + (" changed" if data["changed"] else "");

    def enter(c: str) -> Callable[[MouseEvent], None] {
        return lambda (e: MouseEvent) -> None { if data["onHover"] { data["onHover"](c); } };
    }
    def leave(e: MouseEvent) -> None { if data["onHover"] { data["onHover"](""); } }
    def plus(e: MouseEvent) -> None {
        e.stopPropagation();
        if data["onPlus"] { data["onPlus"](id, e.clientX, e.clientY); }
    }

    <div className={"op" + state} style={{"--c": data["color"]}}>
        <FlowHandle type="target" position={Position.Top} className="h"/>
        <div className="op-head">
            <span className="op-code">{data["op"]}{(("·" + data["surface"]) if data["surface"] else "")}</span>
            {data["entry"] and <span className="op-entry" title="entry: the walker starts here">▶ entry</span>}
            {data["issue"] and <span className="op-issue" title={data["issue"]}>{"!" if str(data["issue"]).startswith("error") else "?"}</span>}
            {data["failed"] and <span className="op-issue" title="the run stopped here">×</span>}
            {data["visited"] and (not data["current"]) and (not data["failed"]) and <span className="op-done" title="ran">✓</span>}
        </div>
        <div className="op-id">{id}</div>
        {data["doc"] and <div className="op-doc">{data["doc"]}</div>}
        <div className="op-io">
            {for r in reads {
                <span key={"r" + r} className={"chip in" + (" hot" if data["hoverCarry"] == r else "")}
                      onMouseEnter={enter(r)} onMouseLeave={leave}>{r}</span>
            }}
            {(len(reads) > 0 and len(writes) > 0) and <span className="arrow">→</span>}
            {for w in writes {
                <span key={"w" + w} className={"chip out" + (" hot" if data["hoverCarry"] == w else "")}
                      onMouseEnter={enter(w)} onMouseLeave={leave}>{w}</span>
            }}
            {data["tool"] and <span className="chip tool" title="tool">⚙ {data["tool"]}</span>}
        </div>
        {(not data["running"]) and <button className="op-plus" title="add the next step" onClick={plus}>+</button>}
        <FlowHandle type="source" position={Position.Bottom} className="h"/>
    </div>
}

glob NODE_TYPES: dict[str, any] = {"op": OpNode};

# ------------------------------------------------------------------ the surface

# `cmd` is how the App drives the viewport: {"kind": "fit"|"focus", "id", "n"};
# `n` changes on every command so the same one can be sent twice.
def:pub Canvas(
    nodes: list[any],
    edges: list[any],
    cmd: any,
    stats: any,
    onNodes: Callable[[list[any]], None],
    onEdges: Callable[[list[any]], None],
    onConnect: Callable[[any], None],
    onDropOp: Callable[[str, any], None],
    onQuickAdd: Callable[[str, float, float, any], None],
    onNodeMenu: Callable[[str, float, float], None],
    onEdgeMenu: Callable[[int, float, float], None],
    onPane: Callable[[], None],
    onPaneMenu: Callable[[float, float, any], None],
    dark: bool = True
) -> JsxElement {
    has sizes: dict[str, any] = {};
    rf = useReactFlow();

    can with [cmd] entry {
        if cmd and cmd["kind"] == "fit" {
            rf.fitView({"padding": 0.2, "duration": 350});
        } elif cmd and cmd["kind"] == "focus" {
            n = rf.getNode(cmd["id"]);
            if n {
                w = (n["measured"] or {})["width"] or 230;
                h = (n["measured"] or {})["height"] or 90;
                rf.setCenter(n["position"]["x"] + w / 2, n["position"]["y"] + h / 2, {"zoom": 1.1, "duration": 400});
            }
        }
    }

    def node_changes(changes: list[any]) -> None {
        s = sizesFrom(sizes, changes);
        if s != sizes { sizes = s; }
        onNodes(changes);
    }
    def drop(e: DragEvent) -> None {
        op = dropped(e);
        if op {
            e.preventDefault();
            onDropOp(op, rf.screenToFlowPosition({"x": e.clientX, "y": e.clientY}));
        }
    }
    def connect_end(e: any, st: any) -> None {
        # A wire dropped on empty canvas asks what goes there.
        if st and (not st["isValid"]) and st["fromNode"] and endedOnPane(e) {
            p = pointer(e);
            onQuickAdd(st["fromNode"]["id"], p["x"], p["y"], rf.screenToFlowPosition(p));
        }
    }
    def node_menu(e: MouseEvent, n: any) -> None { e.preventDefault(); onNodeMenu(n["id"], e.clientX, e.clientY); }
    def edge_menu(e: MouseEvent, ed: any) -> None { e.preventDefault(); onEdgeMenu(ed["data"]["index"], e.clientX, e.clientY); }
    def pane_menu(e: MouseEvent) -> None {
        e.preventDefault();
        onPaneMenu(e.clientX, e.clientY, rf.screenToFlowPosition({"x": e.clientX, "y": e.clientY}));
    }
    def pane_dbl(e: MouseEvent) -> None {
        if endedOnPane(e) { onQuickAdd("", e.clientX, e.clientY, rf.screenToFlowPosition({"x": e.clientX, "y": e.clientY})); }
    }

    <div className="canvas" onDragOver={dragOver} onDrop={drop} onDoubleClick={pane_dbl}>
        <ReactFlow
            nodes={withSizes(nodes, sizes)}
            edges={edges}
            nodeTypes={NODE_TYPES}
            onNodesChange={node_changes}
            onEdgesChange={onEdges}
            onConnect={onConnect}
            onConnectEnd={connect_end}
            onNodeContextMenu={node_menu}
            onEdgeContextMenu={edge_menu}
            onPaneContextMenu={pane_menu}
            onPaneClick={lambda (e: MouseEvent) -> None { onPane(); }}
            zoomOnDoubleClick={False}
            deleteKeyCode={["Backspace", "Delete"]}
            snapToGrid={True}
            snapGrid={[10, 10]}
            minZoom={0.15}
            fitView={True}
            fitViewOptions={{"padding": 0.25}}
            proOptions={{"hideAttribution": True}}
            colorMode={"dark" if dark else "light"}
        >
            <Background gap={20} size={1.2} color={"#2b2940" if dark else "#d3cfe3"}/>
            <Controls showInteractive={False}/>
            <MiniMap pannable={True} zoomable={True} nodeColor={minimapColor}
                     maskColor={"rgba(8,8,13,0.7)" if dark else "rgba(247,246,251,0.7)"}/>
            <Panel position="top-left">
                <div className="stats">
                    <span>{plural(stats["nodes"], "step")}</span>
                    <span className="dot sem">{stats["model"]} model</span>
                    <span className="dot code">{stats["code"]} code</span>
                    <span>{plural(stats["carries"], "carry")}</span>
                    <span>{plural(stats["tools"], "tool")}</span>
                </div>
            </Panel>
        </ReactFlow>
        {(len(nodes) == 0) and <div className="empty">
            <div className="empty-title">Start your agent</div>
            <div>Drag an instruction from the left, double-click the canvas, or press <kbd>/</kbd></div>
            <div className="empty-sub">or tell the chat what the agent should do, and it draws the steps here</div>
        </div>}
    </div>
}
