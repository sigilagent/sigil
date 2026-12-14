"""Regression tests for the PARALLEL lowering that the batching work builds on.

Standalone (a non-annex name, named explicitly on the CI line like
lowering_fix_tests.jac): `jac test` loads an annex's module inside a one-level
synthetic package, where the mechanical compiler's `...` imports cannot resolve,
so src/compiler/mechanical/*.test.jac cannot load. This file imports the compiler
from `src/` instead.

  * the fan-out launched siblings with `flow` inline in a comprehension; `flow`
    defers its expression into a pool thread as a closure over the comprehension
    variables, so with more items than pool threads most siblings ran on the LAST
    item (50 items -> 17 distinct worker inputs). Each sibling is now launched by a
    per-node fork function whose parameters are bound per call. The runtime check
    is src/compiler/mechanical/scenarios/fanout_binding.jac.

Batch detection (concurrency.batch_candidates / annotate_batch): which list-driven
PARALLEL fan-outs may batch their per-item worker calls, recorded as `batch:` on
the instruction. The gate-level check (compile_gate + G4 on an IR carrying
`batch:`) is the scenario src/compiler/mechanical/scenarios/batch_field_gate.jac.

Run with `jac test src/batching_tests.jac`.
"""

import os;
import from .compiler.mechanical.compiler { transpile_ir, _batch_budget }
import from .compiler.mechanical.batching { batch_active, BATCH_SEM_RULES }
import from .compiler.mechanical.concurrency { batch_candidates, annotate_batch, extract_concurrency, batch_report }
import from .sigil_agir_yaml { load_agir, dump_agir }

def _repo() -> str {
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)));
}

def _text(rel: str) -> str {
    with open(os.path.join(_repo(), rel), encoding="utf-8") as fh { return fh.read(); }
}

def _fixture(name: str) -> str {
    return _text(os.path.join("bench", "batching", "fixtures", name + ".agir"));
}

# {node id: decision} for an AG-IR text
def _decisions(text: str) -> dict[str, any] {
    out: dict[str, any] = {};
    for c in batch_candidates(load_agir(text)) { out[str(c["node"])] = c["decision"]; }
    return out;
}

# transpile with SIGIL_BATCH set to `flag` ("" = unset), restoring the environment
def _lower(text: str, name: str, flag: str) -> str {
    prev = os.environ.get("SIGIL_BATCH");
    if flag { os.environ["SIGIL_BATCH"] = flag; } elif "SIGIL_BATCH" in os.environ { del os.environ["SIGIL_BATCH"]; }
    try {
        return transpile_ir(text, name);
    } finally {
        if prev is None { if "SIGIL_BATCH" in os.environ { del os.environ["SIGIL_BATCH"]; } }
        else { os.environ["SIGIL_BATCH"] = prev; }
    }
}

glob FALSE_PAR_IR: str = """---
name: false_par
description: A PARALLEL whose two branches pass a carry between them.
---
agir_version: 0.2
standalone: true
shape: pipeline
types: {}
walker:
  name: FalsePar
  carries:
    items: { type: list[str], role: input }
    out:   { type: list[str], produced_by: fan }
    a:     { type: str, produced_by: left }
    b:     { type: str, produced_by: right }
nodes:
  - id: fan
    type: PARALLEL
    reads: [items]
    writes: [out]
    concurrency: { isolation: shared_read }
    doc: "Handle this one item."
  - id: left
    type: GENERATE
    reads: [items]
    writes: [a]
    doc: "Write a."
  - id: right
    type: GENERATE
    reads: [a]
    writes: [b]
    doc: "Write b from a."
  - id: done
    type: RETURN
    reads: [b]
edges:
  - {from: fan, to: left, modality: mandatory}
  - {from: fan, to: right, modality: mandatory}
  - {from: left, to: done, modality: mandatory}
  - {from: right, to: done, modality: mandatory}
""";

