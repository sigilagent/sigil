"""The editor's overlays: the command palette, the shortcuts dialog, the right-click
menu and the toasts."""

import from "./ui.js" { paletteItems }

# ------------------------------------------------------------------ command palette

# Ctrl+K / "/" for everything; also the quick-add menu when `addOnly` (a "+" on a
# card, a wire dropped on empty canvas, a double-click).
def:pub CommandPalette(addOnly: bool, title: str, x: float, y: float,
                       onPick: Callable[[any], None], onClose: Callable[[], None]) -> JsxElement {
    has q: str = "";
    has at: int = 0;
    items = paletteItems(q, addOnly);
    def key(e: KeyboardEvent) -> None {
        if e.key == "ArrowDown" { e.preventDefault(); at = min(at + 1, len(items) - 1); }
        elif e.key == "ArrowUp" { e.preventDefault(); at = max(at - 1, 0); }
        elif e.key == "Enter" { e.preventDefault(); if len(items) > 0 { onPick(items[min(at, len(items) - 1)]); } }
        elif e.key == "Escape" { e.preventDefault(); e.stopPropagation(); onClose(); }
    }
    anchored = x > 0 or y > 0;
    style = {"left": str(min(x, 10000)) + "px", "top": str(y) + "px"} if anchored else {};
    <div className="scrim light" onMouseDown={lambda (e: MouseEvent) -> None { if e.target == e.currentTarget { onClose(); } }}>
        <div className={"cmdk" + (" anchored" if anchored else "")} style={style}>
            <input autoFocus={True} value={q} placeholder={title}
                   onChange={lambda (e: ChangeEvent) -> None { q = e.target.value; at = 0; }} onKeyDown={key}/>
            <div className="cmdk-list">
                {(len(items) == 0) and <div className="muted pad">Nothing matches.</div>}
                {for (i, it) in enumerate(items) {
                    <div key={it["kind"] + it["id"]} className={"cmdk-item" + (" at" if i == at else "")}
                         onMouseEnter={lambda (e: MouseEvent) -> None { at = i; }}
                         onClick={lambda (e: MouseEvent) -> None { onPick(it); }}>
                        {(it["kind"] == "op") and <span className="sw" style={{"background": it["color"]}}></span>}
                        <span className="cmdk-label">{it["label"]}</span>
                        <span className="cmdk-hint">{it["hint"]}</span>
                    </div>
                }}
            </div>
            <div className="cmdk-foot">↑↓ choose · Enter {("add" if addOnly else "run")} · Esc close</div>
        </div>
    </div>
}

# ------------------------------------------------------------------ modal frame

def:pub Modal(title: str, onClose: Callable[[], None], wide: bool = False, children: any = None) -> JsxElement {
    <div className="scrim" onMouseDown={lambda (e: MouseEvent) -> None { if e.target == e.currentTarget { onClose(); } }}>
        <div className={"modal" + (" wide" if wide else "")}>
            <div className="modal-head"><b>{title}</b><button className="x" onClick={lambda (e: MouseEvent) -> None { onClose(); }}>×</button></div>
            <div className="modal-body">{children}</div>
        </div>
    </div>
}

# ------------------------------------------------------------------ help

glob SHORTCUTS: list[list[str]] = [
    ["Ctrl K  or  /", "command palette: add a step, or run any action"],
    ["double-click canvas", "add a step there"],
    ["drag a wire to empty canvas", "add the next step, already connected"],
    ["+ under a card", "add the next step"],
    ["right-click", "step / edge / canvas menu"],
    ["hover a carry chip", "light up who writes and who reads it"],
    ["Delete / Backspace", "remove the selection"],
    ["Ctrl D", "duplicate the selected step"],
    ["E", "edit the selected step's prompt"],
    ["Ctrl Z / Ctrl Shift Z", "undo / redo"],
    ["Ctrl Enter", "validate with Sigil's gates"],
    ["Ctrl S", "save to the library (gated)"],
    ["L / F", "tidy layout / fit to screen"],
    ["Esc", "close, deselect"],
    ["the chat", "ask it to add, change, wire or explain steps: its edits land here, one Ctrl Z each"]
];

def:pub HelpDialog(onClose: Callable[[], None]) -> JsxElement {
    <Modal title="Shortcuts" onClose={onClose}>
        <table className="tbl keys">
            <tbody>
                {for (i, s) in enumerate(SHORTCUTS) { <tr key={str(i)}><td><kbd>{s[0]}</kbd></td><td>{s[1]}</td></tr> }}
            </tbody>
        </table>
    </Modal>
}

# ------------------------------------------------------------------ right-click menu

def:pub ContextMenu(x: float, y: float, items: list[any], onPick: Callable[[str], None], onClose: Callable[[], None]) -> JsxElement {
    <div className="scrim clear" onMouseDown={lambda (e: MouseEvent) -> None { if e.target == e.currentTarget { onClose(); } }}
         onContextMenu={lambda (e: MouseEvent) -> None { e.preventDefault(); onClose(); }}>
        <div className="ctx" style={{"left": str(x) + "px", "top": str(y) + "px"}}>
            {for it in items {
                if it["id"] == "-" { <div key={it["label"]} className="ctx-sep"></div>; }
                else {
                    <div key={it["id"]} className={"ctx-item" + (" danger" if it["danger"] else "")}
                         onClick={lambda (e: MouseEvent) -> None { onPick(it["id"]); }}>
                        <span>{it["label"]}</span><span className="muted">{it["keys"] or ""}</span>
                    </div>
                }
            }}
        </div>
    </div>
}

# ------------------------------------------------------------------ toasts

def:pub Toasts(items: list[any], onDrop: Callable[[int], None]) -> JsxElement {
    <div className="toasts">
        {for t in items {
            <div key={str(t["id"])} className={"toast " + t["kind"]} onClick={lambda (e: MouseEvent) -> None { onDrop(t["id"]); }}>
                {t["text"]}
            </div>
        }}
    </div>
}
