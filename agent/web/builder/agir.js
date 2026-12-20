// The AG-IR document model behind the studio: read and write the text, edit it
// immutably, project it onto the canvas, lay it out, and lint it.
//
// Plain JavaScript on purpose. Every function is pure (document in, new document
// out), so the Jac components only hold state and call these, and the whole model
// is unit-tested with bun (agir.test.js) without a browser.
//
// The vocabulary is sigil's AIS (docs/reference/ais-spec.md in the sigil repo):
// thirteen opcodes in five classes, carries for data, edges for control, tools for
// executable bodies. Reading follows the spec's §8.1 leniencies and sigil's
// legacy-opcode canonicalization (src/sigil_ais.jac), so a document opened here
// means what it means to the compiler.

import YAML from "yaml";
import dagre from "@dagrejs/dagre";

// ---------------------------------------------------------------- vocabulary

export const CLASSES = {
  semantic: { label: "Semantic", color: "#a78bfa", unit: "model" },
  delegated: { label: "Delegated", color: "#f472b6", unit: "model" },
  executable: { label: "Executable", color: "#22d3ee", unit: "code" },
  control: { label: "Control", color: "#f5c451", unit: "code" },
  termination: { label: "Return", color: "#4ade80", unit: "code" },
};

// fields: which inspector fields the opcode takes, beyond id/type/doc.
export const OPCODES = {
  SELECT: { cls: "semantic", fields: ["reads", "writes", "output"], blurb: "Choose one member of an enum." },
  EXTRACT: { cls: "semantic", fields: ["reads", "writes", "output"], blurb: "Fill a typed object." },
  MUTATE: { cls: "semantic", fields: ["reads", "writes", "output"], blurb: "Revise a value already produced." },
  GENERATE: { cls: "semantic", fields: ["reads", "writes", "output"], blurb: "Free-form text: the last resort." },
  DELEGATE: { cls: "delegated", fields: ["reads", "writes", "output", "autonomy"], blurb: "A bounded subtask the model orchestrates with tools." },
  COMPUTE: { cls: "executable", fields: ["reads", "writes", "tool", "body"], blurb: "Deterministic code: parse, compute, assemble." },
  OBSERVE: { cls: "executable", fields: ["reads", "writes", "tool"], blurb: "Read the world, or verify." },
  ACT: { cls: "executable", fields: ["reads", "writes", "tool", "surface"], blurb: "Push an effect out: write, run, send." },
  BRANCH: { cls: "control", fields: ["reads", "writes", "tool"], blurb: "Take the edge whose guard holds." },
  LOOP: { cls: "control", fields: ["reads", "writes", "tool"], blurb: "Repeat until a verdict passes or a cap is hit." },
  PARALLEL: { cls: "control", fields: ["reads", "writes", "concurrency"], blurb: "Fan out one worker per item, then join." },
  CALL: { cls: "control", fields: ["reads", "writes", "procedure"], blurb: "Invoke another compiled procedure." },
  RETURN: { cls: "termination", fields: ["reads"], blurb: "Report the produced carries and halt." },
};

export const PALETTE = Object.keys(CLASSES).map((cls) => ({
  cls,
  label: CLASSES[cls].label,
  color: CLASSES[cls].color,
  ops: Object.keys(OPCODES).filter((op) => OPCODES[op].cls === cls),
}));

const LEGACY = {
  "GEN-ENUM": "SELECT", "GEN-FILL": "EXTRACT", "GEN-EDIT": "MUTATE", "GEN-RAW": "GENERATE",
  SENSE: "OBSERVE", CODE: "COMPUTE", ROUTE: "BRANCH", SPAWN: "PARALLEL", TERMINAL: "RETURN",
};

export const GUARD_SENTINELS = ["", "otherwise", "default", "else", "always", "true", "_"];
export const PRIMITIVE_TYPES = ["str", "int", "float", "bool", "list[str]", "list", "dict", "any"];
export const BARE_PARAM_NAMES = ["path", "content", "text", "data", "file", "out", "dest"];
export const BUILTIN_TOOLS = ["read_file", "list_dir", "glob_files", "grep", "write_file", "run_command", "http_get"];
const RESERVED = new Set(("True False None and or not in is if else elif for while def class return " +
  "import from as walker node edge obj has can with visit spawn report root global nonlocal lambda " +
  "del try except async await yield pass enum sem here self visitor").split(" "));
