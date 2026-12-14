"""The AG-IR programs the batching bench works over, in one fixed order.

Every bench tool (the extract_concurrency report, the flag-off golden hashes, the
flag-off test) walks the same list, so a program added here is covered by all of
them at once:

  cookbook   docs/reference/agir-cookbook/*.agir (via cookbook_files, the list
             the cookbook compile test already uses)
  example    examples/*/*.agir  (csv-clean, writing-plans)
  fixture    bench/batching/fixtures/*.agir (our development fixtures)

The ejected `.jac` files under examples/ are NOT inputs: they are artifacts of
whatever compiler produced them (csv-clean.jac predates the current lowering), so
the flag-off reference is always today's transpile of the `.agir`.
"""

import os;
import glob;
import from src.compiler.mechanical.cookbook { cookbook_files }

def repo_root() -> str {
    # this file: bench/batching/tools/ -> the repo root is three up
    here = os.path.dirname(os.path.abspath(__file__));
    return os.path.abspath(os.path.join(here, "..", "..", ".."));
}

def fixtures_dir() -> str {
    return os.path.join(repo_root(), "bench", "batching", "fixtures");
}

# [{name, kind, path, rel}] in a stable order: cookbook, examples, fixtures.
def program_files() -> list[dict[str, str]] {
    base = repo_root();
    out: list[dict[str, str]] = [];
    for f in cookbook_files() {
        out.append({"name": os.path.splitext(os.path.basename(f))[0], "kind": "cookbook",
                    "path": f, "rel": os.path.relpath(f, base)});
    }
    for f in sorted(`glob.glob(os.path.join(base, "examples", "*", "*.agir"))) {
        out.append({"name": os.path.splitext(os.path.basename(f))[0], "kind": "example",
                    "path": f, "rel": os.path.relpath(f, base)});
    }
    for f in sorted(`glob.glob(os.path.join(fixtures_dir(), "*.agir"))) {
        out.append({"name": os.path.splitext(os.path.basename(f))[0], "kind": "fixture",
                    "path": f, "rel": os.path.relpath(f, base)});
    }
    return out;
}

def read_text(path: str) -> str {
    with open(path, encoding="utf-8") as fh {
        return fh.read();
    }
}
