"""Scenario: an AG-IR carrying `batch:` fields passes the gates exactly as before.

AIS 12.2 requires an implementation to ignore an instruction field it does not
know, so a program annotated by the batching analysis (`batch:` on each PARALLEL)
must gate exactly like the same program without it. This checks, for every bench
fixture with a PARALLEL, with the IR annotated and dumped back to YAML:

  * COMPILE (compile_gate with `jac check`) is ok,
  * G4 type unification reports nothing new,
  * G6_PAR (gate_concurrency) reports the batching decision as advisory lines
    and adds no `issues` (the hard findings) of its own.

A `jac run` scenario because it loads the AI-compiler gates, which must not share
a `jac test` process with the src suite (CI comment on the by-llm __globals__ bug).

    jac run --no-serve src/compiler/mechanical/scenarios/batch_field_gate.jac
"""

import os;
import from src.compiler.ai.gates { compile_gate, gate_type_unification, gate_concurrency }
import from src.compiler.mechanical.concurrency { annotate_batch }
import from src.sigil_agir_yaml { load_agir, dump_agir }

glob FIXTURES: list[str] = ["review_sentiment", "field_extract", "neg_fixed_branch", "neg_tools"];

with entry:__main__ {
    here = os.path.dirname(os.path.abspath(__file__));
    fdir = os.path.abspath(os.path.join(here, "..", "..", "..", "..", "bench", "batching", "fixtures"));
    for fx in FIXTURES {
        with open(os.path.join(fdir, fx + ".agir"), encoding="utf-8") as fh { plain_text = fh.read(); }
        ir = load_agir(plain_text);
        annotate_batch(ir);
        marked = dump_agir(ir);
        assert "batch:" in marked, fx + ": the annotated IR has no batch field";
        v = compile_gate(marked, fx, check=True);
        assert v.ok, fx + ": COMPILE failed on the annotated IR: " + str(v.errors)[:800];
        g4_plain = [str(x) for x in gate_type_unification(plain_text)];
        g4_marked = [str(x) for x in gate_type_unification(marked)];
        assert g4_marked == g4_plain, fx + ": G4 differs with batch: present: " + str(g4_marked);
        par = gate_concurrency(marked);
        assert list(par["issues"]) == list(gate_concurrency(plain_text)["issues"]), fx + ": G6_PAR issues changed";
        assert len(list(par["batch"])) == 1, fx + ": expected one batch line, got " + str(par["batch"]);
        print("batch_field_gate: " + fx + ": COMPILE ok, G4 unchanged (" + str(len(g4_marked)) + "), "
              + str(par["batch"][0])[:110]);
    }
    print("batch_field_gate: ok (" + str(len(FIXTURES)) + " annotated fixtures gate clean)");
}
