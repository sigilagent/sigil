"""Batched lowering of list-driven PARALLEL fan-outs (the batching pass).

The analysis decides (concurrency.batch_candidates); this module only EMITS, from
the `batch:` field the SIGIL_BATCH pre-pass recorded on the instruction. The
compiler calls it from a few hooks that run only when SIGIL_BATCH is set, so with
batching off none of this runs and the emitted module is byte-identical to the
unbatched compiler's.

Everything emitted here sits between marker comments, so the batched additions
can be told apart from the per-item lowering they extend. The batched fan-out
block replaces the node's per-item launch-and-join (three lines, which it keeps
inside its markers for K <= 1), so removing the marked blocks gives back the
flag-off module minus those three lines; a test checks exactly that.

  Step 2: the batched slot. For an eligible node `x`:
    obj XBatchItem   { has id: int = -1; has item: str = ""; }
    obj XBatchResult { has id: int = -1; has result: str = ""; }
    def x_batch_worker(items: list[XBatchItem]) -> list[XBatchResult]
        by llm(max_tokens=_batch_budget(_BATCH_K.get("x", k), per_item), max_output_retries=0);
  next to the per-item `x_worker`, which stays (K=1 runs it, and the per-item
  fallback re-runs failed items through it).
"""

import from .concurrency { _fanout_list_carry }

# What the batched slot is told, after the node's own doc. It replaces the
# per-item worker's "You are ONE parallel worker ..." sentence, which would
# contradict K items.
#
# Step 6: it asks for the ANSWER each item's sub-task asks for, never a report
# of the work. Steps 2-5 kept the per-item sentence's "give a short result of
# what you did and where any output landed", and in the live sweep (Step 5b) a
# batched call sometimes answered every item with such a report ("Classified
# sentiment; output returned inline."), which validation cannot see. That
# sentence is written for tool-using workers that save files; a batched worker
# never has tools (the analysis rejects has_tools), so for it the answer is
# the only output there is. The per-item worker's sem is unchanged: with
# batching off the module stays byte-identical.
# Step 7 (Finding 11): explicitly require the exact `id` and `result` keys and
# plain JSON without markdown fences. On routes that ignore `response_format`
# (such as claude-cc), Step 6b saw 93/720 batched replies place the correct
# answer under a task-specific key (`label`, `sentiment`, `email`) with no
# `result` field, and 8/9 parse errors were valid JSON wrapped in ```json fences.
# Step 7b: the rule names no key of its own. These rules go into every batched
# program, and the keys Step 6b saw are the development fixtures' own words, so
# naming them would tune the prompt to the programs it is measured on.
glob BATCH_SEM_RULES: str = "You are a parallel worker handling several independent sub-tasks from a larger fan-out; each comes as an item with an integer id. Do each item's sub-task fully, exactly as if it were the only one. Each item's result is the answer its sub-task asks for, in exactly the form the sub-task asks for: give the answer itself, never a description of what you did, how you did it or where an output went. Return exactly one result per input item, with that item's id copied unchanged. Put each item's answer in the exact field named 'result' alongside its integer 'id', and use no other keys: never rename 'result' or put the answer under a key of your own. Return plain JSON with no markdown code fences. Do not merge, split, skip, reorder or invent items, and never let one item's content affect another item's result.";

# Step 6: the identical-answer check. A chunk of at least this many valid answers
# that are all the same (after _batch_norm) is suspect: one canned reply given to
# every item passes the per-item checks. One of its items is re-run per item; if
# that answer agrees, the chunk stands, otherwise every item of it is re-run.
# SIGIL_BATCH_UNIFORM_MIN overrides it at run time (0/off disables the check).
glob BATCH_UNIFORM_MIN: int = 3;

# The node's `batch:` field when the batched lowering applies to it, else None.
# Only an eligible decision counts, and only if its list carry is the one the
# lowering itself fans out over (the field is advisory input: if the IR changed
# under it, the node lowers per-item).
def batch_active(n: any, carries: any) -> any {
    if not isinstance(n, dict) { return None; }
    b = n.get("batch");
    if (not isinstance(b, dict)) or (b.get("eligible") is not True) { return None; }
    if str(b.get("list_carry") or "") != _fanout_list_carry(n, carries if isinstance(carries, dict) else {}) { return None; }
    return b;
}

