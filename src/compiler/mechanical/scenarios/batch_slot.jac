"""Scenario: the batched slot compiles, converts its typed lists, and is budgeted by K.

With SIGIL_BATCH=1 an eligible PARALLEL gains a batched slot,
`<node>_batch_worker(items: list[<X>BatchItem]) -> list[<X>BatchResult]`, whose
max_tokens is a call (`_batch_budget(_BATCH_K.get(node, k), per_item)`) that byLLM
evaluates on every call. This checks, end to end and without any model:

  * COMPILE (compile_gate with `jac check`) passes for every compiler fixture and
    csv-clean with batching on;
  * calling the batched slot of a lowered fixture with a KeyedMock round-trips the
    typed lists (items in, BatchResult objects with id/result out);
  * the max_tokens byLLM actually sends follows the node's effective K, and the
    SIGIL_BATCH_MAX_TOKENS cap, and equals the compiler's own _batch_budget;
  * the batched slot runs with max_output_retries=0 (one attempt).

    jac run --no-serve src/compiler/mechanical/scenarios/batch_slot.jac
"""

import os;
import sys;
import tempfile;
import importlib;
import from src.compiler.ai.gates { compile_gate }
import from src.compiler.mechanical.compiler { transpile_ir, _batch_budget }
import from src.compiler.mechanical.scenarios.keyed_mock { KeyedMock }

def _read(rel: str) -> str {
    here = os.path.dirname(os.path.abspath(__file__));
    with open(os.path.abspath(os.path.join(here, "..", "..", "..", "..", rel)), encoding="utf-8") as fh {
        return fh.read();
    }
}

# Echo each item back as its result, keyed by the item's own id. A chunk whose
# first item has id 99 gets unparseable text instead (the retry check below).
def echo_batch(slot: str, args: dict[str, any]) -> any {
    if slot.endswith("_batch_worker") {
        its = list(args.get("items") or []);
        if its and (int(its[0].id) == 99) { return "this is not a JSON list of results"; }
        return [{"id": int(it.id), "result": "R:" + str(it.item)} for it in list(args.get("items") or [])];
    }
    return "R:" + str(args.get("task", ""));
}

with entry:__main__ {
    os.environ["SIGIL_BATCH"] = "1";
    os.environ["AGIR_TUI"] = "0";
    for (rel, name) in [("src/compiler/mechanical/fixtures/review_sentiment.agir", "review_sentiment"),
                        ("src/compiler/mechanical/fixtures/field_extract.agir", "field_extract"),
                        ("src/compiler/mechanical/fixtures/neg_fixed_branch.agir", "neg_fixed_branch"),
                        ("src/compiler/mechanical/fixtures/neg_tools.agir", "neg_tools"),
                        ("examples/csv-clean/csv-clean.agir", "csv-clean")] {
        v = compile_gate(_read(rel), name, check=True);
        assert v.ok, name + ": COMPILE failed with SIGIL_BATCH=1: " + str(v.errors)[:800];
        has_slot = "_batch_worker(items: list[" in v.module_src;
        assert has_slot == (name in ["review_sentiment", "field_extract"]), name + ": batched slot presence is wrong";
        print("batch_slot: COMPILE ok with SIGIL_BATCH=1: " + name + (" (batched slot emitted)" if has_slot else " (no candidate)"));
    }

    # Call the batched slot of a lowered fixture directly.
    src = transpile_ir(_read("src/compiler/mechanical/fixtures/review_sentiment.agir"), "review_sentiment");
    d = tempfile.mkdtemp(prefix="sigil_batch_slot_");
    with open(os.path.join(d, "batch_slot_probe.jac"), "w", encoding="utf-8") as fh { fh.write(src); }
    os.chdir(d);
    sys.path.insert(0, d);
    mod = importlib.import_module("batch_slot_probe");
    m: any = KeyedMock(model_name="mockllm", responder=echo_batch);
    mod.llm = m;
    items = [mod.LabelReviewsBatchItem(id=i, item="[r" + str(i).zfill(2) + "] review " + str(i)) for i in [3, 4, 5, 6]];
    res = mod.label_reviews_batch_worker(items);
    assert [type(r).__name__ for r in res] == ["LabelReviewsBatchResult"] * 4, [type(r).__name__ for r in res];
    assert [(r.id, r.result) for r in res] == [(it.id, "R:" + it.item) for it in items], [(r.id, r.result) for r in res];
    assert m.calls_by_slot == {"label_reviews_batch_worker": 1}, m.calls_by_slot;

    # max_tokens follows the effective K (IR default 4, then what the fan-out records)
    # and the runtime cap, and matches the compiler's formula.
    sent = [int(m.seen[-1].get("max_tokens") or 0)];
    mod._BATCH_K["label_reviews"] = 2;
    mod.label_reviews_batch_worker(items[:2]);
    sent.append(int(m.seen[-1].get("max_tokens") or 0));
    mod._BATCH_K["label_reviews"] = 8;
    mod.label_reviews_batch_worker(items);
    sent.append(int(m.seen[-1].get("max_tokens") or 0));
    os.environ["SIGIL_BATCH_MAX_TOKENS"] = "12000";
    mod.label_reviews_batch_worker(items);
    sent.append(int(m.seen[-1].get("max_tokens") or 0));
    del os.environ["SIGIL_BATCH_MAX_TOKENS"];
    want = [_batch_budget(4, 2500), _batch_budget(2, 2500), _batch_budget(8, 2500), _batch_budget(8, 2500, 12000)];
    assert sent == want, "max_tokens sent " + str(sent) + ", expected " + str(want);
    assert sent == [10160, 5112, 16384, 12000], sent;
    for (k, p) in [(1, 2500), (3, 1200), (50, 96), (16, 2500)] {
        assert int(mod._batch_budget(k, p)) == _batch_budget(k, p), (k, p);
    }
    # max_output_retries=0: an unconvertible chunk is ONE attempt, then an error
    # (which the fallback handles), not 1 + 3 default retries of the whole chunk.
    before = int(m.calls_by_slot.get("label_reviews_batch_worker", 0));
    failed = False;
    try {
        mod.label_reviews_batch_worker([mod.LabelReviewsBatchItem(id=99, item="[r99] bad chunk")]);
    } except Exception {
        failed = True;
    }
    attempts = int(m.calls_by_slot.get("label_reviews_batch_worker", 0)) - before;
    assert failed, "an unparseable batched reply should raise";
    assert attempts == 1, "an unparseable batched reply took " + str(attempts) + " attempts (expected 1: max_output_retries=0)";
    print("batch_slot: typed round trip ok (4 items -> 4 LabelReviewsBatchResult, ids kept)");
    print("batch_slot: unparseable batched reply -> 1 attempt, then an error (max_output_retries=0)");
    print("batch_slot: max_tokens sent for K=4,2,8,8(cap 12000): " + str(sent) + " == compiler _batch_budget");
    print("batch_slot: ok");
}
