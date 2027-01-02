// bun test studio/agir.test.js
import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import * as A from "./agir.js";

const fixture = (f) => readFileSync(new URL(`../../examples/${f}`, import.meta.url), "utf8");
const PLANS = fixture("writing-plans/writing-plans.agir");
const CSV = fixture("csv-clean/csv-clean.agir");

describe("parse", () => {
  test("the spec's conforming program reads as written", () => {
    const d = A.parseAgir(PLANS);
    expect(d.error).toBeUndefined();
    expect(d.name).toBe("writing_plans");
    expect(d.nodes.map((n) => n.id)).toEqual(["draft_header", "write_tasks", "assemble", "verify", "save", "done"]);
    expect(d.nodes[4]).toMatchObject({ type: "ACT", tool: "save_plan" });
    expect(Object.keys(d.walker.carries)).toContain("plan_ok");
    expect(d.tools.save_plan.body).toContain("os.makedirs(d, exist_ok=True)");
    expect(d.knowledge.task_format.resident_on).toEqual(["write_tasks"]);
  });

  test("a real compiled skill reads, with every section kept", () => {
    const d = A.parseAgir(CSV);
    expect(d.error).toBeUndefined();
    expect(d.nodes.length).toBe(16);
    expect(d.concurrency).toBeDefined();
    expect(d.standalone).toBe(true);
  });

  test("legacy mnemonics and section spellings canonicalize as sigil's reader does", () => {
    const d = A.parseAgir([
      "```yaml", "name: legacy", "walker:", "  name: L", "  carries:", "    - task: {type: str, role: input}",
      "tools:", "  - name: up", "    sig: \"(s) -> str\"",
      "nodes:", "  - {id: a, type: GEN-RAW, reads: task, writes: [x]}", "  - {id: b, type: ACT·artifact}",
      "  - {id: c, type: TERMINAL}", "edges: [{from: a, to: b}, {from: b, to: c}]", "```",
    ].join("\n"));
    expect(d.error).toBeUndefined();
    expect(d.name).toBe("legacy");
    expect(d.nodes.map((n) => n.type)).toEqual(["GENERATE", "ACT", "RETURN"]);
    expect(d.nodes[0].reads).toEqual(["task"]);
    expect(d.nodes[1].surface).toBe("artifact");
    expect(d.walker.carries.task.role).toBe("input");
    expect(d.tools.up.sig).toBe("(s) -> str");
  });

  test("text that is not YAML comes back with an error, not a throw", () => {
    const d = A.parseAgir("nodes: [unclosed");
    expect(d.error).toBeTruthy();
    expect(d.nodes).toEqual([]);
  });
});

describe("serialize", () => {
  for (const [name, text] of [["writing_plans", PLANS], ["csv-clean", CSV]]) {
    test(`${name}: serialize then parse is lossless`, () => {
      const d = A.autoLayout(A.parseAgir(text));
      const again = A.parseAgir(A.serializeAgir(d));
      expect(again.error).toBeUndefined();
      for (const k of ["name", "description", "nodes", "edges", "tools", "types", "studio"]) expect(again[k]).toEqual(d[k]);
      expect(again.walker).toEqual(d.walker);
      expect(again.knowledge).toEqual(d.knowledge);
    });
  }

  test("frontmatter first, sections in spec order, tool bodies as block scalars", () => {
    const out = A.serializeAgir(A.parseAgir(PLANS));
    expect(out.startsWith("---\nname: writing_plans\n")).toBe(true);
    const order = ["agir_version:", "types:", "knowledge:", "tools:", "walker:", "nodes:", "edges:"].map((k) => out.indexOf("\n" + k));
    expect(order.every((x) => x > 0)).toBe(true);
    expect([...order].sort((a, b) => a - b)).toEqual(order);
    expect(out).toContain("body: |");
    expect(out).toMatch(/- \{ from: draft_header, to: write_tasks, modality: mandatory \}/);
  });

  test("an empty document serializes and reads back", () => {
    const d = A.parseAgir(A.serializeAgir(A.emptyDoc("my agent")));
    expect(d.error).toBeUndefined();
    expect(d.walker.carries.task.role).toBe("input");
  });
});