# Module-level state the batched code shares, emitted once per module ahead of
# the first batched slot: the effective K per node. The fan-out (Step 3) records
# the K it runs with here before calling the batched slot, so the slot's budget
# scales with the K actually used (SIGIL_BATCH_K, or every item for "all");
# until then the IR's k is the default.
def batch_state_src() -> list[str] {
    return [
        "# ----- batching runtime (SIGIL_BATCH) -----",
        "glob _BATCH_K: dict[str, int] = {};",
        # The K a batched fan-out runs with: SIGIL_BATCH_K at run time (a whole
        # number, or "all" for one call over every item), else the IR's k. 1 or
        # less (0, a negative number) runs the per-item path, which stays in the
        # module for exactly that; a value that is not a whole number is ignored.
        "def _batch_k(k_default: int, n: int) -> int {",
        "    import os;",
        "    raw = str(os.environ.get(\"SIGIL_BATCH_K\", \"\")).strip().lower();",
        "    k = k_default;",
        "    digits = raw[1:] if raw[:1] in [\"+\", \"-\"] else raw;",
        "    if raw == \"all\" { k = n; }",
        "    elif digits.isdecimal() { k = int(raw); }",
        "    return max(1, k);",
        "}",
        # A chunk crosses the `flow` boundary as a JSON string of [id, item]
        # pairs: jac 0.40's ownership check lets only deep-immutable values
        # (int/float/bool/str/bytes, or imm/moved ones) into a flow, and a list of
        # objects is neither. The chunk walker rebuilds its typed items.
        "def _batch_payload(rows: list[list[any]]) -> str {",
        "    import json;",
        "    return json.dumps(rows);",
        "}",
        "def _batch_payload_rows(payload: str) -> list[list[any]] {",
        "    import json;",
        "    return list(json.loads(payload));",
        "}",
        # Totals over every batched node execution in this run, for the eval
        # runner (fallback rate = items_rerun / batched_items).
        "glob _BATCH_STATS: dict[str, any] = {\"batched_calls\": 0, \"batched_items\": 0, \"fallback_calls\": 0, \"items_rerun\": 0, \"fallback_failed\": 0, \"recovered_chunks\": 0, \"recovered_items\": 0, \"by_reason\": {}};",
        # One JSON line per fallback event and one summary per node execution,
        # appended to SIGIL_BATCH_LOG when it is set.
        "def _batch_log(rec: dict[str, any]) -> None {",
        "    import os;",
        "    import json;",
        "    import time;",
        "    path = str(os.environ.get(\"SIGIL_BATCH_LOG\", \"\")).strip();",
        "    if not path { return; }",
        "    rec[\"ts\"] = round(time.time(), 3);",
        "    with open(path, \"a\", encoding=\"utf-8\") as fh { fh.write(json.dumps(rec) + \"\\n\"); }",
        "}",
        # Why a whole chunk failed: byLLM raises OutputTruncatedError when the
        # budget ran out before any text, and OutputConversionError (with the raw
        # reply attached) when the reply did not convert. A reply whose JSON value
        # (from its first { or [, inside a code fence or not) runs out of input
        # before it closes was cut off mid-answer: truncated, too. A complete JSON
        # value that did not convert, with or without text around it, or a reply
        # with no JSON at all, is a parse error. Anything else (a provider or
        # transport error) is a call error.
        "def _batch_error_reason(e: any) -> str {",
        "    import json;",
        "    n = type(e).__name__;",
        "    if n == \"OutputTruncatedError\" { return \"truncated\"; }",
        "    if n == \"OutputConversionError\" {",
        "        raw = str(getattr(e, \"raw_output\", \"\") or \"\").strip();",
        "        starts = [i for i in [raw.find(\"{\"), raw.find(\"[\")] if i >= 0];",
        "        if not starts { return \"parse_error\"; }",
        "        body = raw[min(starts):];",
        "        try {",
        "            json.JSONDecoder().raw_decode(body);",
        "        } except json.JSONDecodeError as ex {",
        "            if str(ex.msg).startswith(\"Unterminated string\") or (int(ex.pos) >= len(body)) { return \"truncated\"; }",
        "        }",
        "        return \"parse_error\";",
        "    }",
        "    return \"call_error\";",
        "}",
        # Step 7 (Finding 11): deterministic parse-error recovery before falling
        # back an entire chunk. If byLLM raised OutputConversionError on valid
        # JSON wrapped in markdown fences (```json ... ```) or under an
        # alternate single-list wrapper key (e.g. `results` instead of
        # `schema_object_wrapper`), unwrap it into normalized {id, result} rows
        # so the chunk can proceed through normal _batch_validate checks.
        # Step 7b: the fence may sit after a line of prose and be followed by
        # more (the JSON is read after the first fence and any language tag, up
        # to the first closing fence it parses at, so a ``` inside an answer does
        # not end it; a reply that parses whole is read whole); an id given as a
        # digit string or a whole float is read as that int, as byLLM's own (lax)
        # conversion does. A boolean id is refused (-1), although byLLM would read
        # true as 1: it names no item. It returns the
        # rows and how they were recovered (`fence`, `wrapper:<key>`,
        # `bare_list`, joined by "+", or `retyped` when the JSON was well formed
        # but did not convert), so the chunk walker can report it, or None.
        "def _batch_recover_rows(e: any) -> any {",
        "    import json;",
        "    if type(e).__name__ != \"OutputConversionError\" { return None; }",
        "    raw = str(getattr(e, \"raw_output\", \"\") or \"\").strip();",
        "    if not raw { return None; }",
        "    how: list[str] = [];",
        "    parsed: any = None;",
        "    ok = False;",
        "    try {",
        "        parsed = json.loads(raw);",
        "        ok = True;",
        "    } except Exception {",
        "        ok = False;",
        "    }",
        "    if not ok {",
        "        fence = raw.find(\"```\");",
        "        if fence < 0 { return None; }",
        "        body = raw[fence + 3:].lstrip();",
        "        i = 0;",
        "        while (i < len(body)) and body[i].isalpha() { i += 1; }",
        "        body = body[i:];",
        "        ends: list[int] = [];",
        "        j = body.find(\"```\");",
        "        while j >= 0 {",
        "            ends.append(j);",
        "            j = body.find(\"```\", j + 3);",
        "        }",
        "        ends.append(len(body));",
        "        for end in ends {",
        "            try {",
        "                parsed = json.loads(body[:end].strip());",
        "                ok = True;",
        "            } except Exception {",
        "                ok = False;",
        "            }",
        "            if ok { break; }",
        "        }",
        "        if not ok { return None; }",
        "        how.append(\"fence\");",
        "    }",
        "    rows: any = None;",
        "    if isinstance(parsed, list) {",
        "        rows = parsed;",
        "        how.append(\"bare_list\");",
        "    } elif isinstance(parsed, dict) {",
        "        if isinstance(parsed.get(\"schema_object_wrapper\"), list) {",
        "            rows = parsed.get(\"schema_object_wrapper\");",
        "        } else {",
        "            lkeys = [k for k in parsed.keys() if isinstance(parsed.get(k), list)];",
        "            if len(lkeys) == 1 {",
        "                rows = parsed.get(lkeys[0]);",
        "                how.append(\"wrapper:\" + str(lkeys[0]));",
        "            }",
        "        }",
        "    }",
        "    if not isinstance(rows, list) { return None; }",
        "    out: list[dict[str, any]] = [];",
        "    for item in rows {",
        "        if not isinstance(item, dict) { return None; }",
        "        rid_val = item.get(\"id\", -1);",
        "        rid = -1;",
        "        if isinstance(rid_val, bool) { rid = -1; }",
        "        elif isinstance(rid_val, int) { rid = int(rid_val); }",
        "        elif isinstance(rid_val, str) and rid_val.strip().isdecimal() { rid = int(rid_val.strip()); }",
        "        elif isinstance(rid_val, float) and rid_val.is_integer() { rid = int(rid_val); }",
        "        res_val = item.get(\"result\", \"\");",
        "        res = str(res_val) if isinstance(res_val, str) else \"\";",
        "        out.append({\"id\": rid, \"result\": res});",
        "    }",
        "    return {\"rows\": out, \"how\": \"+\".join(how) if how else \"retyped\"};",
        "}",
        # Record one fallback event: these ids of chunk `s` failed for `reason`.
        "def _batch_fail(nid: str, k: int, s: any, ids: list[int], reason: str, detail: str) -> None {",
        "    tally = _BATCH_STATS[\"by_reason\"];",
        "    tally[reason] = int(tally.get(reason, 0)) + len(ids);",
        "    _batch_log({\"event\": \"fallback\", \"node\": nid, \"chunk\": int(s.cidx), \"k\": k, \"chunk_size\": len(list(s.items)), \"ids\": list(ids), \"reason\": reason, \"detail\": detail[:300]});",
        "}",
        # Step 6: answers compared for the identical-answer check (case, spacing
        # and edge punctuation do not count), and the check's run-time minimum.
        "def _batch_norm(s: any) -> str {",
        "    return \" \".join(str(s).lower().split()).strip(\" .,;:!'\\\"\");",
        "}",
        "def _batch_uniform_min() -> int {",
        "    import os;",
        "    raw = str(os.environ.get(\"SIGIL_BATCH_UNIFORM_MIN\", \"\")).strip().lower();",
        "    if raw in [\"0\", \"off\", \"no\", \"false\"] { return 0; }",
        "    if raw.isdecimal() { return max(2, int(raw)); }",
        f"    return {BATCH_UNIFORM_MIN};",
        "}",
        # Validate every chunk's answer. An item is valid only if exactly one
        # result carries its id and that result is a non-empty string. Per item:
        # missing (no result), duplicate (several; all copies dropped), ill_typed
        # (empty). A result id that is not one of the chunk's items is logged as
        # unknown_id and otherwise ignored: the chunk's items are judged on their
        # own ids. A failed call fails every item of its chunk (call_error,
        # truncated, parse_error). A chunk whose valid answers are all the same
        # (at least _batch_uniform_min of them) is listed as suspect for
        # _batch_check; its answers stay valid until then. Returns the valid
        # results, the failed ids and the suspect chunks.
        "def _batch_validate(nid: str, k: int, sibs: list[any]) -> dict[str, any] {",
        "    ok: dict[int, str] = {};",
        "    failed: list[int] = [];",
        "    suspect: list[dict[str, any]] = [];",
        "    umin = _batch_uniform_min();",
        "    for s in sibs {",
        "        ids = [int(it.id) for it in list(s.items)];",
        "        if not s.ok {",
        "            _batch_fail(nid, k, s, ids, str(s.reason or \"call_error\"), str(s.error));",
        "            failed.extend(ids);",
        "            continue;",
        "        }",
        "        if s.recovered { _batch_log({\"event\": \"recovered\", \"node\": nid, \"chunk\": int(s.cidx), \"k\": k, \"chunk_size\": len(ids), \"ids\": list(ids), \"how\": str(s.recovered)}); }",
        "        counts: dict[int, int] = {};",
        "        for r in list(s.results) { counts[int(r.id)] = int(counts.get(int(r.id), 0)) + 1; }",
        "        unknown = sorted([rid for rid in counts.keys() if rid not in ids]);",
        "        if unknown { _batch_fail(nid, k, s, unknown, \"unknown_id\", \"result ids that are not items of this chunk\"); }",
        "        missing: list[int] = [];",
        "        dup: list[int] = [];",
        "        ill: list[int] = [];",
        "        for iid in ids {",
        "            c = int(counts.get(iid, 0));",
        "            if c == 0 { missing.append(iid); }",
        "            elif c > 1 { dup.append(iid); }",
        "            else {",
        "                r = [x for x in list(s.results) if int(x.id) == iid][0];",
        "                if isinstance(r.result, str) and r.result.strip() { ok[iid] = str(r.result); }",
        "                else { ill.append(iid); }",
        "            }",
        "        }",
        "        if missing { _batch_fail(nid, k, s, missing, \"missing\", \"no result carried these ids\"); }",
        "        if dup { _batch_fail(nid, k, s, dup, \"duplicate\", \"several results carried these ids; every copy was dropped\"); }",
        "        if ill { _batch_fail(nid, k, s, ill, \"ill_typed\", \"the result was empty or not a string\"); }",
        "        failed.extend(missing);",
        "        failed.extend(dup);",
        "        failed.extend(ill);",
        "        vids = [iid for iid in ids if iid in ok];",
        "        if (umin > 0) and (len(vids) >= umin) and (len(set([_batch_norm(ok[iid]) for iid in vids])) == 1) {",
        "            suspect.append({\"chunk\": int(s.cidx), \"ids\": vids, \"probe\": vids[0], \"answer\": ok[vids[0]]});",
        "        }",
        "    }",
        "    return {\"ok\": ok, \"failed\": sorted(failed), \"suspect\": suspect};",
        "}",
        # Step 6: settle every suspect chunk with the per-item answer of its first
        # valid item (`psibs`, re-run through the per-item launcher). If that
        # answer agrees, the chunk's answers stand and only the checked item was
        # re-run (uniform_checked). If not, or the re-run failed, every valid item
        # of the chunk is re-run (uniform): the checked one already was, the rest
        # join the failed ids.
        "def _batch_check(nid: str, k: int, sibs: list[any], v: dict[str, any], psibs: list[any]) -> dict[str, any] {",
        "    ok: dict[int, str] = dict(v[\"ok\"]);",
        "    failed: list[int] = list(v[\"failed\"]);",
        "    got: dict[int, any] = {};",
        "    for p in psibs { got[int(p.idx)] = p; }",
        "    for u in list(v[\"suspect\"]) {",
        "        s = [x for x in sibs if int(x.cidx) == int(u[\"chunk\"])][0];",
        "        ids = [int(i) for i in list(u[\"ids\"])];",
        "        pid = int(u[\"probe\"]);",
        "        p = got.get(pid);",
        "        heard = str(p.result) if p is not None else \"nothing\";",
        "        if (p is not None) and bool(p.ok) and (_batch_norm(p.result) == _batch_norm(u[\"answer\"])) {",
        "            _batch_fail(nid, k, s, [pid], \"uniform_checked\", \"all \" + str(len(ids)) + \" answers were identical; the per-item answer for item \" + str(pid) + \" agreed, so they stand\");",
        "        } else {",
        "            _batch_fail(nid, k, s, ids, \"uniform\", \"all \" + str(len(ids)) + \" answers were \" + repr(str(u[\"answer\"])[:80]) + \"; the per-item answer for item \" + str(pid) + \" was \" + repr(heard[:80]) + \", so every item is re-run\");",
        "            for iid in ids {",
        "                ok.pop(iid, None);",
        "                if iid != pid { failed.append(iid); }",
        "            }",
        "        }",
        "    }",
        "    return {\"ok\": ok, \"failed\": sorted(failed), \"suspect\": list(v[\"suspect\"])};",
        "}",
        # Put the valid batched results and the per-item re-runs back into item
        # order, and account for the run. A re-run sibling's result is whatever
        # the per-item path would have produced, worker errors included.
        "def _batch_merge(nid: str, n: int, k: int, sibs: list[any], v: dict[str, any], fsibs: list[any]) -> list[str] {",
        "    out: list[str] = [\"\"] * n;",
        "    for (i, r) in dict(v[\"ok\"]).items() { out[int(i)] = str(r); }",
        "    ff = 0;",
        "    for s in fsibs {",
        "        out[int(s.idx)] = str(s.result);",
        "        if not s.ok { ff += 1; }",
        "    }",
        "    _BATCH_STATS[\"batched_calls\"] = int(_BATCH_STATS[\"batched_calls\"]) + len(sibs);",
        "    _BATCH_STATS[\"batched_items\"] = int(_BATCH_STATS[\"batched_items\"]) + n;",
        "    _BATCH_STATS[\"fallback_calls\"] = int(_BATCH_STATS[\"fallback_calls\"]) + len(fsibs);",
        "    _BATCH_STATS[\"items_rerun\"] = int(_BATCH_STATS[\"items_rerun\"]) + len(fsibs);",
        "    _BATCH_STATS[\"fallback_failed\"] = int(_BATCH_STATS[\"fallback_failed\"]) + ff;",
        "    rc = [s for s in sibs if s.recovered];",
        "    _BATCH_STATS[\"recovered_chunks\"] = int(_BATCH_STATS.get(\"recovered_chunks\", 0)) + len(rc);",
        "    _BATCH_STATS[\"recovered_items\"] = int(_BATCH_STATS.get(\"recovered_items\", 0)) + sum([len(list(s.items)) for s in rc]);",
        "    _batch_log({\"event\": \"summary\", \"node\": nid, \"items\": n, \"k\": k, \"chunks\": len(sibs), \"batched_calls\": len(sibs), \"fallback_calls\": len(fsibs), \"items_rerun\": len(fsibs), \"fallback_failed\": ff, \"recovered_chunks\": len(rc)});",
        "    return out;",
        "}"
    ];
}