const TOP_ORDER = ["agir_version", "standalone", "shape", "types", "knowledge", "tools", "walker",
  "nodes", "edges", "constraints", "concurrency", "faithfulness"];

export function canonicalOpcode(raw) {
  const k = String(raw ?? "").trim().toUpperCase().replace(/_/g, "-");
  const head = k.split("·")[0].trim();
  if (LEGACY[head]) return LEGACY[head];
  return head.replace(/-/g, "_");
}

export function classOf(op) {
  const o = OPCODES[canonicalOpcode(op)];
  return o ? o.cls : "other";
}

export function colorOf(op) {
  const c = CLASSES[classOf(op)];
  return c ? c.color : "#6f6c86";
}

export const isSentinelGuard = (g) => GUARD_SENTINELS.includes(String(g ?? "").trim().toLowerCase());

// ---------------------------------------------------------------- reading

// The three spellings of a mapping section (§8.1) -> one mapping.
function asMapping(v) {
  if (!v) return {};
  if (Array.isArray(v)) {
    const out = {};
    for (const item of v) {
      if (!item || typeof item !== "object") continue;
      if ("name" in item) {
        const { name, ...rest } = item;
        out[String(name)] = rest;
      } else {
        const keys = Object.keys(item);
        if (keys.length === 1 && item[keys[0]] && typeof item[keys[0]] === "object") out[keys[0]] = item[keys[0]];
      }
    }
    return out;
  }
  return typeof v === "object" ? { ...v } : {};
}

function canonicalNode(n) {
  const node = { ...n, id: String(n.id ?? ""), type: canonicalOpcode(n.type) };
  const raw = String(n.type ?? "");
  if (raw.includes("·") && node.type === "ACT" && !node.surface) node.surface = raw.split("·")[1].trim();
  for (const k of ["reads", "writes"]) {
    if (k in node) node[k] = Array.isArray(node[k]) ? node[k].map(String) : (node[k] == null ? [] : [String(node[k])]);
  }
  return node;
}

// AG-IR text -> document. Never throws: a document that does not parse comes back
// with `error` set and the rest empty, so the editor can show why.
export function parseAgir(text) {
  let src = String(text ?? "").replace(/^\s*```[a-zA-Z]*\s*\n/, "").replace(/\n```\s*$/, "\n");
  let front = {};
  const fm = src.match(/^\s*---\s*\n([\s\S]*?)\n---\s*\n?([\s\S]*)$/);
  try {
    if (fm) {
      front = YAML.parse(fm[1]) || {};
      src = fm[2];
    }
    const body = YAML.parse(src) || {};
    if (typeof body !== "object" || Array.isArray(body)) throw new Error("the document body is not a mapping");
    return normalize({ front, body });
  } catch (e) {
    return { ...emptyDoc(), error: String(e && e.message ? e.message : e) };
  }
}

function normalize({ front, body }) {
  const doc = { ...body };
  doc.name = String(front.name ?? body.name ?? "");
  doc.description = String(front.description ?? body.description ?? "");
  const extraFront = { ...front };
  delete extraFront.name;
  delete extraFront.description;
  if (Object.keys(extraFront).length) doc._front = extraFront;
  doc.types = asMapping(body.types);
  for (const t of Object.values(doc.types)) if (t && t.kind === "object") t.fields = asMapping(t.fields);
  doc.tools = asMapping(body.tools);
  if (body.knowledge !== undefined) doc.knowledge = asMapping(body.knowledge);
  const w = body.walker && typeof body.walker === "object" ? body.walker : {};
  doc.walker = { ...w, name: String(w.name ?? ""), carries: asMapping(w.carries) };
  doc.nodes = (Array.isArray(body.nodes) ? body.nodes : []).filter((n) => n && typeof n === "object").map(canonicalNode);
  doc.edges = (Array.isArray(body.edges) ? body.edges : []).filter((e) => e && typeof e === "object")
    .map((e) => ({ ...e, from: String(e.from ?? ""), to: String(e.to ?? "") }));
  const st = body.studio && typeof body.studio === "object" ? body.studio : {};
  doc.studio = { layout: { ...(st.layout || {}) } };
  return doc;
}

export function emptyDoc(name = "untitled_agent") {
  return {
    name,
    description: "",
    agir_version: 0.2,
    types: {},
    tools: {},
    walker: { name: camel(name), carries: { task: { type: "str", role: "input", doc: "the task, verbatim" } } },
    nodes: [],
    edges: [],
    studio: { layout: {} },
  };
}