describe("edits", () => {
  test("renaming an instruction carries every reference with it", () => {
    let d = A.autoLayout(A.parseAgir(PLANS));
    const r = A.renameNode(d, "save", "Save Plan!");
    expect(r.id).toBe("save_plan");
    d = r.doc;
    expect(d.edges.some((e) => e.to === "save_plan" && e.from === "verify")).toBe(true);
    expect(d.walker.carries.plan_file.produced_by).toBe("save_plan");
    expect(d.studio.layout.save_plan).toBeDefined();
    expect(d.studio.layout.save).toBeUndefined();
  });

  test("a rename to a taken id is refused", () => {
    const r = A.renameNode(A.parseAgir(PLANS), "save", "verify");
    expect(r.error).toBeTruthy();
    expect(r.id).toBe("save");
  });

  test("a reserved word is never an id", () => {
    expect(A.slug("visit")).toBe("visit_");
    expect(A.slug("3 steps")).toBe("_3_steps");
  });

  test("renaming a carry rewrites reads and writes", () => {
    const d = A.renameEntry(A.parseAgir(PLANS), "carries", "plan_md", "plan_text");
    expect(d.walker.carries.plan_text).toBeDefined();
    expect(A.nodeById(d, "verify").reads).toEqual(["plan_text"]);
    expect(A.nodeById(d, "assemble").writes).toEqual(["plan_text"]);
  });

  test("removing an instruction removes its edges and layout", () => {
    const d = A.removeNodes(A.autoLayout(A.parseAgir(PLANS)), ["verify"]);
    expect(d.edges.some((e) => e.from === "verify" || e.to === "verify")).toBe(false);
    expect(d.studio.layout.verify).toBeUndefined();
  });

  test("addNode gives each opcode its required companions and a unique id", () => {
    let d = A.emptyDoc();
    let r = A.addNode(d, "PARALLEL", { x: 1, y: 2 });
    expect(A.nodeById(r.doc, r.id).concurrency.isolation).toBe("private_write");
    r = A.addNode(r.doc, "PARALLEL");
    expect(r.id).toBe("parallel_2");
    expect(A.addNode(d, "RETURN").id).toBe("done");
  });

  test("edges: no duplicates, and no self-loop outside control", () => {
    let d = A.parseAgir(PLANS);
    const n = d.edges.length;
    d = A.addEdge(d, "draft_header", "write_tasks");
    expect(d.edges.length).toBe(n);
    expect(A.addEdge(d, "verify", "verify").edges.length).toBe(n);
  });

  test("syncCarries declares what an instruction writes", () => {
    let { doc, id } = A.addNode(A.emptyDoc(), "GENERATE");
    doc = A.updateNode(doc, id, { reads: ["task"], writes: ["summary"] });
    doc = A.syncCarries(doc);
    expect(doc.walker.carries.summary).toEqual({ type: "str", produced_by: id });
  });
});

describe("canvas", () => {
  test("autoLayout places every node top to bottom", () => {
    const d = A.autoLayout(A.parseAgir(PLANS));
    expect(A.needsLayout(d)).toBe(false);
    expect(d.studio.layout.done.y).toBeGreaterThan(d.studio.layout.draft_header.y);
  });

  test("toFlow marks the trace and labels guarded edges", () => {
    let d = A.parseAgir(PLANS);
    d = A.updateEdge(d, 3, { guard: "plan_ok" });
    const f = A.toFlow(d, { trace: ["draft_header", "write_tasks"] });
    expect(f.nodes[0].data).toMatchObject({ entry: true, visited: true, current: false });
    expect(f.nodes[1].data.current).toBe(true);
    expect(f.edges[3].label).toBe("plan_ok");
    expect(f.edges[0].animated).toBe(true);
    expect(f.nodes[0].data.color).toBe(A.CLASSES.semantic.color);
  });
});