glob COLLIDE_IR: str = """---
name: collide
description: Two list fan-outs, one whose id is the other's id plus _batch.
---
agir_version: 0.2
standalone: true
shape: pipeline
types: {}
walker:
  name: Collide
  carries:
    items: { type: list[str], role: input }
    tags:  { type: list[str], produced_by: tag }
    more:  { type: list[str], produced_by: tag_batch }
nodes:
  - id: tag
    type: PARALLEL
    reads: [items]
    writes: [tags]
    concurrency: { isolation: shared_read }
    doc: "Tag this one item."
  - id: tag_batch
    type: PARALLEL
    reads: [tags]
    writes: [more]
    concurrency: { isolation: shared_read }
    doc: "Expand this one tag."
  - id: done
    type: RETURN
    reads: [more]
edges:
  - {from: tag, to: tag_batch, modality: mandatory}
  - {from: tag_batch, to: done, modality: mandatory}
""";

glob LIST_FANOUT_IR: str = """---
name: list_fanout
description: Label every review in a list, one worker call each.
---
agir_version: 0.2
standalone: true
shape: pipeline
types: {}
walker:
  name: ListFanout
  carries:
    reviews: { type: list[str], role: input }
    labels:  { type: list[str], produced_by: label_reviews }
    summary: { type: str, produced_by: summarize }
nodes:
  - id: label_reviews
    type: PARALLEL
    reads: [reviews]
    writes: [labels]
    concurrency: { isolation: shared_read }
    doc: "Label this one review."
  - id: summarize
    type: GENERATE
    reads: [labels]
    writes: [summary]
    doc: "Summarize the labels in one sentence."
  - id: done
    type: RETURN
    reads: [summary]
edges:
  - {from: label_reviews, to: summarize, modality: mandatory}
  - {from: summarize, to: done, modality: mandatory}
""";

# The old inline launch: `flow` inside the comprehension that walks the sub-tasks.
def _inline_flow_lines(src: str) -> list[str] {
    return [ln for ln in src.splitlines() if ("[flow (" in ln) and (" for (" in ln)];
}

test "a list-driven PARALLEL launches every sibling through its own fork function" {
    src = transpile_ir(LIST_FANOUT_IR, "list_fanout");
    assert "        _futs = [_fork_sib_label_reviews(_t, _i) for (_i, _t) in enumerate(_tasks)];" in src, src[-3000:];
    assert "def _fork_sib_label_reviews(t: str, i: int) -> any {" in src;
    assert "    return flow (root spawn ListFanoutLabelReviewsSib(task=t, idx=i));" in src;
    assert _inline_flow_lines(src) == [], _inline_flow_lines(src);
}

test "fixed-branch and degenerate fan-outs are launched through the fork too" {
    spawn_ir = LIST_FANOUT_IR.replace("    concurrency: { isolation: shared_read }",
                                      "    concurrency: { isolation: shared_read, spawn: [\"a\", \"b\", \"c\"] }")
                             .replace("    reads: [reviews]\n    writes: [labels]", "    reads: []\n    writes: [labels]");
    task_ir = LIST_FANOUT_IR.replace("    reads: [reviews]\n    writes: [labels]", "    reads: []\n    writes: [labels]");
    for (ir, tasks) in [(spawn_ir, "_tasks = [\"a\", \"b\", \"c\"];"), (task_ir, "_tasks = [self.task];")] {
        src = transpile_ir(ir, "list_fanout");
        assert tasks in src, src[-3000:];
        assert "_futs = [_fork_sib_label_reviews(_t, _i) for (_i, _t) in enumerate(_tasks)];" in src;
        assert _inline_flow_lines(src) == [], _inline_flow_lines(src);
    }
}

test "two PARALLEL nodes get two fork functions, each launching its own sibling walker" {
    two_ir = LIST_FANOUT_IR.replace("""  - id: summarize
    type: GENERATE
    reads: [labels]
    writes: [summary]
    doc: "Summarize the labels in one sentence.\"""", """  - id: summarize
    type: PARALLEL
    reads: [labels]
    writes: [summary]
    concurrency: { isolation: shared_read }
    doc: "Explain this one label.\"""");
    src = transpile_ir(two_ir, "list_fanout");
    assert "_futs = [_fork_sib_label_reviews(_t, _i) for (_i, _t) in enumerate(_tasks)];" in src;
    assert "_futs = [_fork_sib_summarize(_t, _i) for (_i, _t) in enumerate(_tasks)];" in src;
    assert "    return flow (root spawn ListFanoutLabelReviewsSib(task=t, idx=i));" in src;
    assert "    return flow (root spawn ListFanoutSummarizeSib(task=t, idx=i));" in src;
}

