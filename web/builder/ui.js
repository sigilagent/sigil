// The canvas's interaction layer: history, quick-add, search, highlighting,
// keyboard and drag-and-drop. Pure where it can be (tested in ui.test.js); the
// Jac components call these and keep only rendering and state.
import * as A from "./agir.js";

// ---------------------------------------------------------------- history

// Undo/redo over immutable documents. Edits that share a `key` and land within a
// beat of each other (typing in a field, a drag) collapse into one step.
const COALESCE_MS = 1200;

export function history(doc) {
  return { past: [], present: doc, future: [], key: "", at: 0 };
}

export function commit(h, doc, key = "") {
  if (!doc || doc === h.present) return h;
  const now = Date.now();
  if (key && key === h.key && now - h.at < COALESCE_MS) return { ...h, present: doc, future: [], at: now };
  return { past: [...h.past, h.present].slice(-200), present: doc, future: [], key, at: now };
}

export function reset(h, doc) {
  return { past: [...h.past, h.present].slice(-200), present: doc, future: [], key: "", at: 0 };
}

export const canUndo = (h) => h.past.length > 0;
export const canRedo = (h) => h.future.length > 0;

export function undo(h) {
  if (!h.past.length) return h;
  return { past: h.past.slice(0, -1), present: h.past[h.past.length - 1], future: [h.present, ...h.future], key: "", at: 0 };
}

export function redo(h) {
  if (!h.future.length) return h;
  return { past: [...h.past, h.present], present: h.future[0], future: h.future.slice(1), key: "", at: 0 };
}

// ---------------------------------------------------------------- structural edits

// A new instruction, wired from `fromId` when given, placed at `pos` (or under
// its source). Returns {doc, id}.
export function addConnected(doc, op, fromId, pos) {
  let at = pos;
  if (!at && fromId && doc.studio.layout[fromId]) {
    const p = doc.studio.layout[fromId];
    const siblings = doc.edges.filter((e) => e.from === fromId).length;
    at = { x: p.x + siblings * (A.NODE_W + 40), y: p.y + A.NODE_H + 70 };
  }
  const r = A.addNode(doc, op, at || A.nextPosition(doc));
  return { doc: fromId ? A.addEdge(r.doc, fromId, r.id) : r.doc, id: r.id };
}

// Drop a new instruction onto an edge: from -> new -> to.
export function insertOnEdge(doc, index, op) {
  const e = doc.edges[index];
  if (!e) return { doc, id: "" };
  const a = doc.studio.layout[e.from] || { x: 0, y: 0 };
  const b = doc.studio.layout[e.to] || { x: 0, y: 200 };
  const r = A.addNode(doc, op, { x: Math.round((a.x + b.x) / 2), y: Math.round((a.y + b.y) / 2) });
  let d = A.removeEdges(r.doc, [index]);
  d = A.addEdge(A.addEdge(d, e.from, r.id), r.id, e.to);
  // keep the guard on the half that leaves the decision
  if (e.guard !== undefined) d = A.updateEdge(d, d.edges.length - 2, { guard: e.guard });
  return { doc: d, id: r.id };
}

export function duplicateNode(doc, id) {
  const n = A.nodeById(doc, id);
  if (!n) return { doc, id: "" };
  const nid = A.uniqueId(doc, id + "_copy");
  const p = doc.studio.layout[id] || A.nextPosition(doc);
  // A copy writes nothing yet: two producers of one carry is a W-error.
  const copy = { ...structuredClone(n), id: nid, writes: n.writes ? [] : undefined };
  if (copy.writes === undefined) delete copy.writes;
  return {
    doc: {
      ...doc,
      nodes: [...doc.nodes, copy],
      studio: { ...doc.studio, layout: { ...doc.studio.layout, [nid]: { x: p.x + 40, y: p.y + 40 } } },
    },
    id: nid,
  };
}

// The entry is the first instruction (spec: nodes[0]).
export function makeEntry(doc, id) {
  const n = A.nodeById(doc, id);
  if (!n || doc.nodes[0] === n) return doc;
  return { ...doc, nodes: [n, ...doc.nodes.filter((m) => m !== n)] };
}

// Re-run the layout but keep the viewport readable: only when asked.
export const relayout = (doc) => A.autoLayout(doc);

// ---------------------------------------------------------------- command palette

// Subsequence match with a bonus for word starts; lower is better, -1 = no match.
export function score(text, q) {
  const t = String(text).toLowerCase();
  const s = String(q || "").toLowerCase().trim();
  if (!s) return 0;
  const at = t.indexOf(s);
  if (at >= 0) return at === 0 ? 0 : 1 + at / 100;
  let i = 0;
  let gaps = 0;
  for (const ch of s) {
    const j = t.indexOf(ch, i);
    if (j < 0) return -1;
    gaps += j - i;
    i = j + 1;
  }
  return 2 + gaps / 10;
}