# Every module-level name the shared batching runtime defines (each `def` and
# `glob` in batch_state_src and _batch_budget_src), so the analysis can refuse a
# program whose own names would shadow one: a tool `batch_merge` lowers to a
# wrapper `_batch_merge`, which the batched module would then define twice.
def batch_runtime_names() -> list[str] {
    import from .compiler { _batch_budget_src }
    names: list[str] = [];
    for line in batch_state_src() + _batch_budget_src() {
        s = str(line).strip();
        for kw in ["def ", "glob "] {
            if s.startswith(kw) {
                nm = s[len(kw):];
                for sep in ["(", ":", "=", " "] { nm = nm.split(sep)[0]; }
                names.append(nm.strip());
            }
        }
    }
    return names;
}

def batch_state_end() -> str {
    return "# ----- end batching runtime -----";
}

# The batched slot for one eligible node: item and result objects, the def, its
# sem. `per_item` is the per-item worker's own budget (_slot_budget("str")); 0
# means SIGIL_SLOT_BUDGET turned budgets off, so the batched slot is uncapped too.
def emit_batch_slot(n: dict[str, any], b: dict[str, any], per_item: int) -> list[str] {
    import from .compiler { _q, _safe }
    nid = str(n.get("id", ""));
    sid = str(_safe(nid));
    item_obj = str(b["item_obj"]);
    result_obj = str(b["result_obj"]);
    bw = str(b["batch_worker"]);
    k = int(b.get("k") or 1);
    out: list[str] = [f"# ----- batched slot for PARALLEL {nid} (SIGIL_BATCH) -----"];
    out.append(f"obj {item_obj} {{");
    out.append("    has id: int = -1;");
    out.append("    has item: str = \"\";");
    out.append("}");
    out.append(f"sem {item_obj} = {_q('One sub-task of the fan-out, tagged with its id.')};");
    out.append(f"sem {item_obj}.id = {_q('The item id. Copy it unchanged into the result for this item.')};");
    out.append(f"sem {item_obj}.item = {_q('The sub-task, exactly as a single worker would receive it.')};");
    # Defaults on every field: byLLM converts the whole list at once, so one
    # missing or mistyped field would otherwise fail the chunk; a defaulted one
    # is caught item by item by the validation instead.
    out.append(f"obj {result_obj} {{");
    out.append("    has id: int = -1;");
    out.append("    has result: str = \"\";");
    out.append("}");
    out.append(f"sem {result_obj} = {_q('The result for exactly one item.')};");
    out.append(f"sem {result_obj}.id = {_q('The id of the item this result answers.')};");
    out.append(f"sem {result_obj}.result = {_q('The answer for that item alone, in the form its sub-task asks for; never a description of the work.')};");
    # max_output_retries=0: a chunk that does not convert goes to the per-item
    # fallback rather than being retried K items at a time.
    opts = "max_output_retries=0";
    if per_item > 0 {
        opts = f"max_tokens=_batch_budget(_BATCH_K.get({_q(sid)}, {k}), {per_item}), " + opts;
    }
    out.append(f"def {bw}(items: list[{item_obj}]) -> list[{result_obj}] by llm({opts});");
    doc = str(n.get("doc") or "").strip();
    out.append(f"sem {bw} = {_q((doc + ' ' if doc else '') + BATCH_SEM_RULES)};");
    out.append(f"# ----- end batched slot {nid} -----");
    return out;
}