describe("lint", () => {
  test("the spec's conforming program has no errors", () => {
    const errs = A.lint(A.parseAgir(PLANS)).filter((f) => f.severity === "error");
    expect(errs).toEqual([]);
  });

  test("a real compiled skill has no errors", () => {
    const errs = A.lint(A.parseAgir(CSV)).filter((f) => f.severity === "error");
    expect(errs).toEqual([]);
  });

  test("catches the well-formedness errors", () => {
    let d = A.parseAgir(PLANS);
    d = A.removeEdges(d, [4]);                                   // save -> done gone: done unreachable
    d = A.updateNode(d, "verify", { reads: ["nope"] });           // dangling read
    d = A.setEntry(d, "carries", "path", { type: "str", role: "input" }); // bare param name
    d = A.updateNode(d, "draft_header", { doc: "" });             // SU without doc
    const codes = A.lint(d).map((f) => f.code);
    for (const c of ["W7", "W8", "W13", "DOC"]) expect(codes).toContain(c);
  });

  test("a multi-way BRANCH without a default edge is flagged", () => {
    let d = A.emptyDoc();
    for (const op of ["BRANCH", "GENERATE", "GENERATE", "RETURN"]) d = A.addNode(d, op).doc;
    d = A.addEdge(A.addEdge(d, "branch", "generate"), "branch", "generate_2");
    d = A.updateEdge(d, 0, { guard: "x == 1" });
    d = A.updateEdge(d, 1, { guard: "x == 2" });
    expect(A.lint(d).find((f) => f.code === "BRANCH").severity).toBe("warn");
    d = A.updateEdge(d, 1, { guard: "else" });
    expect(A.lint(d).some((f) => f.code === "BRANCH")).toBe(false);
  });

  test("gate output is pinned to the node it names", () => {
    const d = A.parseAgir(PLANS);
    const f = A.gateFindings(d, false, "gate: FAILED  (COMPILE ok, G4 found 1 issue(s))\n  - carry plan_ok read by save is bool");
    expect(f.some((x) => x.node === "save")).toBe(true);
  });

  test("a gate finding that names a tool pins to the instruction it serves", () => {
    const d = A.parseAgir(PLANS);
    const real = "gate: FAILED  (COMPILE ok, G4 found 1 issue(s))\n  - G4: carry 'header_md' is untyped ('any') but tool 'assemble_plan' requires 'str'";
    expect(A.gateFindings(d, false, real)[0].node).toBe("assemble");
  });
});

describe("canvas events", () => {
  test("a drag moves the node, a click selects it, delete removes it", () => {
    const d = A.autoLayout(A.parseAgir(PLANS));
    let r = A.nodeChanges(d, [{ type: "position", id: "verify", position: { x: 5, y: 6 } }]);
    expect(r.changed).toBe(true);
    expect(r.doc.studio.layout.verify).toEqual({ x: 5, y: 6 });
    r = A.nodeChanges(d, [{ type: "select", id: "save", selected: true }]);
    expect(r).toMatchObject({ selected: "save", changed: false });
    r = A.nodeChanges(d, [{ type: "remove", id: "save" }]);
    expect(A.nodeById(r.doc, "save")).toBeUndefined();
  });

  test("edge changes select and remove by index", () => {
    const d = A.parseAgir(PLANS);
    expect(A.edgeChanges(d, [{ type: "select", id: "e2", selected: true }]).selectedEdge).toBe(2);
    expect(A.edgeChanges(d, [{ type: "remove", id: "e0" }]).doc.edges.length).toBe(d.edges.length - 1);
  });

  test("newTool binds a runnable tool named after the step", () => {
    let d = A.parseAgir(PLANS);
    const r = A.newTool(d, "verify");
    expect(A.nodeById(r.doc, "verify").tool).toBe("verify_tool");
    expect(r.doc.tools.verify_tool).toMatchObject({ sig: "(plan_md) -> str", surface: "OBSERVE" });
  });
});
