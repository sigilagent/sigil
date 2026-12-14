"""Reproduce `extract_concurrency` output over every bench program (PDF Week 1).

    jac run --no-serve bench/batching/tools/concurrency_report.jac

For each program it prints the analysis result verbatim (stages, opportunities,
issues, dlp) and, as raw facts for picking evaluation programs, every PARALLEL
node with its `reads`, `writes` and whether it carries a node-level
`concurrency.spawn` list. It classifies nothing: deciding which PARALLEL is
batchable is the analysis Step 1 adds to concurrency.jac.
"""

import json;
import from programs { program_files, read_text }
import from src.sigil_agir_yaml { load_agir }
import from src.compiler.mechanical.concurrency { extract_concurrency }

def _parallel_facts(ir: dict[str, any]) -> list[dict[str, any]] {
    out: list[dict[str, any]] = [];
    for n in list(ir.get("nodes") or []) {
        if not isinstance(n, dict) or str(n.get("type") or "") != "PARALLEL" { continue; }
        conc: dict[str, any] = dict(n.get("concurrency") or {}) if isinstance(n.get("concurrency"), dict) else {};
        auto: dict[str, any] = dict(n.get("autonomy") or {}) if isinstance(n.get("autonomy"), dict) else {};
        out.append({
            "id": str(n.get("id")),
            "reads": [str(r) for r in list(n.get("reads") or [])],
            "writes": [str(w) for w in list(n.get("writes") or [])],
            "spawn_list": isinstance(conc.get("spawn"), list),
            "has_autonomy_tools": bool(auto.get("tools"))
        });
    }
    return out;
}

with entry {
    for p in program_files() {
        ir = load_agir(read_text(p["path"]));
        rep = extract_concurrency(ir);
        print(f"## {p['name']}  [{p['kind']}]  {p['rel']}");
        print("extract_concurrency: " + json.dumps(rep, indent=2, sort_keys=True));
        print("PARALLEL nodes: " + json.dumps(_parallel_facts(ir)));
        print("");
    }
}