test "the fan-out still continues to its successor and joins into the write carry" {
    src = transpile_ir(LIST_FANOUT_IR, "list_fanout");
    body = src[src.index("_futs = [_fork_sib_label_reviews("):];
    body = body[:body.index("\n    }")];
    # the join and the successor visit come after the launch, in the same ability
    assert "self.labels = list(_as_list_carry([_s.result for _s in _sibs]));" in body, body;
    assert "visit [-->][?:Summarize];" in body, body;
}

# ---------------------------------------------------------------------------
# Batch detection (Step 1)
# ---------------------------------------------------------------------------

test "the positive fixtures are batch candidates, with list carry, worker slot and types" {
    for (fx, nid, carry) in [("review_sentiment", "label_reviews", "reviews"), ("field_extract", "extract_emails", "records")] {
        d = _decisions(_fixture(fx))[nid];
        assert d["eligible"] == True, d;
        assert d["list_carry"] == carry, d;
        assert d["worker"] == nid + "_worker", d;
        assert d["batch_worker"] == nid + "_batch_worker", d;
        assert (d["item_type"], d["element_type"], d["result_type"]) == ("str", "str", "str"), d;
        assert (d["join"], d["k"], d["source"]) == ("list", 4, "analysis"), d;
    }
    assert _decisions(_fixture("review_sentiment"))["label_reviews"]["item_obj"] == "LabelReviewsBatchItem";
    assert _decisions(_fixture("review_sentiment"))["label_reviews"]["result_obj"] == "LabelReviewsBatchResult";
}

test "csv-clean's PARALLEL and both negative fixtures are rejected, each with its reason" {
    csv = _decisions(_text(os.path.join("examples", "csv-clean", "csv-clean.agir")))["spawn_verifications"];
    assert csv["eligible"] == False and csv["reason"].startswith("not_list_source:"), csv;
    assert "task text" in csv["reason"], csv;
    fixed = _decisions(_fixture("neg_fixed_branch"))["gather_views"];
    assert fixed["eligible"] == False and fixed["reason"].startswith("not_list_source:"), fixed;
    assert "concurrency.spawn" in fixed["reason"], fixed;
    tools = _decisions(_fixture("neg_tools"))["define_terms"];
    assert tools["eligible"] == False and tools["reason"].startswith("has_tools:"), tools;
    assert "lookup_glossary" in tools["reason"], tools;
}

test "a PARALLEL that G6_PAR reports as false parallelism is not batched" {
    ir = load_agir(FALSE_PAR_IR);
    rep = extract_concurrency(ir);
    # the refactored false-parallelism check still produces the same issue text
    assert len(rep["issues"]) == 1, rep["issues"];
    assert rep["issues"][0].startswith("G6_PAR: PARALLEL 'fan' branches share moving data — 'a' is written in branch 'left' (node 'left') and read in branch 'right' (node 'right')."), rep["issues"][0];
    d = _decisions(FALSE_PAR_IR)["fan"];
    assert d["eligible"] == False and d["reason"].startswith("g6_par_issue:"), d;
}

test "a write carry with no exact batched join is rejected: unsupported_join" {
    text = _fixture("review_sentiment").replace("labels:       { type: list[str],", "labels:       { type: dict,");
    d = _decisions(text)["label_reviews"];
    assert d["eligible"] == False and d["reason"].startswith("unsupported_join:"), d;
    # text, list and any joins are the accepted ones
    for (ty, join) in [("str", "text"), ("any", "raw"), ("list[str]", "list")] {
        t2 = _fixture("review_sentiment").replace("labels:       { type: list[str],", "labels:       { type: " + ty + ",");
        assert _decisions(t2)["label_reviews"]["join"] == join, ty;
    }
}

test "a batch name another node already uses is rejected: name_collision" {
    dec = _decisions(COLLIDE_IR);
    # tag's batched slot would be tag_batch_worker: tag_batch's per-item worker
    assert dec["tag"]["eligible"] == False and dec["tag"]["reason"].startswith("name_collision:"), dec["tag"];
    assert "tag_batch_worker" in dec["tag"]["reason"], dec["tag"];
    assert dec["tag_batch"]["eligible"] == True, dec["tag_batch"];
}

