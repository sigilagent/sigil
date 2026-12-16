"""Concurrency extraction (SkillRT AOT Pass 3 — made mechanical).

SkillRT's insight: 76% of skills carry procedural structure, but *sequential
prose does not reflect actual data dependencies* — so their compiler runs an
LLM-assisted analysis to recover a step DAG (inputs consumed, outputs
produced) and then extracts DLP / ILP / TLP. Up to 3.2x end-to-end.

The AG-IR is a strictly better substrate for the same pass: the IO view
already TYPES the dataflow (`reads` / `writes` / `produced_by` carries), so
the DAG SkillRT must ask a model to guess is simply *read off the IR* — no
LLM, no recovery error. What sigil lacked was the pass itself: the PARALLEL
decision was model-judged (`spawn_note`) and validated only for being
*stated*, never for being *right*.

extract_concurrency(ir) -> {
  "stages":        [[node ids]]   ILP: consecutive chain nodes with no mutual
                                  data dependency, packed into parallel stages
  "opportunities": [str]          stages of >=2 (missed parallelism) — advisory
  "issues":        [str]          FALSE parallelism: a PARALLEL whose branches
                                  share moving data (hard G6_PAR gate issues —
                                  read-shared/write-isolated is the law, A.6)
  "dlp":           [str]          list-typed carry feeding one tool-backed
                                  code node: an item-parallel map candidate
  "batch":         [str]          one line per PARALLEL: a list-driven fan-out
                                  whose per-item worker calls can be batched
                                  (list carry, worker, types), or why not —
                                  advisory (see batch_candidates below)
}

Deterministic, judgment-free — it belongs to the MECHANICAL half. The ai gate
(G6_PAR) wraps it; lowering stages to `flow`/`wait` is the natural next step (the
generated modules' PARALLEL lowering already uses that mechanism).
"""

import from ...sigil_ais { canonical_opcode }

# control-flow node types that end a linear chain (a BRANCH fans out to
# EXCLUSIVE alternatives — never a parallel stage; PARALLEL is already parallel)
glob _BARRIERS: list[any] = ["BRANCH", "PARALLEL", "LOOP", "RETURN"];

def _lst(v: any) -> list[any] {
    return list(v) if isinstance(v, list) else [];
}

def _dct(v: any) -> dict[str, any] {
    return v if isinstance(v, dict) else {};
}

def _slist(v: any) -> list[any] {
    return [str(x) for x in v] if isinstance(v, list) else [];
}

def _nodes(ir: any) -> list[any] {
    return _lst(_dct(ir).get("nodes"));
}

def _edges(ir: any) -> list[any] {
    return _lst(_dct(ir).get("edges"));
}

def _ntype(n: any) -> str {
    return canonical_opcode(_dct(n).get("type", ""));
}

def _is_hil(n: any) -> bool {
    return "REQUIRE HUMAN GATE" in str(_dct(n).get("doc", ""));
}

def _producers(ir: any) -> dict[str, any] {
    # carry name -> producing node id. Node `writes` is authoritative; the
    # walker.carries `produced_by` fills any carry no node declares.
    prod: dict[str, any] = {};
    for n in _nodes(ir) {
        for w in _slist(_dct(n).get("writes")) { prod[w] = str(_dct(n).get("id", "")); }
    }
    carries = _dct(_dct(_dct(ir).get("walker")).get("carries"));
    for kv in carries.items() {
        cname = str(kv[0]);
        meta = _dct(kv[1]);
        if (cname not in prod) and meta.get("produced_by") {
            prod[cname] = str(meta.get("produced_by"));
        }
    }
    return prod;
}

def _data_deps(ir: any) -> dict[str, any] {
    # node id -> direct data-dependency node ids (producers of what it reads)
    prod = _producers(ir);
    deps: dict[str, any] = {};
    for n in _nodes(ir) {
        nid = str(_dct(n).get("id", ""));
        dd: list = [];
        for r in _slist(_dct(n).get("reads")) {
            p = str(prod.get(r, ""));
            if p and (p != nid) and (p not in dd) { dd.append(p); }
        }
        deps[nid] = dd;
    }
    return deps;
}