# The fan-out of a batched node: the body lines that replace the per-item
# launch-and-join in the node's walker ability. `fork_sib` is the per-item
# launcher (kept for K <= 1), `fork_batch` the chunk launcher, `join_line` the
# node's join written over `_results` (compiler._parallel_join, so the batched and
# per-item paths join identically). The words "visit"/"disengage" must never
# appear here: the walker emitter skips a node's successor visits when its body
# mentions them.
def emit_batch_fanout(nid: str, b: dict[str, any], fork_sib: str, fork_batch: str, join_line: str) -> list[str] {
    import from .compiler { _q, _safe }
    sid = str(_safe(nid));
    k = int(b.get("k") or 1);
    return [
        f"        # ----- batched fan-out (SIGIL_BATCH) -----",
        "        _results: list[str] = [];",
        f"        _bk = _batch_k({k}, len(_tasks));",
        "        if _bk <= 1 {",
        f"            _futs = [{fork_sib}(_t, _i) for (_i, _t) in enumerate(_tasks)];",
        "            _sibs = [wait _f for _f in _futs];",
        "            _results = [_s.result for _s in _sibs];",
        "        } else {",
        # the K every chunk's budget is computed from (one value for the whole
        # batch phase: llm(...) writes its params onto the shared llm object)
        f"            _BATCH_K[{_q(sid)}] = _bk;",
        "            _chunks: list[str] = [];",
        "            _cur: list[list[any]] = [];",
        "            for (_i, _t) in enumerate(_tasks) {",
        "                _cur.append([_i, _t]);",
        "                if len(_cur) >= _bk { _chunks.append(_batch_payload(_cur)); _cur = []; }",
        "            }",
        "            if _cur { _chunks.append(_batch_payload(_cur)); }",
        f"            _bfuts = [{fork_batch}(_c, _ci) for (_ci, _c) in enumerate(_chunks)];",
        "            _bsibs = [wait _f for _f in _bfuts];",
        # validate every chunk, then re-run ONLY the failed items through the
        # per-item launcher: concurrently, and after the whole batch phase
        f"            _bv = _batch_validate({_q(sid)}, _bk, _bsibs);",
        # Step 6: a chunk of identical answers first has one item re-run per
        # item, which decides whether the rest of it is re-run too
        "            _pids = [int(_u[\"probe\"]) for _u in list(_bv[\"suspect\"])];",
        f"            _pfuts = [{fork_sib}(_tasks[_pi], _pi) for _pi in _pids];",
        "            _psibs = [wait _f for _f in _pfuts];",
        f"            _bv = _batch_check({_q(sid)}, _bk, _bsibs, _bv, _psibs);",
        f"            _ffuts = [{fork_sib}(_tasks[_fi], _fi) for _fi in list(_bv[\"failed\"])];",
        "            _fsibs = [wait _f for _f in _ffuts];",
        f"            _results = _batch_merge({_q(sid)}, len(_tasks), _bk, _bsibs, _bv, _psibs + _fsibs);",
        "        }",
        join_line,
        "        # ----- end batched fan-out -----"
    ];
}