test "a tool whose wrapper would shadow a batching runtime helper is rejected: name_collision" {
    import from .compiler.mechanical.batching { batch_runtime_names }
    names = batch_runtime_names();
    for nm in ["_batch_k", "_batch_merge", "_batch_validate", "_batch_recover_rows", "_batch_budget", "_BATCH_K", "_BATCH_STATS"] {
        assert nm in names, nm;
    }
    # save_outputs renamed batch_merge: its tool wrapper would be _batch_merge
    dec = _decisions(_fixture("review_sentiment").replace("save_outputs", "batch_merge"))["label_reviews"];
    assert dec["eligible"] == False and dec["reason"].startswith("name_collision:"), dec;
    assert "_batch_merge" in dec["reason"], dec;
    # and the flag-on lowering leaves that program per-item instead of emitting two _batch_merge
    src = _lower(_fixture("review_sentiment").replace("save_outputs", "batch_merge"), "review_sentiment", "1");
    assert src.count("def _batch_merge(") <= 1, "two _batch_merge definitions";
    assert "label_reviews_batch_worker" not in src;
}

test "an author can opt a node out or set k, but cannot opt an ineligible node in" {
    base = _fixture("review_sentiment");
    anchor = "    concurrency: { isolation: shared_read }\n    doc: \"Classify";
    opt_out = base.replace(anchor, "    concurrency: { isolation: shared_read }\n    batch: { eligible: false, reason: \"keep per-item for the demo\" }\n    doc: \"Classify");
    d = _decisions(opt_out)["label_reviews"];
    assert (d["eligible"], d["source"], d["reason"]) == (False, "author", "keep per-item for the demo"), d;
    k8 = base.replace(anchor, "    concurrency: { isolation: shared_read }\n    batch: { k: 8 }\n    doc: \"Classify");
    d = _decisions(k8)["label_reviews"];
    assert (d["eligible"], d["k"], d["source"]) == (True, 8, "author"), d;
    forced = _fixture("neg_tools").replace("    autonomy: { tools: [lookup_glossary] }",
                                           "    autonomy: { tools: [lookup_glossary] }\n    batch: { eligible: true }");
    d = _decisions(forced)["define_terms"];
    assert d["eligible"] == False and d["reason"].startswith("author_rejected: has_tools:"), d;
}

test "extract_concurrency keeps its four keys and adds a batch report" {
    rep = extract_concurrency(load_agir(_fixture("review_sentiment")));
    assert sorted(rep.keys()) == ["batch", "dlp", "issues", "opportunities", "stages"], rep.keys();
    assert len(rep["batch"]) == 1 and rep["batch"][0].startswith("G6_PAR-BATCH: PARALLEL 'label_reviews' is batchable"), rep["batch"];
    neg = extract_concurrency(load_agir(_fixture("neg_tools")));
    assert neg["batch"][0].startswith("G6_PAR-BATCH: PARALLEL 'define_terms' is not batchable: has_tools:"), neg["batch"];
    # no PARALLEL at all -> no batch lines
    assert extract_concurrency(load_agir(_text(os.path.join("docs", "reference", "agir-cookbook", "doc_tldr.agir"))))["batch"] == [];
}

test "annotate_batch records the decision on the instruction, and it survives a YAML round trip" {
    ir = load_agir(_fixture("review_sentiment"));
    dec = annotate_batch(ir);
    nd = [n for n in ir["nodes"] if n["id"] == "label_reviews"][0];
    assert nd["batch"] == dec[0]["decision"], nd;
    again = load_agir(dump_agir(ir));
    nd2 = [n for n in again["nodes"] if n["id"] == "label_reviews"][0];
    assert nd2["batch"]["eligible"] == True and nd2["batch"]["batch_worker"] == "label_reviews_batch_worker", nd2;
    # re-annotating an annotated IR keeps the decision (the author-field path)
    assert batch_candidates(again)[0]["decision"]["eligible"] == True;
}

test "with batching off, a batch: field in the IR changes nothing in the lowering" {
    for fx in ["review_sentiment", "field_extract", "neg_tools"] {
        plain = load_agir(_fixture(fx));
        marked = load_agir(_fixture(fx));
        annotate_batch(marked);
        assert _lower(dump_agir(plain), fx, "") == _lower(dump_agir(marked), fx, ""), fx;
    }
}