def _trans_deps(nid: str, deps: dict[str, any], memo: dict[str, any]) -> list[any] {
    # transitive data dependencies, memoized DFS (cycle-safe: a repair LOOP's
    # back-edge can make the carry graph cyclic — mark-before-recurse)
    if nid in memo { return _lst(memo.get(nid)); }
    memo[nid] = [];
    acc: list[any] = [];
    for d in _lst(deps.get(nid)) {
        ds = str(d);
        if ds not in acc { acc.append(ds); }
        for t in _trans_deps(ds, deps, memo) {
            if t not in acc { acc.append(t); }
        }
    }
    memo[nid] = acc;
    return list(acc);
}

def _reach(start: str, succ: dict[str, any]) -> list[any] {
    seen: list[any] = [start];
    frontier: list[any] = [start];
    while frontier {
        cur = str(frontier.pop());
        for nxt in _lst(succ.get(cur)) {
            if nxt not in seen { seen.append(nxt); frontier.append(nxt); }
        }
    }
    return seen;
}

def _plain(nid: str, by_id: dict[str, any]) -> bool {
    # "plain" = eligible to sit inside a linear chain: not a control barrier,
    # not a human gate
    n = by_id.get(nid);
    if n is None { return False; }
    return (_ntype(n) not in _BARRIERS) and (not _is_hil(n));
}

def _chain_segments(ir: any) -> list[any] {
    # maximal linear runs of "plain" nodes: each link u->v where u has exactly
    # one out-edge, v exactly one in-edge, and neither is a control barrier or
    # a human gate. These are the spans where prose ORDER may exceed data NEED.
    nodes = _nodes(ir);
    by_id: dict[str, any] = {};
    for n in nodes { by_id[str(_dct(n).get("id", ""))] = n; }
    outs: dict[str, any] = {};
    ins: dict[str, any] = {};
    for e in _edges(ir) {
        f = str(_dct(e).get("from", ""));
        t = str(_dct(e).get("to", ""));
        outs[f] = _lst(outs.get(f)) + [t];
        ins[t] = _lst(ins.get(t)) + [f];
    }
    segments: list[any] = [];
    assigned: list[any] = [];
    for n in nodes {
        nid = str(_dct(n).get("id", ""));
        if (nid in assigned) or (not _plain(nid, by_id)) { continue; }
        # only start a segment at a chain HEAD (predecessor is not a
        # continuable link), so each run is emitted once, maximal
        preds = _slist(ins.get(nid));
        if (len(preds) == 1) and _plain(preds[0], by_id) and (len(_lst(outs.get(preds[0]))) == 1) { continue; }
        seg: list[any] = [nid];
        cur = nid;
        while True {
            nxt = _slist(outs.get(cur));
            if len(nxt) != 1 { break; }
            v = nxt[0];
            if (not _plain(v, by_id)) or (len(_lst(ins.get(v))) != 1) or (v in seg) { break; }
            seg.append(v);
            cur = v;
        }
        for s in seg { assigned.append(s); }
        segments.append(seg);
    }
    return segments;
}

def _pack_stages(seg: list[any], deps: dict[str, any], memo: dict[str, any]) -> list[any] {
    # greedy ILP packing: walk the chain in control order; a node joins the
    # open stage iff it has no transitive data dependency on a stage member.
    stages: list[any] = [];
    cur: list = [];
    for nid in seg {
        td = _trans_deps(str(nid), deps, memo);
        blocked = False;
        for m in cur { if m in td { blocked = True; } }
        if cur and blocked { stages.append(cur); cur = [str(nid)]; }
        else { cur.append(str(nid)); }
    }
    if cur { stages.append(cur); }
    return stages;
}

