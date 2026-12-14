"""Scenario: every batched failure mode is caught, logged, and repaired per item.

One batched list fan-out, N = 10 items at K = 4 (chunks [0-3], [4-7], [8-9]),
run against a KeyedMock that breaks EVERY chunk's reply in one way per mode. The
per-item worker echoes its item, so a correct run always ends with
["echo:item-00", ..., "echo:item-09"]. For each mode it checks that

  * the final output equals the expected per-item outputs, in item order;
  * the per-item worker is called exactly once per failed item (and the batched
    slot exactly once per chunk);
  * SIGIL_BATCH_LOG holds exactly the expected fallback records (node, chunk, k,
    ids, reason) and one summary record with the right totals;
  * _BATCH_STATS (the per-run totals the eval runner reads) moves by the same.

    mode               reply of each chunk                        reason       failed ids
    valid              one echo per item                          -            none
    missing            last result dropped                        missing      3, 7, 9
    duplicate          first result repeated                      duplicate    0, 4, 8
    unknown_extra      an extra result with id 9000+first         unknown_id   none (logged only)
    unknown_swap       first result's id replaced by 9000+id      missing +    0, 4, 8
                                                                  unknown_id
    ill_typed          first result is blank                      ill_typed    0, 4, 8
    call_error         the call raises                            call_error   all 10
    parse_error        prose instead of JSON                      parse_error  all 10
    truncated_empty    no text, finish_reason "length"            truncated    all 10
    truncated_partial  JSON cut off mid-value                     truncated    all 10
    truncated_brace    JSON cut off right after a closing }       truncated    all 10
    truncated_fenced   a ```json fence, cut off mid-value         truncated    all 10
    json_then_prose    complete JSON (no result key), then prose  parse_error  all 10

Step 7 (Finding 11) adds parse recovery: a reply that fails to convert but holds
well-formed JSON is unpacked by _batch_recover_rows and validated item by item.
Step 7b logs each recovered chunk ("recovered" record, with how) and counts it
in _BATCH_STATS (recovered_chunks/recovered_items) and the summary record.

    mode               reply of each chunk                        recovered as     failed ids
    fenced_json        ```json fence around the reply             fence            none
    wrapper_results    list under "results"                       wrapper:results  none
    fenced_missing     fenced, last result dropped                fence            3, 7, 9 (missing)
    fenced_prose       a line of prose, the fence, more prose     fence            none
    fenced_inline      ```json{...}``` on one line                fence            none
    fenced_str_ids     fenced, ids as digit strings               fence            none
    fenced_renamed     fenced, answer under "label", no result    fence            all 10 (ill_typed)

The audit before submission adds two cases where an answer holds ``` itself: a
fenced reply (the JSON is read up to the closing fence it parses at, not the
first ``` it meets) and an unfenced one (a reply that parses whole is read whole).

    fenced_backticks   fenced, each row has a "note" with ```      fence            none
    wrapper_backticks  unfenced, under "results", "note" with ```  wrapper:results  none

Step 6 adds the identical-answer check (SIGIL_BATCH_UNIFORM_MIN, default 3): a
chunk of at least that many valid answers that are all the same has its first
valid item re-run per item; if that answer agrees the chunk stands
(uniform_checked, 1 call), otherwise every valid item of it is re-run (uniform).

    case                 reply of each chunk / per-item     min  reason            calls  left canned
    uniform_canned       one canned line for every item     3    uniform 0-3, 4-7   8     8, 9 (chunk of 2)
    uniform_canned_min2  the same                           2    uniform, all 3    10     none
    uniform_off          the same                           0    -                  0     all
    uniform_missing      canned, last result dropped        3    missing 3, 7, 9 +  9     8 (1 valid answer)
                                                                 uniform 0-2, 4-6
    uniform_real         "same" / per-item also "same"      3    uniform_checked    2     - (all "same")
                                                                 0, 4

A last case makes the per-item re-run itself fail for one item: that item keeps
the per-item path's "spawn worker error" text and is counted as fallback_failed.

    jac run --no-serve src/compiler/mechanical/scenarios/batch_fallback.jac
"""

