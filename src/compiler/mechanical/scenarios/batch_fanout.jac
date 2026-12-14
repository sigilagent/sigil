"""Scenario: a batched PARALLEL gives the unbatched program's output, in ceil(N/K) calls.

Lowers the same list fan-out twice, batching off and SIGIL_BATCH=1, and runs both
against a KeyedMock that echoes each item, so the per-item worker and the batched
slot return equivalent answers. For each (N, K) it checks that

  * the output carry equals the unbatched one, item for item and in order;
  * the batched slot is called ceil(N/K) times and the per-item worker never
    (K = 1 runs the per-item path instead: N worker calls, no batched call);
  * the edge cases hold: N = 0, N < K, N % K != 0, K >= N, K = "all", K = 1, and
    more chunks than the thread pool has threads (64 items, K = 2: 32 chunks,
    which a late-bound launcher would hand the wrong items);
  * both join kinds agree: a list carry and a text carry ("\\n\\n"-joined).

Every reply here is valid, so no item falls back; the failure modes and the
per-item fallback are scenarios/batch_fallback.jac.

    jac run --no-serve src/compiler/mechanical/scenarios/batch_fanout.jac
"""

import os;
import sys;
import json;
import math;
import tempfile;
import importlib;
import from src.compiler.mechanical.compiler { transpile_ir }
import from src.compiler.mechanical.scenarios.keyed_mock { KeyedMock }

glob PROBE_IR: str = """---
name: batch_probe
description: Echo every item of a list through one worker call each, in input order.
---
agir_version: 0.2
standalone: true
shape: pipeline
types: {}
tools:
  save_outputs:
    sig: "(values) -> path"
    surface: ACT·artifact
    doc: "Write the outputs as JSON to outputs.json. Return the path."
    body: |
      def save_outputs(values) -> str:
          import json
          with open("outputs.json", "w", encoding="utf-8") as f:
              json.dump(values, f)
          return "outputs.json"
walker:
  name: WALKER
  carries:
    items:    { type: list[str], role: input }
    echoes:   { type: OUT_TYPE, produced_by: echo_items }
    out_file: { type: str, produced_by: save }
nodes:
  - id: echo_items
    type: PARALLEL
    reads: [items]
    writes: [echoes]
    concurrency: { isolation: shared_read }
    doc: "Repeat this one item back."
  - id: save
    type: ACT
    op: save_outputs
    tool: save_outputs
    reads: [echoes]
    writes: [out_file]
  - id: done
    type: RETURN
    reads: [out_file]
edges:
  - {from: echo_items, to: save, modality: mandatory}
  - {from: save, to: done, modality: mandatory}
""";

def responder(slot: str, args: dict[str, any]) -> any {
    if slot.endswith("_batch_worker") {
        return [{"id": int(it.id), "result": "echo:" + str(it.item)} for it in list(args.get("items") or [])];
    }
    return "echo:" + str(args.get("task", ""));
}

# Lower the probe with the given join type and batching flag into module `name`
# inside `d` (also the cwd, so the module's _ensure_path stages nothing).
def load(d: str, name: str, out_type: str, batched: bool) -> any {
    ir = PROBE_IR.replace("OUT_TYPE", out_type).replace("WALKER", "".join([p.capitalize() for p in name.split("_")]));
    if batched { os.environ["SIGIL_BATCH"] = "1"; } elif "SIGIL_BATCH" in os.environ { del os.environ["SIGIL_BATCH"]; }
    src = transpile_ir(ir, name);
    if "SIGIL_BATCH" in os.environ { del os.environ["SIGIL_BATCH"]; }
    assert ("_batch_worker(items: list[" in src) == batched, name + ": batched slot presence is wrong";
    with open(os.path.join(d, name + ".jac"), "w", encoding="utf-8") as fh { fh.write(src); }
    return importlib.import_module(name);
}