# FALSE parallelism: [[PARALLEL node id, G6_PAR issue text], ...]. A PARALLEL
# with >=2 CFG branches whose branches pass a carry between them (one branch
# writes what another reads) is not read-shared/write-isolated (A.6). Kept apart
# from extract_concurrency so the batching analysis can ask "does G6_PAR report
# this node?" by id instead of parsing the issue text.
def _false_parallel(ir: any) -> list[any] {
    out: list[any] = [];
    nodes = _nodes(ir);
    by_id: dict[str, any] = {};
    for n in nodes { by_id[str(_dct(n).get("id", ""))] = n; }
    succ: dict[str, any] = {};
    for e in _edges(ir) {
        f = str(_dct(e).get("from", ""));
        succ[f] = _lst(succ.get(f)) + [str(_dct(e).get("to", ""))];
    }
    for n in nodes {
        if _ntype(n) != "PARALLEL" { continue; }
        sid = str(_dct(n).get("id", ""));
        branches = _slist(succ.get(sid));
        if len(branches) < 2 { continue; }
        reach: dict[str, any] = {};
        for b in branches { reach[b] = _reach(b, succ); }
        # nodes visible from more than one branch are the JOIN suffix — shared
        # by construction, excluded from the cross-branch test
        shared: list[any] = [];
        for b in branches {
            for x in _lst(reach.get(b)) {
                cnt = 0;
                for b2 in branches { if x in _lst(reach.get(b2)) { cnt += 1; } }
                if (cnt > 1) and (x not in shared) { shared.append(x); }
            }
        }
        for i in range(len(branches)) {
            for j in range(len(branches)) {
                if i == j { continue; }
                a_nodes = [x for x in _lst(reach.get(branches[i])) if x not in shared];
                b_nodes = [x for x in _lst(reach.get(branches[j])) if x not in shared];
                for an in a_nodes {
                    aw = _slist(_dct(by_id.get(str(an))).get("writes"));
                    for bn in b_nodes {
                        for rd in _slist(_dct(by_id.get(str(bn))).get("reads")) {
                            if rd in aw {
                                out.append([sid, "G6_PAR: PARALLEL '" + sid + "' branches share moving data — '" + str(rd)
                                    + "' is written in branch '" + str(branches[i]) + "' (node '" + str(an)
                                    + "') and read in branch '" + str(branches[j]) + "' (node '" + str(bn)
                                    + "'). False parallelism: hoist the carry to the orchestrator or serialize the branches (A.6 read-shared/write-isolated)."]);
                            }
                        }
                    }
                }
            }
        }
    }
    return out;
}

def extract_concurrency(ir: any) -> dict[str, any] {
    nodes = _nodes(ir);
    by_id: dict[str, any] = {};
    for n in nodes { by_id[str(_dct(n).get("id", ""))] = n; }
    deps = _data_deps(ir);
    memo: dict[str, any] = {};
    spawn_decl = _dct(_dct(ir).get("concurrency"));
    spawn_state = str(spawn_decl.get("spawn", "none"));
    spawn_reason = str(spawn_decl.get("reason", ""));

    stages: list[any] = [];
    opportunities: list = [];
    issues: list = [];
    dlp: list = [];

    # ---- ILP: stage-pack every linear chain segment -------------------------
    for seg in _chain_segments(ir) {
        for st in _pack_stages(_lst(seg), deps, memo) {
            stg = _slist(st);
            stages.append(stg);
            if len(stg) < 2 { continue; }
            acts = [x for x in stg if _ntype(by_id.get(x, {})) == "ACT"];
            caution = " (>=2 ACT nodes — verify write isolation before lowering)" if len(acts) >= 2 else "";
            note: str = "G6_PAR: nodes [" + ", ".join(stg) + "] are sequential in the CFG but share no data dependency — parallelizable stage (flow/wait)";
            if spawn_state == "none" {
                why = (" spawn_note: '" + spawn_reason[:80] + "'") if spawn_reason else " (concurrency declared none)";
                note = note + ";" + why;
            }
            opportunities.append(note + caution);
        }
    }

    # ---- TLP check: a declared SPAWN must be genuinely independent ----------
    for fp in _false_parallel(ir) { issues.append(str(_lst(fp)[1])); }

    # ---- DLP: list-typed carry into a single tool-backed code node ----------
    served: list[any] = [];
    for kv in _dct(_dct(ir).get("tools")).items() {
        t = _dct(kv[1]);
        for sv in _slist(t.get("serves")) { served.append(sv); }
    }
    carries = _dct(_dct(_dct(ir).get("walker")).get("carries"));
    for kv2 in carries.items() {
        cname = str(kv2[0]);
        meta = _dct(kv2[1]);
        if not str(meta.get("type", "")).startswith("list[") { continue; }
        for n2 in nodes {
            nid2 = str(_dct(n2).get("id", ""));
            if cname not in _slist(_dct(n2).get("reads")) { continue; }
            if str(_dct(n2).get("owner", "")).lower() != "code" { continue; }
            if nid2 not in served { continue; }
            dlp.append("G6_PAR-DLP: carry '" + cname + "' (list) feeds tool-backed code node '" + nid2
                + "' — item-parallel map candidate (language-level parallelism, no harness support needed)");
        }
    }

    return {"stages": stages, "opportunities": opportunities, "issues": issues, "dlp": dlp,
            "batch": batch_report(batch_candidates(ir))};
}