// ---------------------------------------------------------------- writing

// Document -> AG-IR text: frontmatter, then the body in the spec's section order,
// edges and carries in flow style so the file reads like the hand-written ones.
export function serializeAgir(doc) {
  const front = { name: doc.name || "untitled_agent", description: doc.description || "", ...(doc._front || {}) };
  const body = {};
  const skip = new Set(["name", "description", "_front", "studio", "error"]);
  for (const k of TOP_ORDER) if (doc[k] !== undefined && !emptySection(k, doc[k])) body[k] = clean(doc[k]);
  for (const k of Object.keys(doc)) if (!skip.has(k) && !(k in body) && !TOP_ORDER.includes(k)) body[k] = clean(doc[k]);
  if (doc.studio && Object.keys(doc.studio.layout || {}).length) body.studio = { layout: roundLayout(doc.studio.layout) };
  const ydoc = new YAML.Document(body);
  const flow = (path) => {
    const n = ydoc.getIn(path, true);
    if (n && n.items) for (const it of n.items) if (it && (it.value || it).items !== undefined) (it.value || it).flow = true;
  };
  flow(["edges"]);
  flow(["walker", "carries"]);
  flow(["studio", "layout"]);
  return "---\n" + YAML.stringify(front, { lineWidth: 0 }) + "---\n" + ydoc.toString({ lineWidth: 0 });
}

function emptySection(k, v) {
  if (["types", "tools", "knowledge"].includes(k)) return !v || Object.keys(v).length === 0 ? k !== "types" : false;
  return false;
}

// Drop editor-only empties: an empty reads/writes list, an empty doc, an undefined.
function clean(v) {
  if (Array.isArray(v)) return v.map(clean);
  if (v && typeof v === "object") {
    const out = {};
    for (const [k, x] of Object.entries(v)) {
      if (x === undefined || x === null) continue;
      if ((k === "reads" || k === "writes") && Array.isArray(x) && x.length === 0) continue;
      if (typeof x === "string" && x === "" && ["doc", "guard", "output", "tool", "surface", "procedure", "body"].includes(k)) continue;
      out[k] = clean(x);
    }
    return out;
  }
  return v;
}

function roundLayout(layout) {
  const out = {};
  for (const [id, p] of Object.entries(layout)) out[id] = { x: Math.round(p.x), y: Math.round(p.y) };
  return out;
}

// ---------------------------------------------------------------- identifiers

export function camel(s) {
  return String(s || "Agent").split(/[^A-Za-z0-9]+/).filter(Boolean)
    .map((w) => w[0].toUpperCase() + w.slice(1)).join("") || "Agent";
}

export function slug(s) {
  let r = String(s ?? "").trim().replace(/[^A-Za-z0-9_]+/g, "_").replace(/^_+|_+$/g, "").toLowerCase();
  if (!r) r = "step";
  if (/^[0-9]/.test(r)) r = "_" + r;
  if (RESERVED.has(r)) r = r + "_";
  return r;
}

export function uniqueId(doc, base) {
  const taken = new Set(doc.nodes.map((n) => n.id));
  const b = slug(base);
  if (!taken.has(b)) return b;
  for (let i = 2; ; i++) if (!taken.has(`${b}_${i}`)) return `${b}_${i}`;
}

// ---------------------------------------------------------------- edits (all immutable)

const DEFAULT_DOC = {
  SELECT: "Choose the member that fits.",
  EXTRACT: "Fill in the fields from the input.",
  MUTATE: "Revise the value, changing only what must change.",
  GENERATE: "Write the text.",
  DELEGATE: "Do the subtask with the tools listed, and return the result.",
};

export function addNode(doc, opcode, position) {
  const op = canonicalOpcode(opcode);
  const id = uniqueId(doc, op === "RETURN" ? "done" : op.toLowerCase());
  const node = { id, type: op };
  if (OPCODES[op] && OPCODES[op].fields.includes("reads")) node.reads = [];
  if (OPCODES[op] && OPCODES[op].fields.includes("writes")) node.writes = [];
  if (DEFAULT_DOC[op]) node.doc = DEFAULT_DOC[op];
  if (op === "ACT") node.surface = "artifact";
  if (op === "PARALLEL") node.concurrency = { isolation: "private_write" };
  if (op === "DELEGATE") node.autonomy = { tools: [] };
  const next = { ...doc, nodes: [...doc.nodes, node] };
  if (position) next.studio = { ...doc.studio, layout: { ...doc.studio.layout, [id]: position } };
  return { doc: next, id };
}

