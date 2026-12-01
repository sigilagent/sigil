// bun test studio/ui.test.js
import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import * as A from "./agir.js";
import * as U from "./ui.js";

const PLANS = A.autoLayout(A.parseAgir(readFileSync(new URL("../../examples/writing-plans/writing-plans.agir", import.meta.url), "utf8")));

describe("history", () => {
  test("undo and redo walk the edits", () => {
    let h = U.history(PLANS);
    const d1 = A.removeNodes(PLANS, ["verify"]);
    h = U.commit(h, d1);
    expect(U.canUndo(h)).toBe(true);
    h = U.undo(h);
    expect(h.present).toBe(PLANS);
    h = U.redo(h);
    expect(h.present).toBe(d1);
    expect(U.canRedo(h)).toBe(false);
  });

  test("edits under one key coalesce into one step", () => {
    let h = U.history(PLANS);
    h = U.commit(h, A.updateNode(PLANS, "save", { doc: "a" }), "doc:save");
    h = U.commit(h, A.updateNode(h.present, "save", { doc: "ab" }), "doc:save");
    expect(h.past.length).toBe(1);
    expect(U.undo(h).present).toBe(PLANS);
  });

  test("a new edit clears redo", () => {
    let h = U.commit(U.history(PLANS), A.removeNodes(PLANS, ["verify"]));
    h = U.undo(h);
    h = U.commit(h, A.removeNodes(PLANS, ["save"]));
    expect(U.canRedo(h)).toBe(false);
  });
});

describe("structural edits", () => {
  test("addConnected wires the new step under its source", () => {
    const r = U.addConnected(PLANS, "OBSERVE", "verify");
    expect(r.doc.edges.some((e) => e.from === "verify" && e.to === r.id)).toBe(true);
    expect(r.doc.studio.layout[r.id].y).toBeGreaterThan(PLANS.studio.layout.verify.y);
  });

  test("insertOnEdge splits an edge and keeps its guard on the decision side", () => {
    let d = A.updateEdge(PLANS, 3, { guard: "plan_ok" });
    const e = d.edges[3];
    const r = U.insertOnEdge(d, 3, "COMPUTE");
    expect(r.doc.edges.some((x) => x.from === e.from && x.to === e.to)).toBe(false);
    expect(r.doc.edges.find((x) => x.from === e.from && x.to === r.id).guard).toBe("plan_ok");
    expect(r.doc.edges.some((x) => x.from === r.id && x.to === e.to)).toBe(true);
  });

  test("a duplicate writes nothing, so it never double-produces a carry", () => {
    const r = U.duplicateNode(PLANS, "assemble");
    expect(A.nodeById(r.doc, r.id).writes).toEqual([]);
    expect(A.nodeById(r.doc, r.id).reads).toEqual(A.nodeById(PLANS, "assemble").reads);
    expect(A.lint(r.doc).filter((f) => f.severity === "error" && /twice|produc/.test(f.message))).toEqual([]);
  });

  test("makeEntry moves the step to the front", () => {
    expect(U.makeEntry(PLANS, "verify").nodes[0].id).toBe("verify");
  });
});

describe("palette", () => {
  test("typing finds an opcode by name or by what it does", () => {
    expect(U.paletteItems("sel")[0].id).toBe("SELECT");
    expect(U.paletteItems("fan out")[0].id).toBe("PARALLEL");
    expect(U.paletteItems("valid").some((x) => x.id === "validate")).toBe(true);
  });

  test("add-only lists instructions alone", () => {
    expect(U.paletteItems("", true).every((x) => x.kind === "op")).toBe(true);
  });
});

describe("view", () => {
  test("hovering a carry lights its producer and readers and dims the rest", () => {
    const v = U.view(PLANS, { hoverCarry: "plan_md" });
    const by = Object.fromEntries(v.nodes.map((n) => [n.id, n.data.flow]));
    expect(by.assemble).toBe("writes");
    expect(by.verify).toBe("reads");
    expect(by.draft_header).toBe("dim");
    expect(v.edges.some((e) => e.className.includes("lit"))).toBe(true);
  });
});