const ACTIONS = [
  { id: "validate", label: "Validate with Sigil's gates", keys: "Ctrl+Enter" },
  { id: "save", label: "Save to the library", keys: "Ctrl+S" },
  { id: "run", label: "Run the saved agent…", keys: "" },
  { id: "layout", label: "Tidy the layout", keys: "L" },
  { id: "fit", label: "Fit the graph to the screen", keys: "F" },
  { id: "chat", label: "Ask the chat to change this agent…", keys: "" },
  { id: "new", label: "New empty agent", keys: "" },
  { id: "undo", label: "Undo", keys: "Ctrl+Z" },
  { id: "redo", label: "Redo", keys: "Ctrl+Shift+Z" },
  { id: "help", label: "Keyboard shortcuts", keys: "?" },
];

// The better of two scores, ignoring misses (a description hit scores +1, so
// it is below a name hit, and a miss there is 0 not -1).
function best(a, b) {
  const ok = [a, b > 0 ? b : -1].filter((x) => x >= 0);
  return ok.length ? Math.min(...ok) : -1;
}

// Items for the palette: instructions to add first, then actions; or, when
// `addOnly`, just the instructions (the "+" on a node, a drag into empty space).
export function paletteItems(q, addOnly = false) {
  const ops = Object.keys(A.OPCODES).map((op) => ({
    kind: "op", id: op, label: op, hint: A.OPCODES[op].blurb, color: A.colorOf(op), cls: A.classOf(op),
    s: best(score(op, q), score(A.OPCODES[op].blurb, q) + 1),
  }));
  const acts = addOnly ? [] : ACTIONS.map((a) => ({ kind: "action", id: a.id, label: a.label, hint: a.keys, color: "", cls: "", s: score(a.label, q) }));
  return [...ops, ...acts]
    .filter((x) => x.s >= 0)
    .sort((a, b) => a.s - b.s || (a.kind === b.kind ? 0 : a.kind === "op" ? -1 : 1))
    .slice(0, 14);
}

// ---------------------------------------------------------------- canvas view

// toFlow, plus what only the live canvas knows: which carry the pointer is on,
// and the callbacks a node calls back with.
export function view(doc, ui) {
  const f = A.toFlow(doc, ui);
  const carry = ui.hoverCarry || "";
  const touches = (n) => carry && ((n.reads || []).includes(carry) || (n.writes || []).includes(carry));
  const nodes = f.nodes.map((n) => {
    const src = A.nodeById(doc, n.id) || {};
    const flow = !carry ? "" : (src.writes || []).includes(carry) ? "writes" : (src.reads || []).includes(carry) ? "reads" : "dim";
    return {
      ...n,
      data: {
        ...n.data,
        flow,
        hoverCarry: carry,
        doc: src.doc || "",
        surface: src.surface || "",
        running: !!ui.running,
        current: !!n.data.current && !!ui.running,
        failed: !!n.data.current && !ui.running && !!ui.failed,
        changed: (ui.changed || []).includes(n.id),
        onHover: ui.onHover,
        onPlus: ui.onPlus,
      },
    };
  });
  const byId = Object.fromEntries(doc.nodes.map((n) => [n.id, n]));
  const edges = f.edges.map((e) => {
    const lit = carry && touches(byId[e.source] || {}) && touches(byId[e.target] || {});
    return {
      ...e,
      type: "smoothstep",
      markerEnd: { type: "arrowclosed", width: 18, height: 18 },
      className: e.className + (carry ? (lit ? " lit" : " dim") : ""),
    };
  });
  return { nodes, edges };
}

// ---------------------------------------------------------------- edits from the chat

// A step an agent added has no canvas position. Put each one just under the
// positioned step that leads into it (or under everything), nudged right until it
// overlaps nothing, so an edit never re-lays-out what the person arranged.
export function placeMissing(doc) {
  if (!A.needsLayout(doc)) return doc;
  const layout = { ...doc.studio.layout };
  const taken = (p) => Object.values(layout).some((q) => Math.abs(q.x - p.x) < A.NODE_W && Math.abs(q.y - p.y) < A.NODE_H);
  let pending = doc.nodes.filter((n) => !layout[n.id]).map((n) => n.id);
  // Repeated passes, so a chain of new steps hangs off its own first step.
  for (let pass = 0; pending.length && pass < doc.nodes.length + 1; pass++) {
    const left = [];
    for (const id of pending) {
      const from = doc.edges.find((e) => e.to === id && layout[e.from]);
      if (!from && pass === 0 && doc.edges.some((e) => e.to === id && pending.includes(e.from))) { left.push(id); continue; }
      const base = from ? layout[from.from] : null;
      let p = base ? { x: base.x, y: base.y + A.NODE_H + 60 } : A.nextPosition({ ...doc, studio: { ...doc.studio, layout } });
      while (taken(p)) p = { x: p.x + A.NODE_W + 40, y: p.y };
      layout[id] = p;
    }
    pending = left;
  }
  return { ...doc, studio: { ...doc.studio, layout } };
}