export function updateNode(doc, id, patch) {
  return { ...doc, nodes: doc.nodes.map((n) => (n.id === id ? dropUndefined({ ...n, ...patch }) : n)) };
}

function dropUndefined(o) {
  const out = {};
  for (const [k, v] of Object.entries(o)) if (v !== undefined) out[k] = v;
  return out;
}

// Rename an instruction and every reference to it: edges, produced_by, tool
// `serves`, knowledge `resident_on`, the layout.
export function renameNode(doc, oldId, wanted) {
  const newId = slug(wanted);
  if (!newId || newId === oldId) return { doc, id: oldId };
  if (doc.nodes.some((n) => n.id === newId)) return { doc, id: oldId, error: `an instruction named '${newId}' already exists` };
  const swap = (x) => (x === oldId ? newId : x);
  const carries = {};
  for (const [k, c] of Object.entries(doc.walker.carries)) carries[k] = c.produced_by === oldId ? { ...c, produced_by: newId } : c;
  const tools = {};
  for (const [k, t] of Object.entries(doc.tools)) tools[k] = Array.isArray(t.serves) ? { ...t, serves: t.serves.map(swap) } : t;
  const next = {
    ...doc,
    nodes: doc.nodes.map((n) => (n.id === oldId ? { ...n, id: newId } : n)),
    edges: doc.edges.map((e) => ({ ...e, from: swap(e.from), to: swap(e.to) })),
    walker: { ...doc.walker, carries },
    tools,
  };
  if (doc.knowledge) {
    const kn = {};
    for (const [k, v] of Object.entries(doc.knowledge)) kn[k] = Array.isArray(v.resident_on) ? { ...v, resident_on: v.resident_on.map(swap) } : v;
    next.knowledge = kn;
  }
  const layout = { ...doc.studio.layout };
  if (layout[oldId]) { layout[newId] = layout[oldId]; delete layout[oldId]; }
  next.studio = { ...doc.studio, layout };
  return { doc: next, id: newId };
}

export function removeNodes(doc, ids) {
  const gone = new Set(ids);
  const layout = { ...doc.studio.layout };
  for (const id of ids) delete layout[id];
  return {
    ...doc,
    nodes: doc.nodes.filter((n) => !gone.has(n.id)),
    edges: doc.edges.filter((e) => !gone.has(e.from) && !gone.has(e.to)),
    studio: { ...doc.studio, layout },
  };
}

export function moveNode(doc, id, position) {
  return { ...doc, studio: { ...doc.studio, layout: { ...doc.studio.layout, [id]: { x: position.x, y: position.y } } } };
}

export function addEdge(doc, from, to) {
  if (!from || !to || from === to && classOf(nodeById(doc, from)?.type) !== "control") return doc;
  if (doc.edges.some((e) => e.from === from && e.to === to)) return doc;
  return { ...doc, edges: [...doc.edges, { from, to, modality: "mandatory" }] };
}

export function updateEdge(doc, index, patch) {
  return { ...doc, edges: doc.edges.map((e, i) => (i === index ? dropUndefined({ ...e, ...patch }) : e)) };
}

export function removeEdges(doc, indexes) {
  const gone = new Set(indexes);
  return { ...doc, edges: doc.edges.filter((_, i) => !gone.has(i)) };
}

export function nodeById(doc, id) {
  return doc.nodes.find((n) => n.id === id);
}

// A section entry (carries, types, tools, knowledge): set, rename, remove.
export function setEntry(doc, section, key, value) {
  if (section === "carries") return { ...doc, walker: { ...doc.walker, carries: { ...doc.walker.carries, [key]: value } } };
  return { ...doc, [section]: { ...(doc[section] || {}), [key]: value } };
}

export function removeEntry(doc, section, key) {
  const src = section === "carries" ? doc.walker.carries : (doc[section] || {});
  const out = { ...src };
  delete out[key];
  if (section === "carries") return { ...doc, walker: { ...doc.walker, carries: out } };
  return { ...doc, [section]: out };
}

