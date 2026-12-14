"""Flag-off golden hashes: batching OFF must lower every program byte-identically.

    jac run --no-serve bench/batching/tools/golden.jac              # check against the file
    jac run --no-serve bench/batching/tools/golden.jac -- --write   # (re)record, on `chris` only
    jac run --no-serve bench/batching/tools/golden.jac -- --dump D  # write each lowered module to D/
                                                                    # (for reviewing a lowering diff)
    jac run --no-serve bench/batching/tools/golden.jac -- --dump D --batch   # same, with SIGIL_BATCH=1

The batching work promises that with batching off, `transpile_ir` emits exactly
what `chris` emits. A golden copy of every lowered module would be ~2k lines per
program, so the file stores one SHA-256 per program instead, plus the toolchain it
was recorded under. jac, Python and PyYAML all shape the output (pyembed, the
stdlib module list in envbind, YAML parsing), so a different toolchain makes the
hashes meaningless rather than wrong: the check says "re-record" instead of
reporting a diff.

Record ONLY from a checkout of `chris` (no batching code), so the hashes are the
reference the batching branches are held to. A program added later (a new
fixture) is recorded the same way: from `chris`, before the compiler changes.
"""

import os;
import sys;
import json;
import hashlib;
import subprocess;
import from programs { program_files, read_text, repo_root }
import from src.compiler.mechanical.compiler { transpile_ir }

# Every environment input the lowering reads, or will read once batching lands.
# Cleared while hashing so a developer shell cannot leak into the reference.
glob FLAG_ENV: list[str] = ["SIGIL_BATCH", "SIGIL_BATCH_K", "SIGIL_BATCH_LOG",
                            "SIGIL_BATCH_MAX_TOKENS", "SIGIL_SLOT_BUDGET"];

def golden_path() -> str {
    return os.path.join(repo_root(), "bench", "batching", "golden", "flag_off.json");
}

def _version_of(dist: str) -> str {
    try {
        import from importlib.metadata { version }
        return str(version(dist));
    } except Exception {
        return "";
    }
}

def toolchain() -> dict[str, str] {
    jacv = "";
    try {
        out = subprocess.run(["jac", "--version"], capture_output=True, text=True, timeout=60);
        jacv = str(out.stdout).strip().split("\n")[0];
    } except Exception {
        jacv = "";
    }
    if not jacv { jacv = "jaclang " + _version_of("jaclang"); }
    import yaml;
    return {"jac": jacv, "python": sys.version.split()[0], "pyyaml": str(yaml.__version__)};
}

# {rel path: sha256 of transpile_ir(text, stem)} with every flag cleared.
def flag_off_hashes() -> dict[str, str] {
    saved: dict[str, str] = {};
    for k in FLAG_ENV {
        if k in os.environ {
            saved[k] = str(os.environ[k]);
            del os.environ[k];
        }
    }
    out: dict[str, str] = {};
    try {
        for p in program_files() {
            src = transpile_ir(read_text(p["path"]), p["name"]);
            out[p["rel"]] = hashlib.sha256(src.encode("utf-8")).hexdigest();
        }
    } finally {
        for (k, v) in saved.items() { os.environ[k] = v; }
    }
    return out;
}

def load_golden() -> dict[str, any] {
    path = golden_path();
    if not os.path.exists(path) { return {}; }
    with open(path, encoding="utf-8") as fh {
        return dict(json.load(fh));
    }
}

# Problems comparing `now` against the recorded file ([] = byte-identical).
def compare(now: dict[str, str], gold: dict[str, any]) -> list[str] {
    if not gold { return ["no golden file at " + golden_path() + " (record it on chris with --write)"]; }
    probs: list[str] = [];
    rec_tc = dict(gold.get("toolchain") or {});
    cur_tc = toolchain();
    if rec_tc != cur_tc {
        return ["toolchain changed (recorded " + json.dumps(rec_tc, sort_keys=True) + ", now "
                + json.dumps(cur_tc, sort_keys=True) + "): re-record on chris with --write"];
    }
    hashes = dict(gold.get("hashes") or {});
    for (rel, h) in now.items() {
        if rel not in hashes {
            probs.append(rel + ": no recorded hash (record it from chris before changing the compiler)");
        } elif hashes[rel] != h {
            probs.append(rel + ": lowering changed with batching off (recorded " + str(hashes[rel])[:12] + ", now " + h[:12] + ")");
        }
    }
    for rel in hashes.keys() {
        if rel not in now { probs.append(rel + ": recorded but no longer in the program list"); }
    }
    return probs;
}

with entry:__main__ {
    # accept both `jac run golden.jac -- --write` and `jac run golden.jac --write`
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:];
    if "--dump" in args {
        # the lowered text itself, under the same cleared environment as the hashes
        dump_dir = os.path.abspath(args[args.index("--dump") + 1]);
        os.makedirs(dump_dir, exist_ok=True);
        saved_env: dict[str, str] = {};
        for k in FLAG_ENV {
            if k in os.environ { saved_env[k] = str(os.environ[k]); del os.environ[k]; }
        }
        # --batch: lower with batching ON (everything else still cleared)
        if "--batch" in args { os.environ["SIGIL_BATCH"] = "1"; }
        for p in program_files() {
            with open(os.path.join(dump_dir, p["name"] + ".jac"), "w", encoding="utf-8") as fh {
                fh.write(transpile_ir(read_text(p["path"]), p["name"]));
            }
        }
        for (k, v) in saved_env.items() { os.environ[k] = v; }
        print("dumped " + str(len(program_files())) + " lowered modules -> " + dump_dir);
        sys.exit(0);
    }
    first = flag_off_hashes();
    second = flag_off_hashes();
    if first != second {
        print("NONDETERMINISTIC: two lowerings in one process differ for "
              + ", ".join([k for k in first.keys() if first[k] != second.get(k)]));
        sys.exit(2);
    }
    if "--write" in args {
        base = "";
        try {
            base = str(subprocess.run(["git", "-C", repo_root(), "rev-parse", "--short", "HEAD"],
                                      capture_output=True, text=True, timeout=60).stdout).strip();
        } except Exception {
            base = "";
        }
        doc = {"recorded_at_commit": base, "toolchain": toolchain(),
               "note": "sha256 of transpile_ir(<file>, <stem>) with SIGIL_BATCH*/SIGIL_SLOT_BUDGET unset; recorded from chris",
               "hashes": first};
        os.makedirs(os.path.dirname(golden_path()), exist_ok=True);
        with open(golden_path(), "w", encoding="utf-8") as fh {
            fh.write(json.dumps(doc, indent=2, sort_keys=True) + "\n");
        }
        print("recorded " + str(len(first)) + " hashes at " + base + " -> " + golden_path());
        sys.exit(0);
    }
    probs = compare(first, load_golden());
    for (rel, h) in first.items() { print(h[:16] + "  " + rel); }
    if probs {
        for p in probs { print("MISMATCH " + p); }
        sys.exit(1);
    }
    print("flag-off lowering byte-identical for " + str(len(first)) + " programs");
}