test "SIGIL_BATCH=1 lowers programs with no batchable PARALLEL byte-identically" {
    for (rel, name) in [(os.path.join("examples", "csv-clean", "csv-clean.agir"), "csv-clean"),
                        (os.path.join("bench", "batching", "fixtures", "neg_fixed_branch.agir"), "neg_fixed_branch"),
                        (os.path.join("bench", "batching", "fixtures", "neg_tools.agir"), "neg_tools"),
                        (os.path.join("docs", "reference", "agir-cookbook", "word_frequency.agir"), "word_frequency")] {
        text = _text(rel);
        assert _lower(text, name, "1") == _lower(text, name, ""), rel;
    }
}

# ---------------------------------------------------------------------------
# The batched slot (Step 2)
# ---------------------------------------------------------------------------

# A batched module minus everything the batching emitter marked (runtime, slot,
# fan-out, chunk walker blocks).
def _strip_batch_blocks(src: str) -> str {
    starts = ["# ----- batching runtime (SIGIL_BATCH) -----", "# ----- batched slot for PARALLEL ",
              "# ----- batched fan-out (SIGIL_BATCH) -----", "# ----- batched chunk walker for "];
    ends = ["# ----- end batching runtime -----", "# ----- end batched slot ",
            "# ----- end batched fan-out -----", "# ----- end batched chunk walker "];
    keep: list[str] = [];
    skipping = False;
    for ln in src.split("\n") {
        t = ln.strip();
        if any([t.startswith(m) for m in starts]) { skipping = True; }
        if not skipping { keep.append(ln); }
        if any([t.startswith(m) for m in ends]) { skipping = False; }
    }
    return "\n".join(keep);
}

# The lowering of a fixture with SIGIL_BATCH=1 and SIGIL_SLOT_BUDGET set to `budget` ("" = unset)
def _lower_budget(fx: str, budget: str) -> str {
    prev = os.environ.get("SIGIL_SLOT_BUDGET");
    if budget { os.environ["SIGIL_SLOT_BUDGET"] = budget; } elif "SIGIL_SLOT_BUDGET" in os.environ { del os.environ["SIGIL_SLOT_BUDGET"]; }
    try {
        return _lower(_fixture(fx), fx, "1");
    } finally {
        if prev is None { if "SIGIL_SLOT_BUDGET" in os.environ { del os.environ["SIGIL_SLOT_BUDGET"]; } }
        else { os.environ["SIGIL_SLOT_BUDGET"] = prev; }
    }
}

test "SIGIL_BATCH=1 changes an eligible program only inside its marked batching blocks" {
    # Batching ADDS the runtime, the batched slot and the chunk walker, and
    # REPLACES the node's per-item launch-and-join (three lines) with the batched
    # fan-out, which keeps that launch for K <= 1.
    for (fx, nid, join) in [("review_sentiment", "label_reviews", "        self.labels = list(_as_list_carry([_s.result for _s in _sibs]));"),
                            ("field_extract", "extract_emails", "        self.emails = list(_as_list_carry([_s.result for _s in _sibs]));")] {
        on = _lower(_fixture(fx), fx, "1");
        off = _lower(_fixture(fx), fx, "");
        replaced = ["        _futs = [_fork_sib_" + nid + "(_t, _i) for (_i, _t) in enumerate(_tasks)];",
                    "        _sibs = [wait _f for _f in _futs];", join];
        off_lines = off.split("\n");
        for r in replaced {
            assert off_lines.count(r) == 1, fx + ": expected once in the flag-off module: " + r;
            off_lines.remove(r);
        }
        for m in ["# ----- batching runtime (SIGIL_BATCH) -----", "# ----- batched slot for PARALLEL ",
                  "        # ----- batched fan-out (SIGIL_BATCH) -----", "# ----- batched chunk walker for "] {
            assert on.count(m) == 1, fx + ": " + m;
        }
        assert _strip_batch_blocks(on) == "\n".join(off_lines), fx + ": batching changed something outside its marked blocks";
    }
}