// Renaming a carry rewrites every reads/writes that names it; a tool rename
// rewrites every `tool:` binding. Order of entries is kept.
export function renameEntry(doc, section, oldKey, wanted) {
  const newKey = slug(wanted);
  const src = section === "carries" ? doc.walker.carries : (doc[section] || {});
  if (!newKey || newKey === oldKey || newKey in src) return doc;
  const out = {};
  for (const [k, v] of Object.entries(src)) out[k === oldKey ? newKey : k] = v;
  let next = section === "carries" ? { ...doc, walker: { ...doc.walker, carries: out } } : { ...doc, [section]: out };
  const swap = (x) => (x === oldKey ? newKey : x);
  if (section === "carries") {
    next = { ...next, nodes: next.nodes.map((n) => ({ ...n, ...(n.reads ? { reads: n.reads.map(swap) } : {}), ...(n.writes ? { writes: n.writes.map(swap) } : {}) })) };
  } else if (section === "tools") {
    next = { ...next, nodes: next.nodes.map((n) => (n.tool === oldKey ? { ...n, tool: newKey } : n)) };
  } else if (section === "types") {
    next = { ...next, nodes: next.nodes.map((n) => (n.output === oldKey ? { ...n, output: newKey } : n)) };
  }
  return next;
}

// Declare any carry an instruction writes but nobody declared, owned by its first
// writer, and point a stale produced_by at the instruction that writes it now.
export function syncCarries(doc) {
  const carries = { ...doc.walker.carries };
  let changed = false;
  for (const n of doc.nodes) {
    for (const w of n.writes || []) {
      if (!w) continue;
      if (!carries[w]) { carries[w] = { type: "str", produced_by: n.id }; changed = true; }
      else if (carries[w].role !== "input" && !doc.nodes.some((m) => m.id === carries[w].produced_by)) {
        carries[w] = { ...carries[w], produced_by: n.id }; changed = true;
      }
    }
  }
  return changed ? { ...doc, walker: { ...doc.walker, carries } } : doc;
}

// ---------------------------------------------------------------- canvas

export const NODE_W = 230;
export const NODE_H = 76;

// Top-to-bottom layered layout; every node gets a position.
export function autoLayout(doc) {
  const g = new dagre.graphlib.Graph();
  g.setGraph({ rankdir: "TB", nodesep: 50, ranksep: 70, marginx: 20, marginy: 20 });
  g.setDefaultEdgeLabel(() => ({}));
  for (const n of doc.nodes) g.setNode(n.id, { width: NODE_W, height: NODE_H });
  for (const e of doc.edges) if (g.hasNode(e.from) && g.hasNode(e.to)) g.setEdge(e.from, e.to);
  dagre.layout(g);
  const layout = {};
  for (const n of doc.nodes) {
    const p = g.node(n.id);
    layout[n.id] = { x: Math.round(p.x - NODE_W / 2), y: Math.round(p.y - NODE_H / 2) };
  }
  return { ...doc, studio: { ...doc.studio, layout } };
}

export function needsLayout(doc) {
  return doc.nodes.some((n) => !doc.studio.layout[n.id]);
}

// Document -> React Flow nodes and edges. `trace` is the run's visited node ids,
// `issues` the lint/gate findings keyed by node id.
export function toFlow(doc, { selected = null, selectedEdge = -1, trace = [], issues = {} } = {}) {
  const visited = new Set(trace);
  const current = trace.length ? trace[trace.length - 1] : null;
  const entry = doc.nodes.length ? doc.nodes[0].id : null;
  const nodes = doc.nodes.map((n) => ({
    id: n.id,
    type: "op",
    position: doc.studio.layout[n.id] || { x: 0, y: 0 },
    selected: n.id === selected,
    data: {
      id: n.id,
      op: n.type,
      cls: classOf(n.type),
      color: colorOf(n.type),
      reads: n.reads || [],
      writes: n.writes || [],
      tool: n.tool || "",
      entry: n.id === entry,
      visited: visited.has(n.id),
      current: n.id === current,
      issue: issues[n.id] || "",
    },
  }));
  const edges = doc.edges.map((e, i) => {
    const guarded = e.guard !== undefined && !isSentinelGuard(e.guard);
    return {
      id: `e${i}`,
      source: e.from,
      target: e.to,
      label: guarded ? String(e.guard) : undefined,
      selected: i === selectedEdge,
      animated: visited.has(e.from) && visited.has(e.to),
      className: (e.modality || "mandatory") + (guarded ? " guarded" : ""),
      data: { index: i },
    };
  });
  return { nodes, edges };
}

// ---------------------------------------------------------------- lint