import os;
import sys;
import json;
import tempfile;
import importlib;
import from jaclang.byllm.lib { MockError, MockRawResponse }
import from src.compiler.mechanical.compiler { transpile_ir }
import from src.compiler.mechanical.scenarios.keyed_mock { KeyedMock }

glob PROBE_IR: str = """---
name: fallback_probe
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
  name: FallbackProbe
  carries:
    items:    { type: list[str], role: input }
    echoes:   { type: list[str], produced_by: echo_items }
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

glob MODE: dict[str, str] = {"batch": "valid", "item_fail": "", "item_reply": ""};

# a report of the work instead of an answer, given to every item (Step 5b's failure)
glob CANNED: str = "Echoed the item; output returned inline.";

def responder(slot: str, args: dict[str, any]) -> any {
    if slot.endswith("_batch_worker") {
        its = list(args.get("items") or []);
        rows = [{"id": int(it.id), "result": "echo:" + str(it.item)} for it in its];
        m = MODE["batch"];
        first = int(rows[0]["id"]) if rows else 0;
        if m == "missing" { rows = rows[:-1]; }
        elif m == "duplicate" { rows = rows + [dict(rows[0])]; }
        elif m == "unknown_extra" { rows = rows + [{"id": 9000 + first, "result": "echo:stray"}]; }
        elif m == "unknown_swap" { rows[0]["id"] = 9000 + first; }
        elif m == "ill_typed" { rows[0]["result"] = "   "; }
        elif m == "uniform_canned" { rows = [{"id": r["id"], "result": CANNED} for r in rows]; }
        elif m == "uniform_missing" { rows = [{"id": r["id"], "result": CANNED} for r in rows][:-1]; }
        elif m == "uniform_real" { rows = [{"id": r["id"], "result": "same"} for r in rows]; }
        elif m == "call_error" { return MockError(error=RuntimeError("provider unavailable")); }
        elif m == "parse_error" { return "Here are your results: they all look fine to me."; }
        elif m == "truncated_empty" { return MockRawResponse(content="", finish_reason="length"); }
        elif m == "truncated_partial" {
            return MockRawResponse(content="{\"schema_object_wrapper\": [{\"id\": " + str(first) + ", \"result\": \"echo:it",
                                   finish_reason="length");
        }
        elif m == "truncated_brace" {
            return MockRawResponse(content="{\"schema_object_wrapper\": [{\"id\": " + str(first) + ", \"result\": \"echo:item\"}",
                                   finish_reason="length");
        }
        elif m == "truncated_fenced" {
            return MockRawResponse(content="```json\n{\"schema_object_wrapper\": [{\"id\": " + str(first) + ", \"result\": \"echo:it",
                                   finish_reason="length");
        }
        elif m == "json_then_prose" {
            lrows = [{"id": r["id"], "label": r["result"]} for r in rows];
            return MockRawResponse(content=json.dumps({"answers": lrows, "count": len(lrows)}) + "\nHope this helps!", finish_reason="stop");
        }
        elif m == "fenced_backticks" {
            nrows = [{"id": r["id"], "result": r["result"], "note": "use ```code``` here"} for r in rows];
            return MockRawResponse(content="```json\n" + json.dumps({"schema_object_wrapper": nrows}) + "\n```", finish_reason="stop");
        }
        elif m == "wrapper_backticks" {
            nrows = [{"id": r["id"], "result": r["result"], "note": "use ```code``` here"} for r in rows];
            return MockRawResponse(content=json.dumps({"results": nrows}), finish_reason="stop");
        }
        elif m == "fenced_json" {
            return MockRawResponse(content="```json\n" + json.dumps({"schema_object_wrapper": rows}) + "\n```",
                                   finish_reason="stop");
        }
        elif m == "wrapper_results" {
            return MockRawResponse(content=json.dumps({"results": rows}), finish_reason="stop");
        }
        elif m == "fenced_missing" {
            return MockRawResponse(content="```json\n" + json.dumps({"schema_object_wrapper": rows[:-1]}) + "\n```",
                                   finish_reason="stop");
        }
        elif m == "fenced_prose" {
            return MockRawResponse(content="Here are the results:\n```json\n" + json.dumps({"schema_object_wrapper": rows})
                                   + "\n```\nEach item was handled on its own.", finish_reason="stop");
        }
        elif m == "fenced_inline" {
            return MockRawResponse(content="```json" + json.dumps({"schema_object_wrapper": rows}) + "```", finish_reason="stop");
        }
        elif m == "fenced_str_ids" {
            srows = [{"id": str(r["id"]), "result": r["result"]} for r in rows];
            return MockRawResponse(content="```json\n" + json.dumps({"schema_object_wrapper": srows}) + "\n```", finish_reason="stop");
        }
        elif m == "fenced_renamed" {
            lrows = [{"id": r["id"], "label": r["result"]} for r in rows];
            return MockRawResponse(content="```json\n" + json.dumps({"schema_object_wrapper": lrows}) + "\n```", finish_reason="stop");
        }
        return rows;
    }
    task = str(args.get("task", ""));
    if MODE["item_fail"] and (task == MODE["item_fail"]) { return MockError(error=RuntimeError("per-item worker down")); }
    if MODE["item_reply"] { return MODE["item_reply"]; }
    return "echo:" + task;
}

# (reason -> [(chunk, ids)], number of per-item fallback calls) per mode
glob EXPECT: dict[str, any] = {
    "valid": [{}, 0],
    "missing": [{"missing": [[0, [3]], [1, [7]], [2, [9]]]}, 3],
    "duplicate": [{"duplicate": [[0, [0]], [1, [4]], [2, [8]]]}, 3],
    "unknown_extra": [{"unknown_id": [[0, [9000]], [1, [9004]], [2, [9008]]]}, 0],
    "unknown_swap": [{"unknown_id": [[0, [9000]], [1, [9004]], [2, [9008]]], "missing": [[0, [0]], [1, [4]], [2, [8]]]}, 3],
    "ill_typed": [{"ill_typed": [[0, [0]], [1, [4]], [2, [8]]]}, 3],
    "call_error": [{"call_error": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "parse_error": [{"parse_error": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "truncated_empty": [{"truncated": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "truncated_partial": [{"truncated": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "truncated_brace": [{"truncated": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "truncated_fenced": [{"truncated": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "json_then_prose": [{"parse_error": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "fenced_json": [{}, 0],
    "wrapper_results": [{}, 0],
    "fenced_missing": [{"missing": [[0, [3]], [1, [7]], [2, [9]]]}, 3],
    "fenced_prose": [{}, 0],
    "fenced_inline": [{}, 0],
    "fenced_str_ids": [{}, 0],
    "fenced_renamed": [{"ill_typed": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10],
    "fenced_backticks": [{}, 0],
    "wrapper_backticks": [{}, 0]
};

# Step 7b: how each chunk of a mode is recovered ("" = no chunk is recovered)
glob RECOVERED: dict[str, str] = {
    "fenced_json": "fence", "wrapper_results": "wrapper:results", "fenced_missing": "fence",
    "fenced_prose": "fence", "fenced_inline": "fence", "fenced_str_ids": "fence", "fenced_renamed": "fence",
    "fenced_backticks": "fence", "wrapper_backticks": "wrapper:results"
};

# Step 6: [case, batch mode, per-item reply, SIGIL_BATCH_UNIFORM_MIN, reasons, fallback calls, items left canned]
glob UNIFORM_CASES: list[any] = [
    ["uniform_canned", "uniform_canned", "", "", {"uniform": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]]]}, 8, [8, 9]],
    ["uniform_canned_min2", "uniform_canned", "", "2", {"uniform": [[0, [0, 1, 2, 3]], [1, [4, 5, 6, 7]], [2, [8, 9]]]}, 10, []],
    ["uniform_off", "uniform_canned", "", "0", {}, 0, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]],
    ["uniform_missing", "uniform_missing", "", "", {"missing": [[0, [3]], [1, [7]], [2, [9]]], "uniform": [[0, [0, 1, 2]], [1, [4, 5, 6]]]}, 9, [8]],
    ["uniform_real", "uniform_real", "same", "", {"uniform_checked": [[0, [0]], [1, [4]]]}, 2, []]
];

def read_log(path: str) -> list[dict[str, any]] {
    if not os.path.exists(path) { return []; }
    with open(path, encoding="utf-8") as fh { return [dict(json.loads(l)) for l in fh if l.strip()]; }
}

# One case: run the probe once with the current MODE, then check the final output,
# the calls per slot, the fallback log and the _BATCH_STATS totals.
def run_case(mod: any, mode: str, items: list[str], want: list[str], reasons: dict[str, any], n_fb: int, log_path: str) -> None {
    if os.path.exists(log_path) { os.remove(log_path); }
    before = dict(mod._BATCH_STATS);
    m: any = KeyedMock(model_name="mockllm", responder=responder);
    mod.run("echo the items", m, "", {"items": items});
    with open("outputs.json", encoding="utf-8") as fh { outs = json.load(fh); }
    assert outs == want, mode + ": final output differs from the expected per-item outputs: " + str(outs)[:300];
    assert m.calls_by_slot.get("echo_items_batch_worker", 0) == 3, mode + ": batched calls " + str(m.calls_by_slot);
    assert m.calls_by_slot.get("echo_items_worker", 0) == n_fb, mode + ": per-item fallback calls " + str(m.calls_by_slot) + ", expected " + str(n_fb);
    recs = read_log(log_path);
    fb = [r for r in recs if r["event"] == "fallback"];
    got: dict[str, list[any]] = {};
    for r in fb {
        assert (r["node"], r["k"]) == ("echo_items", 4), r;
        if r["reason"] not in got { got[r["reason"]] = []; }
        got[r["reason"]].append([int(r["chunk"]), sorted([int(x) for x in r["ids"]])]);
    }
    for rs in got.keys() { got[rs] = sorted(got[rs]); }
    assert got == reasons, mode + ": fallback records " + json.dumps(got) + ", expected " + json.dumps(reasons);
    summ = [r for r in recs if r["event"] == "summary"];
    assert len(summ) == 1, mode + ": expected one summary record, got " + str(summ);
    sm = summ[0];
    assert (sm["items"], sm["k"], sm["chunks"], sm["batched_calls"]) == (10, 4, 3, 3), sm;
    assert (sm["fallback_calls"], sm["items_rerun"], sm["fallback_failed"]) == (n_fb, n_fb, 0), sm;
    after = dict(mod._BATCH_STATS);
    assert int(after["fallback_calls"]) - int(before["fallback_calls"]) == n_fb, mode + ": _BATCH_STATS fallback_calls";
    assert int(after["items_rerun"]) - int(before["items_rerun"]) == n_fb, mode + ": _BATCH_STATS items_rerun";
    assert int(after["batched_calls"]) - int(before["batched_calls"]) == 3, mode + ": _BATCH_STATS batched_calls";
    # Step 7b: a recovered chunk is logged (with how), counted, and not a fallback
    how = RECOVERED.get(mode, "");
    rec = sorted([[int(r["chunk"]), sorted([int(x) for x in r["ids"]]), str(r["how"])] for r in recs if r["event"] == "recovered"]);
    want_rec = [[0, [0, 1, 2, 3], how], [1, [4, 5, 6, 7], how], [2, [8, 9], how]] if how else [];
    assert rec == want_rec, mode + ": recovered records " + json.dumps(rec) + ", expected " + json.dumps(want_rec);
    n_rec = 3 if how else 0;
    assert int(sm.get("recovered_chunks", -1)) == n_rec, mode + ": summary recovered_chunks " + str(sm);
    assert int(after["recovered_chunks"]) - int(before["recovered_chunks"]) == n_rec, mode + ": _BATCH_STATS recovered_chunks";
    assert int(after["recovered_items"]) - int(before["recovered_items"]) == (10 if how else 0), mode + ": _BATCH_STATS recovered_items";
    # every item re-run is named by exactly one record (unknown_id names none of them)
    named = sum([len(x[1]) for (rs, lst) in got.items() if rs != "unknown_id" for x in lst]);
    assert named == n_fb, mode + ": records name " + str(named) + " re-run items, expected " + str(n_fb);
    print("batch_fallback: " + mode.ljust(19) + " output ok, " + str(n_fb).rjust(2) + " per-item fallback call(s), log "
          + (json.dumps(got) if got else "{} (no fallback)") + ((", recovered as " + how) if how else ""));
}

with entry:__main__ {
    os.environ["AGIR_TUI"] = "0";
    os.environ["SIGIL_BATCH"] = "1";
    src = transpile_ir(PROBE_IR, "fallback_probe");
    del os.environ["SIGIL_BATCH"];
    d = tempfile.mkdtemp(prefix="sigil_batch_fallback_");
    with open(os.path.join(d, "fallback_probe.jac"), "w", encoding="utf-8") as fh { fh.write(src); }
    os.chdir(d);
    sys.path.insert(0, d);
    mod = importlib.import_module("fallback_probe");
    os.environ["SIGIL_BATCH_K"] = "4";
    items = ["item-" + str(i).zfill(2) for i in range(10)];
    want = ["echo:" + x for x in items];
    log_path = os.path.join(d, "batch_log.jsonl");
    os.environ["SIGIL_BATCH_LOG"] = log_path;
    for mode in ["valid", "missing", "duplicate", "unknown_extra", "unknown_swap", "ill_typed",
                 "call_error", "parse_error", "truncated_empty", "truncated_partial",
                 "truncated_brace", "truncated_fenced", "json_then_prose",
                 "fenced_json", "wrapper_results", "fenced_missing",
                 "fenced_prose", "fenced_inline", "fenced_str_ids", "fenced_renamed",
                 "fenced_backticks", "wrapper_backticks"] {
        MODE["batch"] = mode;
        run_case(mod, mode, items, want, dict(EXPECT[mode][0]), int(EXPECT[mode][1]), log_path);
    }
    for c in UNIFORM_CASES {
        (label, bmode, ireply, umin, reasons, n_fb, canned) = (str(c[0]), str(c[1]), str(c[2]), str(c[3]), dict(c[4]), int(c[5]), list(c[6]));
        MODE["batch"] = bmode;
        MODE["item_reply"] = ireply;
        if umin { os.environ["SIGIL_BATCH_UNIFORM_MIN"] = umin; }
        elif "SIGIL_BATCH_UNIFORM_MIN" in os.environ { del os.environ["SIGIL_BATCH_UNIFORM_MIN"]; }
        base = [ireply for _ in items] if ireply else list(want);
        exp = [CANNED if i in canned else base[i] for i in range(len(items))];
        run_case(mod, label, items, exp, reasons, n_fb, log_path);
    }
    MODE["item_reply"] = "";
    if "SIGIL_BATCH_UNIFORM_MIN" in os.environ { del os.environ["SIGIL_BATCH_UNIFORM_MIN"]; }
    # the per-item re-run fails too: that item keeps the per-item path's error text
    MODE["batch"] = "call_error";
    MODE["item_fail"] = "item-05";
    if os.path.exists(log_path) { os.remove(log_path); }
    m2: any = KeyedMock(model_name="mockllm", responder=responder);
    mod.run("echo the items", m2, "", {"items": items});
    with open("outputs.json", encoding="utf-8") as fh { outs2 = json.load(fh); }
    assert str(outs2[5]).startswith("spawn worker error"), outs2[5];
    assert [o for (i, o) in enumerate(outs2) if i != 5] == [w for (i, w) in enumerate(want) if i != 5], outs2;
    sm2 = [r for r in read_log(log_path) if r["event"] == "summary"][0];
    assert (sm2["fallback_calls"], sm2["fallback_failed"]) == (10, 1), sm2;
    print("batch_fallback: fallback also fails for item 5 -> 'spawn worker error' kept, fallback_failed=1");
    print("batch_fallback: ok (22 modes incl. 9 parse recoveries, 5 identical-answer cases, a failing fallback)");
}