test "the batched fan-out picks K at run time, chunks through the batched slot and joins over _results" {
    src = _lower(_fixture("review_sentiment"), "review_sentiment", "1");
    block = src[src.index("        # ----- batched fan-out (SIGIL_BATCH) -----"):src.index("        # ----- end batched fan-out -----")];
    for ln in ["        _results: list[str] = [];",
               "        _bk = _batch_k(4, len(_tasks));",
               "        if _bk <= 1 {",
               "            _futs = [_fork_sib_label_reviews(_t, _i) for (_i, _t) in enumerate(_tasks)];",
               "            _results = [_s.result for _s in _sibs];",
               "            _BATCH_K[\"label_reviews\"] = _bk;",
               "                if len(_cur) >= _bk { _chunks.append(_batch_payload(_cur)); _cur = []; }",
               "            _bfuts = [_fork_batch_label_reviews(_c, _ci) for (_ci, _c) in enumerate(_chunks)];",
               "            _bv = _batch_validate(\"label_reviews\", _bk, _bsibs);",
               "            _ffuts = [_fork_sib_label_reviews(_tasks[_fi], _fi) for _fi in list(_bv[\"failed\"])];",
               "            _fsibs = [wait _f for _f in _ffuts];",
               "            _results = _batch_merge(\"label_reviews\", len(_tasks), _bk, _bsibs, _bv, _psibs + _fsibs);",
               "        self.labels = list(_as_list_carry(_results));"] {
        assert ln in block.split("\n"), ln;
    }
    # the walker emitter drops a node's successor visits if its body says "visit"
    assert ("visit" not in block) and ("disengage" not in block), block;
    rest = src[src.index("        # ----- end batched fan-out -----"):];
    assert rest.index("visit [-->][?:SaveLabels];") < rest.index("\n    }"), "the successor visit no longer follows the fan-out";
}

test "failed items fall back only after the whole batch phase, through the per-item launcher" {
    src = _lower(_fixture("review_sentiment"), "review_sentiment", "1");
    block = src[src.index("        # ----- batched fan-out (SIGIL_BATCH) -----"):src.index("        # ----- end batched fan-out -----")];
    # every chunk is waited on, then validated, then the failed ones re-run, then merged
    order = ["_bsibs = [wait _f for _f in _bfuts];", "_bv = _batch_validate(", "_ffuts = [_fork_sib_label_reviews(",
             "_fsibs = [wait _f for _f in _ffuts];", "_results = _batch_merge("];
    at = [block.index(o) for o in order];
    assert at == sorted(at), order;
    # the runtime carries the validator, the error classifier, the log and the totals
    for d in ["def _batch_validate(nid: str, k: int, sibs: list[any]) -> dict[str, any] {",
              "def _batch_error_reason(e: any) -> str {", "def _batch_log(rec: dict[str, any]) -> None {",
              "def _batch_merge(nid: str, n: int, k: int, sibs: list[any], v: dict[str, any], fsibs: list[any]) -> list[str] {"] {
        assert d in src.split("\n"), d;
    }
    assert "_batch_unpack_strict" not in src;
}

test "a chunk crosses the flow boundary as a string, and its walker calls the batched slot once" {
    src = _lower(_fixture("review_sentiment"), "review_sentiment", "1");
    for ln in ["walker ReviewSentimentLabelReviewsBatchSib {", "    has payload: str = \"[]\";",
               "    has results: list[LabelReviewsBatchResult] = [];",
               "            self.items = [LabelReviewsBatchItem(id=int(_p[0]), item=str(_p[1])) for _p in _batch_payload_rows(self.payload)];",
               "            self.results = list(label_reviews_batch_worker(self.items));",
               "                self.reason = _batch_error_reason(_e);",
               "    has recovered: str = \"\";",
               "                self.results = [LabelReviewsBatchResult(id=int(_d[\"id\"]), result=str(_d[\"result\"])) for _d in _rec[\"rows\"]];",
               "                self.recovered = str(_rec[\"how\"]);",
               "def _fork_batch_label_reviews(payload: str, c: int) -> any {",
               "    return flow (root spawn ReviewSentimentLabelReviewsBatchSib(payload=payload, cidx=c));"] {
        assert ln in src.split("\n"), ln;
    }
    # the per-item sibling and its launcher stay (K <= 1 and, later, the fallback)
    assert "def _fork_sib_label_reviews(t: str, i: int) -> any {" in src;
}