// The spec's well-formedness and executability checks (§9.2 W1-W15, §9.3 X1-X3)
// that need no lowering. Each finding: {severity: error|warn, code, message, node?, edge?}.
export function lint(doc) {
  const out = [];
  const add = (severity, code, message, where = {}) => out.push({ severity, code, message, ...where });
  const ids = doc.nodes.map((n) => n.id);
  const idSet = new Set(ids);
  const carries = doc.walker.carries || {};
  const knowledge = doc.knowledge || {};
  const tools = doc.tools || {};

  if (!doc.name) add("error", "NAME", "the agent needs a name");
  if (!doc.nodes.length) add("warn", "EMPTY", "drag an instruction from the palette to start");

  const seen = new Set();
  for (const n of doc.nodes) {
    if (!n.id) add("error", "W1", "an instruction has no id", { node: n.id });
    else if (seen.has(n.id)) add("error", "W1", `two instructions are named '${n.id}'`, { node: n.id });
    seen.add(n.id);
    if (!OPCODES[n.type]) add("error", "W2", `'${n.type}' is not an opcode`, { node: n.id });
  }

  doc.edges.forEach((e, i) => {
    if (!idSet.has(e.from)) add("error", "W4", `an edge starts at '${e.from}', which does not exist`, { edge: i });
    if (!idSet.has(e.to)) add("error", "W4", `an edge ends at '${e.to}', which does not exist`, { edge: i });
  });
  if (doc.nodes.length > 1 && !doc.edges.length) add("error", "W5", "no edges: the run would stop after the first instruction");

  const returns = doc.nodes.filter((n) => n.type === "RETURN");
  if (doc.nodes.length && returns.length === 0) add("error", "W6", "add a RETURN: every agent ends in exactly one");
  if (returns.length > 1) for (const r of returns.slice(1)) add("error", "W6", "only one RETURN is allowed", { node: r.id });

  // reachability from the entry (nodes[0])
  if (doc.nodes.length) {
    const adj = {};
    for (const e of doc.edges) (adj[e.from] = adj[e.from] || []).push(e.to);
    const reached = new Set([ids[0]]);
    const stack = [ids[0]];
    while (stack.length) for (const t of adj[stack.pop()] || []) if (!reached.has(t)) { reached.add(t); stack.push(t); }
    for (const n of doc.nodes) if (!reached.has(n.id)) add("error", "W7", "unreachable from the entry instruction", { node: n.id });
  }

  const fieldNames = new Set();
  for (const t of Object.values(doc.types || {})) if (t && t.kind === "object") for (const f of Object.keys(t.fields || {})) fieldNames.add(f);
  for (const n of doc.nodes) {
    for (const r of n.reads || []) {
      if (!(r in carries) && !(r in knowledge) && !fieldNames.has(r) && r !== "task") {
        add("error", "W8", `reads '${r}', which is not a carry or knowledge`, { node: n.id });
      } else if (r in carries && carries[r].role !== "input" && !doc.nodes.some((m) => (m.writes || []).includes(r))) {
        add("error", "W8", `reads '${r}', but nothing writes it`, { node: n.id });
      }
    }
    for (const w of n.writes || []) if (!(w in carries)) add("error", "W9", `writes '${w}', which is not a declared carry`, { node: n.id });
  }

  for (const [k, c] of Object.entries(carries)) {
    if (!c || (c.role !== "input" && !c.produced_by)) add("warn", "W10", `carry '${k}' has no producer and is not an input`);
    else if (c.produced_by && !idSet.has(c.produced_by)) add("error", "W10", `carry '${k}' names producer '${c.produced_by}', which does not exist`);
    if (BARE_PARAM_NAMES.includes(k)) add("error", "W13", `carry '${k}' has a bare parameter name; qualify it (e.g. 'out_${k}')`);
    if (c && !c.type) add("warn", "TYPE", `carry '${k}' has no type`);
  }

  for (const [k, t] of Object.entries(tools)) {
    const bound = doc.nodes.some((n) => n.tool === k || n.id === k) || (Array.isArray(t.serves) && t.serves.length);
    if (!bound) add("warn", "W11", `tool '${k}' is not bound to any instruction`);
    for (const s of t.serves || []) if (!idSet.has(s)) add("error", "W11", `tool '${k}' serves '${s}', which does not exist`);
    if (!t.sig) add("error", "TOOL", `tool '${k}' needs a sig, e.g. "(text) -> str"`);
    if (!t.body && !t.command && !BUILTIN_TOOLS.includes(k)) add("warn", "X1", `tool '${k}' has no body or command, so the compiler will author one`);
  }

  for (const [k, t] of Object.entries(doc.types || {})) {
    if (t.kind === "enum" && !(t.members || []).length) add("error", "W14", `enum '${k}' has no members`);
    if (t.kind === "object" && !Object.keys(t.fields || {}).length) add("error", "W14", `object '${k}' has no fields`);
  }

  const outEdges = (id) => doc.edges.filter((e) => e.from === id);
  for (const n of doc.nodes) {
    const cls = classOf(n.type);
    if ((cls === "semantic" || cls === "delegated") && !String(n.doc || "").trim()) add("error", "DOC", "a model step needs a doc: it is the prompt", { node: n.id });
    if (n.type === "SELECT" && n.output && doc.types[n.output] && doc.types[n.output].kind !== "enum") add("warn", "SELECT", `SELECT returns an enum; '${n.output}' is an object`, { node: n.id });
    if (n.type === "EXTRACT" && n.output && doc.types[n.output] && doc.types[n.output].kind !== "object") add("warn", "EXTRACT", `EXTRACT returns an object; '${n.output}' is an enum`, { node: n.id });
    if (n.type === "DELEGATE" && !((n.autonomy || {}).tools || []).length) add("warn", "DELEGATE", "a DELEGATE with no tools is a semantic step in disguise", { node: n.id });
    if (n.type === "OBSERVE" && !hasTool(doc, n)) add("error", "X1", "an OBSERVE needs a tool", { node: n.id });
    if (n.type === "COMPUTE" && !hasTool(doc, n) && !n.body) add("error", "X1", "a COMPUTE needs a tool or an inline body", { node: n.id });
    if (n.type === "CALL" && !n.procedure) add("error", "W15", "a CALL needs a procedure", { node: n.id });
    if (n.type === "PARALLEL" && !(n.concurrency || {}).isolation) add("warn", "X3", "no isolation mode: the compiler assumes shared_read", { node: n.id });
    if (n.type === "RETURN" && outEdges(n.id).length) add("warn", "RETURN", "RETURN halts the run; its outgoing edges never fire", { node: n.id });
    if (n.type === "BRANCH") {
      const outs = outEdges(n.id);
      const guarded = outs.filter((e) => e.guard !== undefined && !isSentinelGuard(e.guard));
      const dflt = outs.filter((e) => e.guard === undefined || isSentinelGuard(e.guard));
      if (guarded.length > 1 && !dflt.length) add("warn", "BRANCH", "no default edge: the run faults if no guard holds (add guard 'else' unless the guards cover every case)", { node: n.id });
    }
    if (n.type === "LOOP") {
      const back = outEdges(n.id).filter((e) => e.guard !== undefined && !isSentinelGuard(e.guard));
      if (!back.length) add("warn", "X2", "a LOOP needs a guarded back edge (the verdict and cap live in its guard)", { node: n.id });
    }
    if (cls !== "control" && cls !== "termination" && outEdges(n.id).length > 1) {
      add("warn", "FANOUT", `only a control instruction branches; ${n.type} takes its first edge`, { node: n.id });
    }
  }
  return out;
}