# Run `mod` on `items` with SIGIL_BATCH_K = k ("" = unset); return (outputs, calls by slot).
def run_once(mod: any, items: list[str], k: str) -> any {
    if k { os.environ["SIGIL_BATCH_K"] = k; } elif "SIGIL_BATCH_K" in os.environ { del os.environ["SIGIL_BATCH_K"]; }
    m: any = KeyedMock(model_name="mockllm", responder=responder);
    if os.path.exists("outputs.json") { os.remove("outputs.json"); }
    mod.run("echo the items", m, "", {"items": items});
    with open("outputs.json", encoding="utf-8") as fh { outs = json.load(fh); }
    return (outs, dict(m.calls_by_slot));
}

def expected_batch_calls(n: int, k: str) -> int {
    if n == 0 { return 0; }
    kk = n if k == "all" else int(k);
    return 0 if kk <= 1 else int(math.ceil(n / kk));
}

with entry:__main__ {
    os.environ["AGIR_TUI"] = "0";
    d = tempfile.mkdtemp(prefix="sigil_batch_fanout_");
    os.chdir(d);
    sys.path.insert(0, d);
    checked = 0;
    for (out_type, tag, ns, ks) in [("list[str]", "list", [0, 3, 10, 64], ["1", "2", "4", "10", "64", "all"]),
                                    ("str", "text", [0, 5, 10], ["1", "3", "all"])] {
        off = load(d, "probe_" + tag + "_off", out_type, False);
        on = load(d, "probe_" + tag + "_on", out_type, True);
        for n in ns {
            items = ["item-" + str(i).zfill(2) for i in range(n)];
            (base, base_calls) = run_once(off, items, "");
            assert base_calls.get("echo_items_worker", 0) == n, base_calls;
            for k in ks {
                (outs, calls) = run_once(on, items, k);
                assert outs == base, tag + " N=" + str(n) + " K=" + k + ": batched output differs from unbatched: " + str(outs)[:200];
                want_b = expected_batch_calls(n, k);
                want_w = n if want_b == 0 else 0;
                assert calls.get("echo_items_batch_worker", 0) == want_b, tag + " N=" + str(n) + " K=" + k + ": batched calls " + str(calls);
                assert calls.get("echo_items_worker", 0) == want_w, tag + " N=" + str(n) + " K=" + k + ": per-item calls " + str(calls);
                checked += 1;
            }
            print("batch_fanout: " + tag + " join, N=" + str(n) + ": batched == unbatched for K in " + str(ks)
                  + " (batched calls " + str([expected_batch_calls(n, k) for k in ks]) + ")");
        }
    }
    # SIGIL_BATCH_K parsing: 1 or less (0, negative) runs the per-item path; a
    # value that is not a whole number (a superscript digit, "4.0", text) keeps
    # the IR's k. Not counted above: the output check is the same.
    on = load(d, "probe_k_on", "list[str]", True);
    items = ["item-" + str(i).zfill(2) for i in range(10)];
    (base, _) = run_once(load(d, "probe_k_off", "list[str]", False), items, "");
    (_, ir_calls) = run_once(on, items, "");
    ir_k_calls = int(ir_calls.get("echo_items_batch_worker", 0));
    assert ir_k_calls > 0, ir_calls;
    for (k, want_b) in [("0", 0), ("-2", 0), ("+5", 2), ("\u00b2", ir_k_calls), ("4.0", ir_k_calls), ("junk", ir_k_calls)] {
        (outs, calls) = run_once(on, items, k);
        assert outs == base, "K=" + k + ": batched output differs from unbatched";
        assert calls.get("echo_items_batch_worker", 0) == want_b, "K=" + k + ": batched calls " + str(calls);
        assert calls.get("echo_items_worker", 0) == (10 if want_b == 0 else 0), "K=" + k + ": per-item calls " + str(calls);
    }
    print("batch_fanout: SIGIL_BATCH_K 0 and -2 run per-item, +5 runs 2 chunks; a superscript digit, 4.0 and junk keep the IR's k ("
          + str(ir_k_calls) + " calls at N=10)");
    print("batch_fanout: ok (" + str(checked) + " batched runs matched the unbatched program)");
}