test "every join kind is written over _results exactly as the per-item path writes it" {
    base = _fixture("review_sentiment");
    cases = [("str", "        self.labels = \"\\n\\n\".join([str(_r) for _r in _results]);",
                     "        self.labels = \"\\n\\n\".join([str(_s.result) for _s in _sibs]);"),
             ("any", "        self.labels = _results;", "        self.labels = [_s.result for _s in _sibs];")];
    for (ty, on_join, off_join) in cases {
        text = base.replace("labels:       { type: list[str],", "labels:       { type: " + ty + ",");
        on = _lower(text, "review_sentiment", "1");
        assert on_join in on.split("\n"), ty + ": " + on_join;
        assert off_join in _lower(text, "review_sentiment", "").split("\n"), ty + ": " + off_join;
    }
    nowrite = base.replace("    reads: [reviews]\n    writes: [labels]", "    reads: [reviews]\n    writes: []");
    assert "        _spawn_results = _results;" in _lower(nowrite, "review_sentiment", "1").split("\n");
}

test "the batched slot has id-tagged item and result objects and a typed list signature" {
    src = _lower(_fixture("review_sentiment"), "review_sentiment", "1");
    for ln in ["obj LabelReviewsBatchItem {", "    has id: int = -1;", "    has item: str = \"\";",
               "obj LabelReviewsBatchResult {", "    has result: str = \"\";",
               "def label_reviews_batch_worker(items: list[LabelReviewsBatchItem]) -> list[LabelReviewsBatchResult] by llm(max_tokens=_batch_budget(_BATCH_K.get(\"label_reviews\", 4), 2500), max_output_retries=0);",
               "glob _BATCH_K: dict[str, int] = {};"] {
        assert ln in src.split("\n"), ln;
    }
    # the per-item worker stays: K=1 and the per-item fallback use it
    assert "def label_reviews_worker(task: str) -> str by llm(max_tokens=2500);" in src;
    # the names are the ones the analysis recorded in batch:
    d = _decisions(_fixture("review_sentiment"))["label_reviews"];
    assert ("def " + d["batch_worker"] + "(items: list[" + d["item_obj"] + "]) -> list[" + d["result_obj"] + "]") in src;
}

test "the batched slot's sem keeps the node doc and asks for answers, without the ONE-worker sentence" {
    src = _lower(_fixture("field_extract"), "field_extract", "1");
    sem_line = [ln for ln in src.split("\n") if ln.startswith("sem extract_emails_batch_worker = ")][0];
    doc = "From this one customer record, extract the customer's own email address. Ignore company addresses such as support, sales, billing or no-reply. Answer with the email address only, in lowercase.";
    assert sem_line == "sem extract_emails_batch_worker = \"" + doc + " " + BATCH_SEM_RULES + "\";", sem_line;
    assert "You are ONE parallel worker" not in sem_line;
    for phrase in ["exactly one result per input item", "id copied unchanged", "Do not merge, split, skip, reorder or invent items",
                   "the answer its sub-task asks for", "never a description of what you did",
                   "exact field named 'result'", "use no other keys", "no markdown code fences"] {
        assert phrase in sem_line, phrase;
    }
    # Step 7b: the key rule names no key of its own; the keys Step 6b saw are the
    # development fixtures' words, and these rules go into every batched program
    for w in ["label", "sentiment", "email"] {
        assert w not in BATCH_SEM_RULES.lower(), w;
    }
    assert "never rename 'result' or put the answer under a key of your own" in BATCH_SEM_RULES;
    # Step 6: the per-item worker's "short result of what you did and where any
    # output landed" led batched calls to report the work instead of answering
    # (Step 5b); the batched sem no longer carries it, the per-item sem still does
    for phrase in ["short result of what you did", "where any output landed"] {
        assert phrase not in sem_line, phrase;
    }
    assert "sem ExtractEmailsBatchResult.result = \"The answer for that item alone, in the form its sub-task asks for; never a description of the work.\";" in src.split("\n");
    item_sem = [ln for ln in src.split("\n") if ln.startswith("sem extract_emails_worker = ")][0];
    assert "short result of what you did and where any output landed" in item_sem, item_sem;
}