function hasTool(doc, n) {
  if (n.tool && (doc.tools[n.tool] || BUILTIN_TOOLS.includes(n.tool))) return true;
  if (doc.tools[n.id]) return true;
  return Object.values(doc.tools).some((t) => Array.isArray(t.serves) && t.serves.includes(n.id));
}

// Findings -> the worst message per node, for the node badges.
export function issuesByNode(findings) {
  const out = {};
  for (const f of findings) {
    if (!f.node) continue;
    if (!out[f.node] || (f.severity === "error" && !out[f.node].startsWith("error"))) out[f.node] = `${f.severity}: ${f.message}`;
  }
  return out;
}

// sigil's gate prints "  - <finding>" lines and error[...] blocks; pin each to the
// node it names when it names one.
export function gateFindings(doc, ok, text) {
  if (ok) return [];
  const ids = doc.nodes.map((n) => n.id).sort((a, b) => b.length - a.length);
  const lines = String(text || "").split("\n").map((l) => l.trim()).filter(Boolean);
  // Itemized findings when the gate lists them; else its error lines (a COMPILE failure).
  const listed = lines.filter((l) => l.startsWith("- "));
  const items = (listed.length ? listed : lines.filter((l) => /error\[E\d+\]|failed|FAILED/.test(l))).slice(0, 40);
  return (items.length ? items : [String(text || "gate failed").slice(0, 400)]).map((l) => {
    const msg = l.replace(/^- /, "");
    let node = ids.find((id) => new RegExp(`\\b${id}\\b`).test(msg));
    if (!node) {
      // The gate names tools and carries more often than instructions: a tool
      // pins to the instruction it serves, a carry to the instruction that reads it
      // with that tool, else to its producer.
      const tool = (msg.match(/tool '([^']+)'/) || [])[1];
      const carry = (msg.match(/carry '([^']+)'/) || [])[1];
      const servedBy = (t) => doc.nodes.find((n) => n.tool === t || n.id === t ||
        ((doc.tools[t] || {}).serves || []).includes(n.id));
      if (tool) node = (servedBy(tool) || {}).id;
      if (!node && carry) node = ((doc.walker.carries[carry] || {}).produced_by) || undefined;
    }
    return { severity: "error", code: "GATE", message: msg, ...(node ? { node } : {}) };
  });
}

