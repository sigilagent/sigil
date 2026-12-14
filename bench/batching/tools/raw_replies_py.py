"""What the batched calls of a live sweep actually returned: raw_replies.md.

    python3 -I bench/batching/tools/raw_replies_py.py <sweep_dir> [cache_runs_dir]

Every live run records each model call through sigil_observe in
<workdir>/obs.jsonl: tokens, and the first 600 characters of the reply text
(`content`) with its full length (`content_len`). The workdirs live in the local
cache (default ~/.cache/sigil-batching/runs/), not in the repo; each holds the
run's spec.json, whose `out` names the per-run JSON in <sweep_dir>/runs/, and
the run's fallback log (batch_log.jsonl). A workdir belongs to this sweep when
its `out` is in <sweep_dir>/runs/, or, failing that, in a directory with the same
trailing `results/<sweep>/runs` path (a sweep run from another checkout, such as
a temporary worktree, or a copied one).

For every batched run of the sweep this reads its calls and reports:

  1. the shape (keys) of each batched reply's first item, per program and K. `result` is
     the field the batched slot declares: a reply without it converts to the
     default "" and the validator rejects the item as ill_typed; a reply with it
     and another key (`label`, `email`, ...) put the answer under that key and
     usually a report of the work under `result`;
  2. for each whole-chunk ill_typed event, the keys its chunk's reply used;
  3. reply size against completion tokens, for batched and per-item calls.

A call counts as batched when its reply text opens a JSON value (`{` or `[`),
read after the first ```` ``` ```` fence and its language tag when the reply has
one (prose may come before it), as the runtime's parse recovery reads it: the
per-item worker returns a bare string. (Fenced replies fail to convert; since
Step 7 the runtime recovers their JSON, and they are batched replies either way,
classified like the others.) The chunk a reply answers is found
from the first item id in it (ids are global item indices), which is enough to
tie a reply to its chunk's fallback events.

Run with the system python3: standard library only.
"""

import json
import os
import re
import sys
from collections import Counter, defaultdict

FIRST_ITEM = re.compile(r'\{[^{}]*"id"\s*:\s*(-?\d+)[^{}]*\}?')
KEY = re.compile(r'"([A-Za-z_][A-Za-z0-9_]*)"\s*:')


def k_order(k):
    s = str(k).strip().lower()
    return 10 ** 9 if s == "all" else (int(s) if s.isdigit() else 10 ** 9 - 1)


def reply_key(text):
    """(first item id, "id+key+..." of the first item object) from a batched reply, or (None, why).

    The keys are listed in a fixed order (`id`, then `result` if present, then
    the rest sorted), so one key set has one spelling.
    """
    m = FIRST_ITEM.search(text)
    if not m:
        return None, "(no item with an id)"
    ks = [k for k in KEY.findall(m.group(0)) if k != "id"]
    rest = sorted(set(k for k in ks if k != "result"))
    return int(m.group(1)), "+".join(["id"] + (["result"] if "result" in ks else []) + rest)


def unfence(text):
    """The reply text after its first ``` fence and language tag, if it has one."""
    i = text.find("```")
    if i < 0:
        return text.lstrip()
    t = text[i + 3:].lstrip()
    j = 0
    while j < len(t) and t[j].isalpha():
        j += 1
    return t[j:].lstrip()


def _tail(path, n=3):
    """The last n components of a directory path: results/<sweep>/runs."""
    return os.path.normpath(path).split(os.sep)[-n:]


def load_workdirs(sweep_dir, cache):
    """{run JSON basename: workdir} for the runs of this sweep.

    A workdir whose `out` is in <sweep_dir>/runs/ wins; otherwise one whose `out`
    directory ends in the same results/<sweep>/runs (the newest, if several do).
    """
    want = os.path.join(os.path.abspath(sweep_dir), "runs")
    out = {}
    by_tail = {}
    for name in sorted(os.listdir(cache)):
        wd = os.path.join(cache, name)
        sp = os.path.join(wd, "spec.json")
        if not os.path.isfile(sp):
            continue
        try:
            spec = json.load(open(sp, encoding="utf-8"))
        except (OSError, ValueError):
            continue
        o = str(spec.get("out") or "")
        d = os.path.dirname(os.path.abspath(o))
        if d == want:
            out[os.path.basename(o)] = wd
        elif o and _tail(d) == _tail(want):
            prev = by_tail.get(os.path.basename(o))
            if prev is None or os.path.getmtime(sp) >= os.path.getmtime(os.path.join(prev, "spec.json")):
                by_tail[os.path.basename(o)] = wd
    for base, wd in by_tail.items():
        out.setdefault(base, wd)
    return out


def read_jsonl(path):
    if not os.path.exists(path):
        return []
    rows = []
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if line:
            try:
                rows.append(json.loads(line))
            except ValueError:
                pass
    return rows