// An edited document from the chat, on the canvas as the person left it: steps
// that survived keep their positions (whatever the agent did to the studio block),
// and only new steps are placed.
export function adopt(before, after) {
  const ids = new Set(after.nodes.map((n) => n.id));
  const keep = {};
  for (const [k, v] of Object.entries((before.studio && before.studio.layout) || {})) if (ids.has(k)) keep[k] = v;
  const layout = { ...keep, ...((after.studio && after.studio.layout) || {}) };
  for (const k of Object.keys(layout)) if (!ids.has(k)) delete layout[k];
  return placeMissing({ ...after, studio: { ...(after.studio || {}), layout } });
}

// Which steps an edit touched: added, or changed in anything but position.
export function changedNodes(before, after) {
  const strip = (n) => JSON.stringify(n);
  const old = Object.fromEntries((before.nodes || []).map((n) => [n.id, strip(n)]));
  const edgesOf = (d, id) => JSON.stringify((d.edges || []).filter((e) => e.from === id));
  return (after.nodes || [])
    .filter((n) => old[n.id] !== strip(n) || edgesOf(before, n.id) !== edgesOf(after, n.id))
    .map((n) => n.id);
}

export function stats(doc) {
  const by = (c) => doc.nodes.filter((n) => A.classOf(n.type) === c).length;
  return {
    nodes: doc.nodes.length,
    edges: doc.edges.length,
    model: by("semantic") + by("delegated"),
    code: by("executable") + by("control") + by("termination"),
    carries: Object.keys(doc.walker.carries || {}).length,
    tools: Object.keys(doc.tools || {}).length,
  };
}

// ---------------------------------------------------------------- keyboard

function typing(target) {
  if (!target) return false;
  const tag = (target.tagName || "").toLowerCase();
  return tag === "input" || tag === "textarea" || tag === "select" || !!target.isContentEditable;
}

// A keydown -> the action it means, or "".
export function keyAction(e) {
  const mod = e.metaKey || e.ctrlKey;
  const k = String(e.key || "").toLowerCase();
  if (k === "escape") return "escape";
  if (mod && k === "z") return e.shiftKey ? "redo" : "undo";
  if (mod && k === "y") return "redo";
  if (mod && k === "s") return "save";
  if (mod && k === "enter") return "validate";
  if (mod && k === "k") return "palette";
  if (mod && k === "d") return typing(e.target) ? "" : "duplicate";
  if (mod || e.altKey || typing(e.target)) return "";
  if (k === "/") return "palette";
  if (k === "f") return "fit";
  if (k === "l") return "layout";
  if (k === "?") return "help";
  if (k === "e") return "edit";
  return "";
}

// In the console the editor shares the page with the chat: its keys act only when
// focus is inside the editor (.sb) or on nothing in particular, never while you
// type in the chat or anywhere else.
export function ownsKey(e) {
  const t = e.target;
  if (!t || t === document.body || t === document.documentElement) return true;
  return !!(t.closest && t.closest(".sb"));
}

export function onKeys(handler) {
  const f = (e) => {
    if (!ownsKey(e)) return;
    const a = keyAction(e);
    if (a) {
      e.preventDefault();
      handler(a);
    }
  };
  window.addEventListener("keydown", f);
  return () => window.removeEventListener("keydown", f);
}

// ---------------------------------------------------------------- drag and drop

export const DND = "application/x-sigil-op";

export function dragStart(e, op) {
  e.dataTransfer.setData(DND, op);
  e.dataTransfer.effectAllowed = "copy";
}

export function dragOver(e) {
  if (Array.from(e.dataTransfer.types || []).includes(DND)) {
    e.preventDefault();
    e.dataTransfer.dropEffect = "copy";
  }
}

export const dropped = (e) => (e.dataTransfer ? e.dataTransfer.getData(DND) : "") || "";

// ---------------------------------------------------------------- misc

// One working copy per agent ("~new" for one not yet saved), so moving between
// agents on the shelf never overwrites unsaved work on another.
const LOCAL = "sigil.builder:";
const slot = (signature) => LOCAL + (signature || "~new");