# ===========================================================================
# BATCHING — which list-driven PARALLEL fan-outs may pack their per-item worker
# calls into batched slot calls (one call per chunk of K items).
#
# A list-driven PARALLEL lowers to one worker call per item, each re-sending the
# same prompt. Packing K items into one call is only sound when the iterations
# are provably independent, which on this IR is structural: each sibling receives
# only its own item (`task`) and the worker reads no carry; the worker must not
# run a tool loop (side effects, per-item state); and G6_PAR must not report the
# node as false parallelism. The decision is recorded on the instruction as a
# `batch:` field (AIS 12.2: an unknown instruction field must be ignored, so an
# implementation that knows nothing of batching still runs the program
# unbatched). The lowering never decides: it only reads the field.
#
#   eligible: {eligible: true, k, list_carry, worker, batch_worker, item_obj,
#              result_obj, item_type: str, element_type, result_type: str,
#              join: text|list|raw|none, source: analysis|author}
#   rejected: {eligible: false, reason: "<code>: <detail>", source}
#
# Reason codes: not_list_source, has_tools, g6_par_issue, unsupported_join,
# name_collision, author_opt_out, author_rejected.
# ===========================================================================

glob BATCH_K_DEFAULT: int = 4;

def _truthy(v: any) -> bool {
    return (v is True) or (str(v).strip().lower() in ["true", "yes", "1", "on"]);
}

def _falsy(v: any) -> bool {
    return (v is False) or (str(v).strip().lower() in ["false", "no", "0", "off"]);
}

# The fan-out source, resolved by the LOWERING's own rule (compiler.jac,
# PARALLEL branch): the first `reads` operand that is a declared carry whose type
# string starts with "list". A different rule here would batch a carry the
# lowering does not fan out over.
def _fanout_list_carry(n: any, carries: dict[str, any]) -> str {
    for r in _slist(_dct(n).get("reads")) {
        if (r in carries) and str(_dct(carries.get(r)).get("type") or "").strip().startswith("list") { return r; }
    }
    return "";
}

# How the lowering joins sibling results into writes[0]. Only the three forms
# whose batched equivalent is exact are accepted: "text" ("\n\n".join for a carry
# the lowering types `str`), "list" (a list carry), "raw" (an `any` carry).
# Anything else (dict, numbers, declared types, unions) returns "".
def _batch_join(type_str: str) -> str {
    t = str(type_str).strip();
    if (t in ["str", "path"]) or t.startswith("enum{") { return "text"; }
    if t.startswith("list") { return "list"; }
    if t == "any" { return "raw"; }
    return "";
}

def _element_type(type_str: str) -> str {
    t = str(type_str).strip();
    if t.startswith("list[") and t.endswith("]") { return t[5:-1].strip(); }
    return "any";
}