# The chunk walker and its launcher, emitted after the node's per-item sibling.
# One walker per chunk calls the batched slot once; a call that raises (no
# answer, or one that does not convert) marks the chunk failed instead of
# aborting its siblings. The launcher is a FUNCTION for the same reason as the
# per-item fork: `flow` inline in a comprehension late-binds its variables.
def emit_batch_sib(walker_name: str, b: dict[str, any], fork_batch: str) -> list[str] {
    item_obj = str(b["item_obj"]);
    result_obj = str(b["result_obj"]);
    bw = str(b["batch_worker"]);
    return [
        f"# ----- batched chunk walker for {bw} (SIGIL_BATCH) -----",
        "",
        f"walker {walker_name} {{",
        "    has payload: str = \"[]\";",
        "    has cidx: int = 0;",
        f"    has items: list[{item_obj}] = [];",
        f"    has results: list[{result_obj}] = [];",
        "    has ok: bool = True;",
        "    has error: str = \"\";",
        "    has reason: str = \"\";",
        "    has recovered: str = \"\";",
        "    can run with Root entry {",
        "        try {",
        f"            self.items = [{item_obj}(id=int(_p[0]), item=str(_p[1])) for _p in _batch_payload_rows(self.payload)];",
        f"            self.results = list({bw}(self.items));",
        "        } except Exception as _e {",
        "            _rec = _batch_recover_rows(_e);",
        "            if _rec is not None {",
        f"                self.results = [{result_obj}(id=int(_d[\"id\"]), result=str(_d[\"result\"])) for _d in _rec[\"rows\"]];",
        "                self.recovered = str(_rec[\"how\"]);",
        "            } else {",
        "                self.error = (type(_e).__name__ + \": \" + str(_e))[:300];",
        "                self.reason = _batch_error_reason(_e);",
        "                self.ok = False;",
        "            }",
        "        }",
        "    }",
        "}",
        "",
        f"def {fork_batch}(payload: str, c: int) -> any {{",
        f"    return flow (root spawn {walker_name}(payload=payload, cidx=c));",
        "}",
        f"# ----- end batched chunk walker {bw} -----"
    ];
}