test "a chunk of identical answers is checked against one per-item answer before it stands" {
    src = _lower(_fixture("review_sentiment"), "review_sentiment", "1");
    block = src[src.index("        # ----- batched fan-out (SIGIL_BATCH) -----"):src.index("        # ----- end batched fan-out -----")];
    # validate, then the per-item check of each suspect chunk, then the re-runs, then the merge
    order = ["_bv = _batch_validate(", "_pids = [int(_u[\"probe\"]) for _u in list(_bv[\"suspect\"])];",
             "_pfuts = [_fork_sib_label_reviews(_tasks[_pi], _pi) for _pi in _pids];", "_psibs = [wait _f for _f in _pfuts];",
             "_bv = _batch_check(\"label_reviews\", _bk, _bsibs, _bv, _psibs);", "_ffuts = [_fork_sib_label_reviews(",
             "_results = _batch_merge(\"label_reviews\", len(_tasks), _bk, _bsibs, _bv, _psibs + _fsibs);"];
    at = [block.index(o) for o in order];
    assert at == sorted(at), order;
    lines = src.split("\n");
    for d in ["def _batch_norm(s: any) -> str {", "def _batch_uniform_min() -> int {",
              "    return 3;",
              "def _batch_recover_rows(e: any) -> any {",
              "def _batch_check(nid: str, k: int, sibs: list[any], v: dict[str, any], psibs: list[any]) -> dict[str, any] {",
              "    raw = str(os.environ.get(\"SIGIL_BATCH_UNIFORM_MIN\", \"\")).strip().lower();"] {
        assert d in lines, d;
    }
    assert "_rec = _batch_recover_rows(_e);" in src;
    # Step 7b: a recovered chunk is logged and counted (not a fallback)
    assert "\"recovered_chunks\": 0, \"recovered_items\": 0" in src;
    assert "_batch_log({\"event\": \"recovered\", \"node\": nid," in src;
    assert "\"fallback_failed\": ff, \"recovered_chunks\": len(rc)});" in src;
    assert ("visit" not in block) and ("disengage" not in block), block;
}

test "the batched budget scales the per-item budget by K, with overheads and a cap" {
    assert _batch_budget(1, 2500) == 2588;
    assert _batch_budget(4, 2500) == 10160;
    assert _batch_budget(6, 2500) == 15208;
    assert _batch_budget(7, 2500) == 16384;            # 17732 capped
    assert _batch_budget(50, 96) == 6064;
    assert _batch_budget(8, 2500, 12000) == 12000;     # SIGIL_BATCH_MAX_TOKENS lowers the cap
    assert _batch_budget(0, 2500) == 2588;             # K is at least 1
    assert _batch_budget(4, 0) == 0;                   # per-item budgets off -> uncapped
}

test "SIGIL_SLOT_BUDGET moves the batched budget with the per-item one" {
    dflt = _lower_budget("review_sentiment", "");
    assert "max_tokens=_batch_budget(_BATCH_K.get(\"label_reviews\", 4), 2500), max_output_retries=0" in dflt;
    n1200 = _lower_budget("review_sentiment", "1200");
    assert "def label_reviews_worker(task: str) -> str by llm(max_tokens=1200);" in n1200;
    assert "max_tokens=_batch_budget(_BATCH_K.get(\"label_reviews\", 4), 1200), max_output_retries=0" in n1200;
    off = _lower_budget("review_sentiment", "0");
    assert "def label_reviews_worker(task: str) -> str by llm;" in off;
    assert "-> list[LabelReviewsBatchResult] by llm(max_output_retries=0);" in off, [ln for ln in off.split("\n") if "batch_worker(" in ln];
}

test "a batch: field emits nothing without SIGIL_BATCH, and nothing for an ineligible or stale decision" {
    marked = load_agir(_fixture("review_sentiment"));
    annotate_batch(marked);
    assert "_batch_worker(" not in _lower(dump_agir(marked), "review_sentiment", "");
    nd = [n for n in marked["nodes"] if n["id"] == "label_reviews"][0];
    carries = marked["walker"]["carries"];
    assert batch_active(nd, carries) == nd["batch"];
    stale = dict(nd);
    stale["batch"] = dict(nd["batch"]);
    stale["batch"]["list_carry"] = "labels";      # not the carry the lowering fans out over
    assert batch_active(stale, carries) is None;
    rejected = dict(nd);
    rejected["batch"] = {"eligible": False, "reason": "author_opt_out: x"};
    assert batch_active(rejected, carries) is None;
}