# The names the batched lowering emits for node `nid`, derived with the
# compiler's own identifier helpers so the analysis and the lowering cannot
# disagree. Imported here, not at module level: compiler.jac imports this
# module for its batching pre-pass.
def batch_names(nid: str) -> dict[str, str] {
    import from .compiler { _safe, _camel }
    s = str(_safe(nid));
    c = str(_camel(nid));
    return {"worker": s + "_worker", "batch_worker": s + "_batch_worker",
            "item_obj": c + "BatchItem", "result_obj": c + "BatchResult"};
}

# Every module-level name the lowering already emits that a batch name could
# shadow: slots and archetypes of every node, every PARALLEL worker, tools and
# their wrappers, carries, declared types, compiler-generated objects.
def _taken_names(ir: any) -> list[str] {
    import from .compiler { _safe, _camel }
    names: list[str] = [];
    for n in _nodes(ir) {
        nid = str(_dct(n).get("id", ""));
        c = str(_camel(nid));
        names.extend([str(_safe(nid)), c, c + "Nd", c + "Item", c + "Out"]);
        if _ntype(n) == "PARALLEL" { names.append(str(_safe(nid)) + "_worker"); }
    }
    for t in _dct(_dct(ir).get("tools")).keys() { names.extend([str(_safe(t)), "_" + str(_safe(t))]); }
    for cname in _dct(_dct(_dct(ir).get("walker")).get("carries")).keys() { names.append(str(_safe(cname))); }
    for ty in _dct(_dct(ir).get("types")).keys() { names.append(str(ty)); }
    return names;
}

def _reject(code: str, detail: str) -> dict[str, any] {
    return {"eligible": False, "reason": code + ": " + detail, "source": "analysis"};
}

# The analysis verdict for one PARALLEL node, ignoring any authored `batch:`.
def _batch_verdict(ir: any, n: any, issue_nodes: list[str], k: int) -> dict[str, any] {
    nid = str(_dct(n).get("id", ""));
    carries = _dct(_dct(_dct(ir).get("walker")).get("carries"));
    list_carry = _fanout_list_carry(n, carries);
    if not list_carry {
        spawn_list = _dct(_dct(n).get("concurrency")).get("spawn");
        src = "the literal concurrency.spawn list (fixed branches, each a different sub-task)"
              if (isinstance(spawn_list, list) and spawn_list) else "the task text (a degenerate fan-out of one)";
        return _reject("not_list_source", "the fan-out source is " + src + ", not a list-typed read carry");
    }
    import from ...sigil_ais { real_tools }
    tools = real_tools(_dct(n).get("autonomy"));
    if tools {
        return _reject("has_tools", "the worker runs a tool loop (" + ", ".join(tools)
                       + "), so its iterations may have side effects and are not proven independent");
    }
    if nid in issue_nodes {
        return _reject("g6_par_issue", "G6_PAR reports false parallelism on this node");
    }
    writes = _slist(_dct(n).get("writes"));
    agg = writes[0] if writes else "";
    join = "none";
    if agg and (agg in carries) {
        wtype = str(_dct(carries.get(agg)).get("type") or "");
        join = _batch_join(wtype);
        if not join {
            return _reject("unsupported_join", "the write carry '" + agg + "' is typed '" + wtype
                           + "'; only text, list or any joins have an exact batched equivalent");
        }
    }
    ltype = str(_dct(carries.get(list_carry)).get("type") or "");
    names = batch_names(nid);
    return {"eligible": True, "k": int(k), "list_carry": list_carry,
            "worker": names["worker"], "batch_worker": names["batch_worker"],
            "item_obj": names["item_obj"], "result_obj": names["result_obj"],
            "item_type": "str", "element_type": _element_type(ltype), "result_type": "str",
            "join": join, "source": "analysis"};
}