describe("keyboard", () => {
  const ev = (key, o = {}) => ({ key, ctrlKey: false, metaKey: false, shiftKey: false, altKey: false, target: { tagName: "DIV" }, ...o });
  test("shortcuts map to actions", () => {
    expect(U.keyAction(ev("z", { ctrlKey: true }))).toBe("undo");
    expect(U.keyAction(ev("Z", { metaKey: true, shiftKey: true }))).toBe("redo");
    expect(U.keyAction(ev("Enter", { ctrlKey: true }))).toBe("validate");
    expect(U.keyAction(ev("/"))).toBe("palette");
    expect(U.keyAction(ev("l"))).toBe("layout");
  });
  test("single keys do nothing while typing in a field", () => {
    expect(U.keyAction(ev("l", { target: { tagName: "INPUT" } }))).toBe("");
    expect(U.keyAction(ev("s", { ctrlKey: true, target: { tagName: "TEXTAREA" } }))).toBe("save");
  });
});

describe("edits from the chat", () => {
  test("placeMissing positions only the new steps, under what leads into them", () => {
    const base = PLANS;
    const added = A.addEdge(A.addEdge({ ...base, nodes: [...base.nodes, { id: "lint", type: "COMPUTE" }, { id: "lint2", type: "COMPUTE" }] }, "verify", "lint"), "lint", "lint2");
    const placed = U.placeMissing(added);
    for (const n of base.nodes) expect(placed.studio.layout[n.id]).toEqual(base.studio.layout[n.id]);
    const v = placed.studio.layout.verify, l = placed.studio.layout.lint, l2 = placed.studio.layout.lint2;
    expect(l.y).toBeGreaterThan(v.y);
    expect(l2.y).toBeGreaterThan(l.y);
    const boxes = Object.values(placed.studio.layout);
    for (const a of boxes) expect(boxes.filter((b) => Math.abs(a.x - b.x) < A.NODE_W && Math.abs(a.y - b.y) < A.NODE_H).length).toBe(1);
    expect(U.placeMissing(base)).toBe(base);
  });

  test("adopt keeps the person's positions and places only what is new", () => {
    const text = A.serializeAgir(PLANS).replace(/\nstudio:[\s\S]*$/, "\n");   // an agent that dropped the studio block
    const after = A.addEdge({ ...A.parseAgir(text), nodes: [...A.parseAgir(text).nodes, { id: "extra", type: "COMPUTE" }] }, "save", "extra");
    const got = U.adopt(PLANS, after);
    for (const n of PLANS.nodes) expect(got.studio.layout[n.id]).toEqual(PLANS.studio.layout[n.id]);
    expect(got.studio.layout.extra.y).toBeGreaterThan(PLANS.studio.layout.save.y);
    const fewer = U.adopt(PLANS, A.removeNodes(PLANS, ["verify"]));
    expect(fewer.studio.layout.verify).toBeUndefined();
  });

  test("changedNodes names added and edited steps, not moved ones", () => {
    const moved = A.moveNode(PLANS, "verify", { x: 999, y: 999 });
    expect(U.changedNodes(PLANS, moved)).toEqual([]);
    const edited = A.updateNode(PLANS, "save", { doc: "new words" });
    expect(U.changedNodes(PLANS, edited)).toEqual(["save"]);
    const grown = A.addNode(PLANS, "COMPUTE", { x: 0, y: 0 });
    expect(U.changedNodes(PLANS, grown.doc)).toEqual([grown.id]);
    const rewired = A.addEdge(PLANS, "draft_header", "done");
    expect(U.changedNodes(PLANS, rewired)).toEqual(["draft_header"]);
  });
});

describe("shared page", () => {
  test("the editor owns keys inside it, not keys typed in the chat", () => {
    globalThis.document = globalThis.document || { body: { b: 1 }, documentElement: { d: 1 } };
    const inEditor = { closest: (sel) => (sel === ".sb" ? {} : null) };
    const inChat = { tagName: "TEXTAREA", closest: () => null };
    expect(U.ownsKey({ target: inEditor })).toBe(true);
    expect(U.ownsKey({ target: inChat })).toBe(false);
    expect(U.ownsKey({ target: document.body })).toBe(true);
    expect(U.ownsKey({ target: null })).toBe(true);
  });
});
