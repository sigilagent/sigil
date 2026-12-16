"""Scenario: every sibling of a list-driven PARALLEL works on ITS OWN item.

The fan-out used to launch siblings with `flow` inline in a comprehension,
`[flow (root spawn Sib(task=_t, idx=_i)) for (_i, _t) in enumerate(_tasks)]`.
jac lowers `flow X` to thread_run(lambda: X); the lambda closes over `_t`/`_i` by
reference, so a sibling still queued when the comprehension finished (the pool has
min(32, cpu+4) threads) ran on the LAST item. With 50 items the worker received 17
distinct inputs. The lowering now launches each sibling through a per-node
`_fork_sib_<node>(t, i)` function, whose parameters are bound per call.

This runs a lowered 64-item fan-out, wider than any pool jac can have (at most 32
threads), against a KeyedMock that echoes each worker's input, and checks that 64
distinct inputs reached the worker and the outputs come back in item order.
A `jac run` scenario, not a `jac test`: executing a lowered module with by-llm
slots inside a multi-module `jac test` resets the slot's globals.

    jac run --no-serve src/compiler/mechanical/scenarios/fanout_binding.jac
"""

import os;
import sys;
import json;
import tempfile;
import importlib;
import from src.compiler.mechanical.compiler { transpile_ir }
import from src.compiler.mechanical.scenarios.keyed_mock { KeyedMock }

glob N_ITEMS: int = 64;

glob FANOUT_IR: str = """---
name: fanout_probe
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
    doc: "Write the per-item outputs as a JSON list to outputs.json. Return the path."
    body: |
      def save_outputs(values: list) -> str:
          import json
          with open("outputs.json", "w", encoding="utf-8") as f:
              json.dump([str(v) for v in (values or [])], f)
          return "outputs.json"
walker:
  name: FanoutProbe
  carries:
    items:   { type: list[str], role: input }
    echoes:  { type: list[str], produced_by: echo_items }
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

def echo(slot: str, args: dict[str, any]) -> any {
    return "echo:" + str(args.get("task", ""));
}

with entry:__main__ {
    src = transpile_ir(FANOUT_IR, "fanout_probe");
    assert "_fork_sib_echo_items(" in src, "the fan-out does not launch siblings through the fork function";
    # an isolated directory that is also the cwd, so the module's _ensure_path has
    # nothing to stage (it copies the module's folder into the cwd when they differ)
    d = tempfile.mkdtemp(prefix="sigil_fanout_probe_");
    with open(os.path.join(d, "fanout_probe.jac"), "w", encoding="utf-8") as fh { fh.write(src); }
    os.chdir(d);
    sys.path.insert(0, d);
    os.environ["AGIR_TUI"] = "0";
    mod = importlib.import_module("fanout_probe");
    items = ["item-" + str(i).zfill(2) for i in range(N_ITEMS)];
    # `any`: run() declares `model: Model`; this hands it a MockLLM subclass on purpose
    m: any = KeyedMock(model_name="mockllm", responder=echo);
    mod.run("echo the items", m, "", {"items": items});
    received = [str(e["args"].get("task", "")) for e in m.arg_log];
    distinct = len(set(received));
    assert m.total_calls() == N_ITEMS, f"expected {N_ITEMS} worker calls, got {m.total_calls()}";
    assert distinct == N_ITEMS, f"{N_ITEMS} siblings received only {distinct} distinct items (late-bound fan-out)";
    outs = [str(o) for o in json.load(open(os.path.join(d, "outputs.json"), encoding="utf-8"))];
    assert outs == ["echo:" + x for x in items], "outputs are not each item's own echo, in item order";
    print(f"fanout_binding: ok ({N_ITEMS} siblings, {distinct} distinct worker inputs, outputs in item order)");
}
