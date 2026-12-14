"""Show the batching decision for each PARALLEL in AG-IR files: exactly the
`batch:` field that compiling with SIGIL_BATCH=1 writes onto the instruction.

    jac run --no-serve bench/batching/tools/annotate.jac -- <file.agir> [more.agir ...]
    jac run --no-serve bench/batching/tools/annotate.jac -- <file.agir> --out <annotated.agir>

The first form prints, per file, the advisory G6_PAR-BATCH line and the `batch:`
field of every PARALLEL node. --out (one input file) also writes the whole
annotated IR, e.g. to show that an IR carrying `batch:` still gates clean:
`./sigil gate <annotated.agir>`.
"""

import sys;
import json;
import from src.sigil_agir_yaml { load_agir, dump_agir }
import from src.compiler.mechanical.concurrency { annotate_batch, batch_report }

with entry:__main__ {
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:];
    out_path = "";
    if "--out" in args {
        i = args.index("--out");
        out_path = str(args[i + 1]);
        args = args[:i] + args[i + 2:];
    }
    if (not args) or (out_path and (len(args) != 1)) {
        print("usage: annotate.jac -- <file.agir> [more.agir ...] | <file.agir> --out <annotated.agir>");
        sys.exit(2);
    }
    for path in args {
        with open(path, encoding="utf-8") as fh { ir = load_agir(fh.read()); }
        decisions = annotate_batch(ir);
        print("## " + path);
        if not decisions { print("  (no PARALLEL nodes)"); }
        for line in batch_report(decisions) { print("  " + line); }
        for c in decisions { print("  " + str(c["node"]) + ".batch = " + json.dumps(c["decision"], sort_keys=True)); }
        if out_path {
            with open(out_path, "w", encoding="utf-8") as fh { fh.write(dump_agir(ir)); }
            print("  annotated IR -> " + out_path);
        }
    }
}