// The working copy, with where it came from: {text, signature, version, clean}.
// A clean copy is the library's own, so there is nothing to keep.
export function stash(text, signature = "", version = 0, clean = false) {
  try {
    if (clean) localStorage.removeItem(slot(signature));
    else localStorage.setItem(slot(signature), JSON.stringify({ text, signature, version, clean }));
  } catch (_) { /* private window */ }
}

export function forget(signature = "") {
  try { localStorage.removeItem(slot(signature)); } catch (_) { /* private window */ }
}

export function unstash(signature = "") {
  try {
    const raw = localStorage.getItem(slot(signature)) || "";
    if (!raw) return null;
    const v = JSON.parse(raw);
    return v && typeof v.text === "string" ? v : null;
  } catch (_) { return null; }
}

export const plural = (n, w) => `${n} ${n === 1 ? w : w.endsWith("y") && !/[aeiou]y$/.test(w) ? w.slice(0, -1) + "ies" : w + "s"}`;

// The point under a pointer event (mouse or touch), for React Flow's onConnectEnd.
export function pointer(e) {
  const t = e && e.changedTouches && e.changedTouches[0];
  return t ? { x: t.clientX, y: t.clientY } : { x: e.clientX, y: e.clientY };
}

// Did a connection drag end on empty canvas (not on a node or handle)?
export function endedOnPane(e) {
  const el = e && e.target;
  return !!(el && el.classList && el.classList.contains("react-flow__pane"));
}

// React Flow's index.d.ts exports `Handle` as both a component and a type alias;
// jac's checker sees only the type, so the component comes through here.
export { Handle as FlowHandle } from "@xyflow/react";

// ---------------------------------------------------------------- measured sizes

// React Flow measures each card once and reports it as a "dimensions" change. The
// App rebuilds node objects every render, so the sizes are carried across here or
// every card would go back to unmeasured (hidden) after each edit.
export function sizesFrom(sizes, changes) {
  let out = sizes;
  for (const c of changes || []) {
    if (c.type === "dimensions" && c.dimensions) {
      const cur = out[c.id];
      if (!cur || cur.width !== c.dimensions.width || cur.height !== c.dimensions.height) {
        if (out === sizes) out = { ...sizes };
        out[c.id] = { width: c.dimensions.width, height: c.dimensions.height };
      }
    }
  }
  return out;
}

export function withSizes(nodes, sizes) {
  return nodes.map((n) => (sizes[n.id] ? { ...n, measured: sizes[n.id] } : n));
}

export const minimapColor = (n) => (n.data && n.data.color) || "#556";

export const isNum = (x) => typeof x === "number";
export const now = () => Date.now();

// Focus a field after React has drawn it.
export function focusSoon(selector) {
  setTimeout(() => {
    const el = document.querySelector(selector);
    if (el) { el.focus(); if (el.select && el.tagName === "INPUT") el.select(); }
  }, 30);
}

export function later(ms, fn) {
  setTimeout(fn, ms);
}

// ---------------------------------------------------------------- form helpers

export const val = (e) => (e && e.target ? String(e.target.value ?? "") : "");

// "name: type" lines <-> an object type's fields.
export function parseFields(text, slugify) {
  const out = {};
  for (const line of String(text || "").split("\n")) {
    const i = line.indexOf(":");
    if (i < 0) continue;
    const k = slugify(line.slice(0, i));
    if (k) out[k] = line.slice(i + 1).trim() || "str";
  }
  return out;
}

export const fieldsText = (fields) => Object.entries(fields || {}).map(([k, v]) => `${k}: ${v}`).join("\n");

// Tab in a code box inserts four spaces; returns the new text, or null.
export function tabInsert(e) {
  if (e.key !== "Tab") return null;
  e.preventDefault();
  const el = e.target;
  const s = el.selectionStart;
  const v = el.value.slice(0, s) + "    " + el.value.slice(el.selectionEnd);
  requestAnimationFrame(() => { el.selectionStart = el.selectionEnd = s + 4; });
  return v;
}

// Jac's `+` on two `any` lists compiles to JS `+` (a string); join them here.
export const cat = (...xs) => [].concat(...xs.map((x) => x || []));

// A copy of `obj` with `key` set. (In client Jac, `{k: v}` with a variable `k`
// compiles to the literal key "k".)
export const withKey = (obj, key, value) => ({ ...(obj || {}), [key]: value });

// Why a run failed, from Sigil's run log: the lines that say so, last first.
export function runFailure(log) {
  const lines = String(log || "").split("\n").map((l) => l.trim()).filter(Boolean);
  const bad = lines.filter((l) => /\bfail(ed)?\b|error|exception|refused|timed? ?out/i.test(l) && !/^DONE fail$/.test(l));
  return bad.slice(-3).map((l) => (l.length > 400 ? l.slice(0, 400) + "…" : l));
}
