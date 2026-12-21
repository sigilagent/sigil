"""Reading an AG-IR document — the one place that decides what "parses".

The AG-IR is authored YAML, and authored YAML is not always strict YAML. Three
things routinely arrive that `yaml.safe_load` rejects outright:

  · a markdown code fence, because chat models fence YAML by default;
  · a flow map with unquoted values — `{ type: list[str], role: input }` — where
    the `[` opens a flow sequence YAML never sees closed;
  · a plain scalar carrying its own colon, e.g. `doc: Title : <title>`, which
    reads as an illegal nested mapping.

Each of those used to crash a whole compile to an empty module, so the mechanical
back-end grew a relaxer and a second-chance quoter. They live HERE rather than in
the compiler because the Observatory reads the same documents to draw them: a
viewer that parsed differently from the compiler would render a graph the compiler
never built, and the disagreement would show up as "the UI is wrong" rather than
as the drift it is.

It is also where a document becomes the paper's AIS (sigil_ais.canonicalize_ais):
legacy mnemonics and model-owned executable/control forms are rewritten on read,
so no consumer ever branches on which vocabulary the author used.

This module is a near-leaf — `re`, `yaml` and the AIS vocabulary, nothing else of
Sigil's. That is what lets the compiler and the runtime both import it without
either importing the other.
"""

import re;
import yaml;

def _j(sep: str, items: any) -> str;

def _relax_line(line: str) -> str;

def relax(text: str) -> str;

def quote_colon_scalars(text: str) -> str;

def split_document(text: str) -> list[any];

def load_agir(text: str) -> dict[str, any];

class _BlockDumper(yaml.SafeDumper) {}

def _block_str(dumper: any, data: any) -> any;

with entry {
    yaml.add_representer(str, _block_str, Dumper=_BlockDumper);
}

def dump_agir(ir: any, block_scalars: bool = True) -> str;

def strict_parses(text: str) -> bool;