// ---------------------------------------------------------------- canvas events

// React Flow node changes -> {doc, selected, changed}. `selected` is the id now
// selected, "" when the selection was cleared, undefined when untouched.
export function nodeChanges(doc, changes) {
  let next = doc;
  let selected;
  for (const c of changes || []) {
    if (c.type === "position" && c.position) next = moveNode(next, c.id, c.position);
    else if (c.type === "select") selected = c.selected ? c.id : (selected === undefined ? "" : selected);
    else if (c.type === "remove") next = removeNodes(next, [c.id]);
  }
  return { doc: next, selected, changed: next !== doc };
}

// React Flow edge changes -> {doc, selectedEdge, changed}; edge ids are `e<index>`.
export function edgeChanges(doc, changes) {
  let selectedEdge;
  const gone = [];
  for (const c of changes || []) {
    const i = Number(String(c.id).slice(1));
    if (c.type === "select") selectedEdge = c.selected ? i : (selectedEdge === undefined ? -1 : selectedEdge);
    else if (c.type === "remove") gone.push(i);
  }
  const next = gone.length ? removeEdges(doc, gone) : doc;
  return { doc: next, selectedEdge, changed: next !== doc };
}

// Where a palette click puts a new node: under the lowest one.
export function nextPosition(doc) {
  const ps = Object.values(doc.studio.layout);
  if (!ps.length) return { x: 80, y: 40 };
  const low = ps.reduce((a, b) => (b.y > a.y ? b : a));
  return { x: low.x, y: low.y + NODE_H + 60 };
}

// The names a picker offers.
export function options(doc) {
  return {
    carries: Object.keys(doc.walker.carries || {}),
    knowledge: Object.keys(doc.knowledge || {}),
    tools: [...Object.keys(doc.tools || {}), ...BUILTIN_TOOLS.filter((t) => !(t in (doc.tools || {})))],
    types: [...Object.keys(doc.types || {}), ...PRIMITIVE_TYPES],
    nodes: doc.nodes.map((n) => n.id),
  };
}

// A new tool bound to `nodeId`, with a body that runs as written.
export function newTool(doc, nodeId) {
  const n = nodeById(doc, nodeId) || { reads: [], type: "COMPUTE" };
  const base = slug(nodeId + "_tool");
  let name = base;
  for (let i = 2; name in (doc.tools || {}); i++) name = `${base}_${i}`;
  const params = (n.reads || []).filter(Boolean).map(slug);
  const surface = n.type === "OBSERVE" ? "OBSERVE" : n.type === "ACT" && n.surface === "artifact" ? "ACT·artifact" : "ACT";
  const tool = {
    sig: `(${params.join(", ")}) -> str`,
    surface,
    doc: "",
    body: `def ${name}(${params.join(", ")}):\n    return ""\n`,
  };
  const withTool = { ...doc, tools: { ...(doc.tools || {}), [name]: tool } };
  return { doc: updateNode(withTool, nodeId, { tool: name }), name };
}

export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
export const listAdd = (xs, x) => (x && !(xs || []).includes(x) ? [...(xs || []), x] : xs || []);
export const listDrop = (xs, x) => (xs || []).filter((y) => y !== x);
export const csv = (s) => String(s || "").split(",").map((x) => x.trim()).filter(Boolean);