def main(argv):
    if len(argv) < 2:
        print(__doc__.strip().splitlines()[2].strip())
        return 2
    sweep_dir = argv[1]
    cache = argv[2] if len(argv) > 2 else os.path.expanduser("~/.cache/sigil-batching/runs")
    wds = load_workdirs(sweep_dir, cache)
    keys = defaultdict(Counter)        # (program, k) -> key -> batched replies
    ill_keys = defaultdict(Counter)    # (program, k) -> key -> whole-chunk ill_typed events
    size = defaultdict(lambda: [0, 0, 0])   # kind -> [calls, chars, completion tokens]
    runs = matched = calls_mismatch = 0
    examples = {}
    for base in sorted(wds):
        run_json = os.path.join(sweep_dir, "runs", base)
        if not os.path.exists(run_json):
            continue
        d = json.load(open(run_json, encoding="utf-8"))
        k = str(d.get("k"))
        prog = str(d.get("fixture"))
        runs += 1
        wd = wds[base]
        obs = read_jsonl(os.path.join(wd, "obs.jsonl"))
        replies = {}   # first id -> key
        n_batched = 0
        for r in obs:
            text = str(r.get("content") or "")
            body = unfence(text)
            kind = "batched" if body[:1] in ("{", "[") else "per-item"
            s = size[kind]
            s[0] += 1
            s[1] += int(r.get("content_len") or len(text))
            s[2] += int(r.get("completion_tokens") or 0)
            if kind != "batched":
                continue
            n_batched += 1
            fid, key = reply_key(body)
            keys[(prog, k)][key] += 1
            if key not in examples and key != "id+result":
                examples[key] = (base, text[:200])
            if fid is not None:
                replies[fid] = key
        stats = ((d.get("batch") or {}).get("stats") or {})
        if k != "1" and int(stats.get("batched_calls") or 0) != n_batched:
            calls_mismatch += 1
        for e in read_jsonl(os.path.join(wd, "batch_log.jsonl")):
            if e.get("event") != "fallback" or e.get("reason") != "ill_typed":
                continue
            ids = [int(x) for x in e.get("ids") or []]
            whole = len(ids) == int(e.get("chunk_size") or -1)
            if not whole:
                ill_keys[(prog, k)]["(part of a chunk)"] += 1
                continue
            first = min(ids)
            ill_keys[(prog, k)][replies.get(first, "(reply not found)")] += 1
            matched += 1

    md = ["# Raw batched replies: %s" % os.path.basename(os.path.normpath(sweep_dir)), "",
          "From each run's `obs.jsonl` (first 600 characters of every reply) in the local cache `%s`. "
          "%d runs found. Batched calls whose count differs from the run's own `_BATCH_STATS`: %d." % (
              cache.replace(os.path.expanduser("~"), "~"), runs, calls_mismatch), ""]
    md += ["## 1. The shape of each batched reply's first item", "",
           "- **declared:** `id` + `result` only, the shape the batched slot asks for.",
           "- **`result` + extra keys:** the reply added fields of its own. Usually either the answer is under "
           "`result` and a report of the work in the extra field (`note`, `output`, `landed`, ...), or the answer "
           "is in the extra field (`label`, `sentiment`, `email`) and `result` holds the report.",
           "- **no `result`:** the answer went under another key only. Conversion fills the default `\"\"`, and the "
           "validator rejects every item of the chunk as ill_typed.", ""]
    md.append("| program | K | batched replies | declared | `result` + extra keys | no `result` | extra keys seen |")
    md.append("|---|---|---|---|---|---|---|")
    for key in sorted(keys, key=lambda pk: (pk[0], k_order(pk[1]))):
        c = keys[key]
        decl = c.get("id+result", 0)
        plus = sum(v for x, v in c.items() if x.startswith("id+result+"))
        extra = Counter()
        for x, v in c.items():
            for part in x.split("+")[1:]:
                if part != "result":
                    extra[part] += v
        md.append("| %s | %s | %d | %d | %d | %d | %s |" % (
            key[0], key[1], sum(c.values()), decl, plus, sum(c.values()) - decl - plus,
            ", ".join("`%s` %d" % (x, v) for x, v in extra.most_common()) or "–"))
    md.append("")
    if examples:
        md.append("One example per shape (first 200 characters):")
        md.append("")
        for key, (base, text) in sorted(examples.items()):
            md.append("- `%s` (%s): `%s`" % (key, base, text.replace("`", "'")))
        md.append("")
    md += ["## 2. Whole-chunk ill_typed events, by the shape of their reply", ""]
    if not ill_keys:
        md.append("None.")
    else:
        md.append("| program | K | events | shapes |")
        md.append("|---|---|---|---|")
        for key in sorted(ill_keys, key=lambda pk: (pk[0], k_order(pk[1]))):
            c = ill_keys[key]
            md.append("| %s | %s | %d | %s |" % (key[0], key[1], sum(c.values()),
                                               ", ".join("`%s` %d" % (x, v) for x, v in c.most_common())))
    md.append("")
    md += ["## 3. Reply size against completion tokens", "",
           "| calls | count | reply characters | completion tokens | characters per completion token |",
           "|---|---|---|---|---|"]
    for kind in ("per-item", "batched"):
        n, ch, ct = size[kind]
        md.append("| %s | %d | %d | %d | %s |" % (kind, n, ch, ct, ("%.2f" % (ch / ct)) if ct else "–"))
    md.append("")
    out = os.path.join(sweep_dir, "raw_replies.md")
    with open(out, "w", encoding="utf-8") as fh:
        fh.write("\n".join(md))
    print("wrote " + out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