# [{node, decision}] for every PARALLEL node, in IR order. Pure: the IR is not
# modified (annotate_batch writes the decisions back). An authored `batch:`
# with eligible false is kept (the author opted out); an authored eligible true
# or a `k` hint is honoured only when the analysis agrees, otherwise the node is
# rejected as author_rejected with the analysis reason.
def batch_candidates(ir: any, k_default: int = BATCH_K_DEFAULT) -> list[dict[str, any]] {
    issue_nodes = [str(_lst(fp)[0]) for fp in _false_parallel(ir)];
    out: list[dict[str, any]] = [];
    for n in _nodes(ir) {
        if _ntype(n) != "PARALLEL" { continue; }
        nid = str(_dct(n).get("id", ""));
        authored = _dct(n).get("batch");
        if isinstance(authored, dict) and _falsy(authored.get("eligible")) {
            d: dict[str, any] = {"eligible": False, "source": "author",
                                 "reason": str(authored.get("reason") or "author_opt_out: marked not batchable in the IR")};
            out.append({"node": nid, "decision": d});
            continue;
        }
        v = _batch_verdict(ir, n, issue_nodes, k_default);
        if isinstance(authored, dict) {
            if v["eligible"] {
                hint = authored.get("k");
                if (isinstance(hint, int) and (not isinstance(hint, bool)) and (hint >= 1)) { v["k"] = int(hint); }
                v["source"] = "author";
            } elif _truthy(authored.get("eligible")) {
                v = {"eligible": False, "reason": "author_rejected: " + str(v["reason"]), "source": "analysis"};
            }
        }
        out.append({"node": nid, "decision": v});
    }
    # two eligible nodes, or an eligible node and an existing name, must not
    # emit the same module-level name; neither may the shared batching runtime
    # (its helpers, and each node's chunk launcher _fork_batch_<node>)
    import from .batching { batch_runtime_names }
    import from .compiler { _safe }
    taken = _taken_names(ir);
    runtime_clash = [m for m in batch_runtime_names() if m in taken];
    seen: list[str] = [];
    for c in out {
        d2 = _dct(c["decision"]);
        if not d2.get("eligible") { continue; }
        mine = [str(d2["batch_worker"]), str(d2["item_obj"]), str(d2["result_obj"]), "_fork_batch_" + str(_safe(str(c["node"])))];
        clash = [m for m in mine if (m in taken) or (m in seen)] + runtime_clash;
        if clash {
            c["decision"] = _reject("name_collision", "the batched lowering would emit " + ", ".join(clash)
                                    + ", which another node, tool, carry or type already uses");
            continue;
        }
        seen.extend(mine);
    }
    return out;
}

# Write each PARALLEL node's decision onto the instruction as `batch:`. Runs as a
# pre-pass of transpile_ir only when SIGIL_BATCH=1, so with batching off the IR
# the lowering sees is untouched.
def annotate_batch(ir: any, k_default: int = BATCH_K_DEFAULT) -> list[dict[str, any]] {
    decisions = batch_candidates(ir, k_default);
    by_id: dict[str, any] = {};
    for c in decisions { by_id[str(c["node"])] = c["decision"]; }
    for n in _nodes(ir) {
        nid = str(_dct(n).get("id", ""));
        if (_ntype(n) == "PARALLEL") and (nid in by_id) { n["batch"] = by_id[nid]; }
    }
    return decisions;
}

# One advisory G6_PAR line per PARALLEL node: a candidate with its list carry,
# worker slot and input/output types, or the reason it is not batchable.
def batch_report(decisions: list[any]) -> list[str] {
    lines: list[str] = [];
    for c in decisions {
        nid = str(_dct(c).get("node"));
        d = _dct(_dct(c).get("decision"));
        if d.get("eligible") {
            lines.append("G6_PAR-BATCH: PARALLEL '" + nid + "' is batchable: fans out over '" + str(d.get("list_carry"))
                         + "' (list of " + str(d.get("element_type")) + "); per-item worker " + str(d.get("worker"))
                         + "(task: " + str(d.get("item_type")) + ") -> " + str(d.get("result_type"))
                         + "; batched slot " + str(d.get("batch_worker")) + "(items: list[" + str(d.get("item_obj"))
                         + "]) -> list[" + str(d.get("result_obj")) + "]; join=" + str(d.get("join"))
                         + ", k=" + str(d.get("k")) + " (" + str(d.get("source")) + ")");
        } else {
            lines.append("G6_PAR-BATCH: PARALLEL '" + nid + "' is not batchable: " + str(d.get("reason")));
        }
    }
    return lines;
}
