"""Expansion of the AG-IR forms that are defined by rewriting (ais-spec §4.6, §10.6).

Two things in an AG-IR are written briefly by the author and mean a small graph:

    ESCALATE        a question to a person. Its outcome is a value the program must
                    route on: `<id>__status` is pending, answered, timeout, unavailable
                    or invalid. This pass declares that carry and the status enum.

    recover:        on an executable instruction (OBSERVE, ACT, COMPUTE, CALL): when it
                    fails, a DELEGATE repairs its inputs and the SAME instruction runs
                    again, up to `attempts` times; then, if declared, a person is asked
                    whether to retry; otherwise the run faults.

Every backend lowers the expanded document, so a recovery region behaves the same on
all of them: it is made of ordinary instructions (BRANCH, DELEGATE, COMPUTE, ESCALATE),
ordinary carries and portable guards (§5.3), and nothing in it is new at run time
except that the wrapped instruction reports its own outcome into two carries.

For an instruction `A` with `recover: {attempts: N, repair: {...}, escalate: {...}}`:

    A               unchanged, plus `outcome: A__ok`: the run writes A__ok (bool) and
                    A__error (str) after every attempt instead of recording an error
    A__check        BRANCH, first match wins:
                        A__ok                        -> what A went to before
                        A__tries < N                 -> A__repair
                        A__escalate__status == pending -> A__escalate
                    nothing holds -> route dead-end: the run faults (§10.1)
    A__repair       DELEGATE: reads A's operands and A__error, writes only A's operands
    A__count        COMPUTE: A__tries + 1, then back to A
    A__escalate     ESCALATE: answers retry or abort; retry -> A, abort -> A__check,
                    which then faults
    A__enter        COMPUTE, only when A is reached from outside the region (a LOOP
                    around it): every such in-edge now goes here, and it writes
                    A__tries, A__escalate__status and A__decision back to their
                    initial values before A runs, so each execution of A gets its own
                    repairs and its own question

The rule that keeps the guarantee: the repair can change what A is given, never what
A produces. The only way out of the region on the success path is A itself succeeding.

Pure Python and standard library only: the framework lowerers import it directly and
the Jac backend and `sigil check` import it through their seams.
"""

from __future__ import annotations

import copy
import re
from typing import Any

EXECUTABLE = ("OBSERVE", "ACT", "COMPUTE", "CALL")
STATUS_TYPE = "EscalationStatus"
STATUS_MEMBERS = ["pending", "answered", "timeout", "unavailable", "invalid"]
DECISION_TYPE = "RecoveryDecision"
DECISION_MEMBERS = ["abort", "retry"]
DEFAULT_ATTEMPTS = 2
EXPANDED_KEY = "_sigil_expanded"


def _list(x: Any) -> list:
    if x is None:
        return []
    return list(x) if isinstance(x, (list, tuple)) else [x]


def _dict(x: Any) -> dict:
    return x if isinstance(x, dict) else {}


def sid(nid: Any) -> str:
    """The identifier form of a node id, used to name the carries it owns."""
    out = re.sub(r"\W", "_", str(nid or "_"))
    return ("_" + out) if out[:1].isdigit() else out


def status_carry(nid: Any) -> str:
    return sid(nid) + "__status"


def _op(n: dict) -> str:
    return str(n.get("type") or "").strip().upper()


def _as_mapping(x: Any) -> dict:
    """A section in any of its spellings (ais-spec §8.1) as a mapping: a mapping, a list
    of one-key mappings, or a list of mappings with a name/id/key field."""
    if isinstance(x, dict):
        return x
    out: dict = {}
    for e in _list(x):
        if not isinstance(e, dict):
            continue
        ks = list(e)
        if len(ks) == 1 and isinstance(e[ks[0]], dict):
            out[str(ks[0])] = e[ks[0]]
            continue
        for nk in ("name", "id", "key"):
            if e.get(nk):
                out[str(e[nk])] = e
                break
    return out


def _carries(ir: dict) -> dict:
    wk = ir.get("walker")
    if not isinstance(wk, dict):
        wk = ir["walker"] = {}
    c = wk["carries"] = _as_mapping(wk.get("carries"))
    return c


def _types(ir: dict) -> dict:
    t = ir["types"] = _as_mapping(ir.get("types"))
    return t


def _tools(ir: dict) -> dict:
    t = ir["tools"] = _as_mapping(ir.get("tools"))
    return t


def _attempts(rec: dict) -> int:
    try:
        return max(0, int(rec.get("attempts", DEFAULT_ATTEMPTS)))
    except (TypeError, ValueError):
        return DEFAULT_ATTEMPTS


def _idempotent(ir: dict, n: dict) -> bool:
    if n.get("idempotent") is True or _dict(n.get("recover")).get("idempotent") is True:
        return True
    tname = n.get("tool")
    t = _dict(_as_mapping(ir.get("tools")).get(str(tname))) if tname else {}
    return t.get("idempotent") is True


def _repair_writes(ir: dict, n: dict, rec: Any = None) -> list[str]:
    """What the repair may change: A's operands that are carries (not the task text,
    not knowledge), unless the author named them. `rec` is the recover block when it
    has already been taken off the node (expansion)."""
    rep = _dict(_dict(n.get("recover") if rec is None else rec).get("repair"))
    if "writes" in rep:
        return [str(w) for w in _list(rep.get("writes"))]
    carries = _as_mapping(_dict(ir.get("walker")).get("carries"))
    knowledge = _as_mapping(ir.get("knowledge"))
    return [str(r) for r in _list(n.get("reads"))
            if str(r) != "task" and str(r) in carries and str(r) not in knowledge]


# ------------------------------------------------------------------ checking ----
def problems(ir: Any) -> list[str]:
    """Authoring errors in ESCALATE instructions and `recover:` blocks, as the
    sentences `sigil check` prints. Run on the document as written."""
    out: list[str] = []
    if not isinstance(ir, dict):
        return out
    nodes = [n for n in _list(ir.get("nodes")) if isinstance(n, dict) and n.get("id")]
    for tname, members in ((STATUS_TYPE, STATUS_MEMBERS), (DECISION_TYPE, DECISION_MEMBERS)):
        td = _as_mapping(ir.get("types")).get(tname)
        if td is not None and [str(m) for m in _list(_dict(td).get("members"))] != members:
            out.append(f"type '{tname}' is reserved (ais-spec Appendix A.1) and declared here as something else")
    ids = {str(n["id"]) for n in nodes}
    carries = _as_mapping(_dict(ir.get("walker")).get("carries"))
    types = _as_mapping(ir.get("types"))
    edges = [e for e in _list(ir.get("edges")) if isinstance(e, dict)]
    for n in nodes:
        nid = str(n["id"])
        op = _op(n)
        if op == "ESCALATE":
            if not str(n.get("doc") or "").strip():
                out.append(f"ESCALATE '{nid}' has no doc: it must say what the person is asked")
            writes = [str(w) for w in _list(n.get("writes"))]
            if len(writes) != 1:
                out.append(f"ESCALATE '{nid}' must write exactly one carry, the person's answer (it writes {len(writes)})")
            elif writes[0] in carries:
                t = str(_dict(carries[writes[0]]).get("type") or "str").strip()
                td = _dict(types.get(t))
                if not (t.lower() in ("str", "bool") or td.get("kind") == "enum"):
                    out.append(f"ESCALATE '{nid}' writes '{writes[0]}' of type {t}; an answer is a str, a bool or an enum")
            sc = status_carry(nid)
            if sc in carries:
                out.append(f"ESCALATE '{nid}': the carry '{sc}' is declared by the instruction itself; "
                           "the program may read it but not declare it")
            outs = [e for e in edges if str(e.get("from")) == nid]
            if not any(sc in str(e.get("guard") or "") for e in outs) and not n.get("_generated"):
                out.append(f"ESCALATE '{nid}': no out-edge tests {sc}. A run with no person to ask would go on as if "
                           f"answered; route on `{sc} == answered` and send every other status somewhere")
        rec = n.get("recover")
        if rec is None:
            continue
        if not isinstance(rec, dict):
            out.append(f"node '{nid}': recover must be a mapping (attempts, repair, escalate)")
            continue
        if op not in EXECUTABLE:
            out.append(f"node '{nid}' is {op or 'untyped'}: recover applies to an executable instruction "
                       f"({', '.join(EXECUTABLE)}), the step whose code can fail")
            continue
        unknown = sorted(set(rec) - {"attempts", "repair", "escalate", "idempotent"})
        if unknown:
            out.append(f"node '{nid}': recover has unknown key(s) {', '.join(unknown)} "
                       "(one of attempts, repair, escalate, idempotent)")
        n_att = _attempts(rec)
        if "attempts" in rec and str(rec.get("attempts")).strip().lstrip("-").isdigit() is False:
            out.append(f"node '{nid}': recover.attempts must be a whole number")
        esc = rec.get("escalate")
        if n_att == 0 and not esc:
            out.append(f"node '{nid}': recover with attempts 0 and no escalate does nothing; "
                       "give it attempts, an escalate, or remove it")
        if n_att > 0:
            rep = rec.get("repair")
            if not isinstance(rep, dict) or not str(rep.get("doc") or "").strip():
                out.append(f"node '{nid}': recover.repair.doc is required: it tells the repair what it may change")
            if op == "ACT" and not _idempotent(ir, n):
                out.append(f"ACT '{nid}' has recover with attempts {n_att} but is not declared idempotent: a retry "
                           "may repeat its effect (charge twice, send twice). Declare `idempotent: true` on the "
                           "node or its tool, or set attempts: 0 and escalate to a person")
            rw = _repair_writes(ir, n)
            clash = sorted(set(rw) & {str(w) for w in _list(n.get("writes"))})
            if clash:
                out.append(f"node '{nid}': the repair may not write {', '.join(clash)}, which '{nid}' itself "
                           "produces. A repair changes what the instruction is given, never its result")
            for w in rw:
                if w not in carries:
                    out.append(f"node '{nid}': recover.repair writes '{w}', which walker.carries does not declare")
            for t in _list(_dict(rep).get("tools") if isinstance(rep, dict) else []):
                if str(t) not in _as_mapping(ir.get("tools")):
                    out.append(f"node '{nid}': recover.repair tool '{t}' is not a tool of this module")
        if esc is not None and not isinstance(esc, (dict, bool)):
            out.append(f"node '{nid}': recover.escalate must be a mapping with a doc, or true")
        for gen in (f"{nid}__check", f"{nid}__pass", f"{nid}__repair", f"{nid}__count", f"{nid}__escalate",
                    f"{nid}__enter"):
            if gen in ids:
                out.append(f"node '{nid}': recover generates an instruction '{gen}', and one with that id already exists")
        s = sid(nid)
        for c in (f"{s}__ok", f"{s}__error", f"{s}__tries", f"{s}__decision", f"{s}__escalate__status"):
            if c in carries:
                out.append(f"node '{nid}': recover declares the carry '{c}' itself; the program may read it but not declare it")
    return list(dict.fromkeys(out))


# ----------------------------------------------------------------- expanding ----
def _ensure_status_type(ir: dict) -> None:
    _types(ir).setdefault(STATUS_TYPE, {"kind": "enum", "members": list(STATUS_MEMBERS),
                                        "doc": "what became of a question to a person"})


def _declare(ir: dict, name: str, spec: dict) -> None:
    _carries(ir).setdefault(name, spec)


def expand(ir: Any) -> list[str]:
    """Rewrite `ir` in place into the expanded form every backend lowers. Idempotent.
    Returns one note per rewrite. Assumes problems(ir) is empty; anything malformed
    is skipped rather than guessed at."""
    notes: list[str] = []
    if not isinstance(ir, dict) or ir.get(EXPANDED_KEY):
        return notes
    ir[EXPANDED_KEY] = True
    nodes = ir.get("nodes")
    if not isinstance(nodes, list):
        return notes
    edges = ir.get("edges")
    if not isinstance(edges, list):
        edges = ir["edges"] = []

    # ESCALATE: the status carry every one of them writes
    for n in list(nodes):
        if isinstance(n, dict) and n.get("id") and _op(n) == "ESCALATE":
            _ensure_status_type(ir)
            _declare(ir, status_carry(n["id"]), {"type": STATUS_TYPE, "produced_by": str(n["id"]),
                                                 "doc": f"what became of the question '{n['id']}' asked"})

    # recover: the region
    for n in list(nodes):
        if not (isinstance(n, dict) and n.get("id") and isinstance(n.get("recover"), dict)):
            continue
        if _op(n) not in EXECUTABLE:
            continue
        nid = str(n["id"])
        s = sid(nid)
        rec = n.pop("recover")
        attempts = _attempts(rec)
        esc = rec.get("escalate")
        if attempts == 0 and not esc:
            continue
        ok, err, tries = f"{s}__ok", f"{s}__error", f"{s}__tries"
        check, repair, count, ask = f"{nid}__check", f"{nid}__repair", f"{nid}__count", f"{nid}__escalate"
        _declare(ir, ok, {"type": "bool", "produced_by": nid, "doc": f"whether '{nid}' succeeded on its last attempt"})
        _declare(ir, err, {"type": "str", "produced_by": nid, "doc": f"why '{nid}' failed on its last attempt"})
        n["outcome"] = ok
        n["outcome_error"] = err

        # A's out-edges move to the check, behind its success guard
        outs = [e for e in edges if isinstance(e, dict) and str(e.get("from")) == nid]
        for e in outs:
            edges.remove(e)
        gen: list[dict] = [{"id": check, "type": "BRANCH", "reads": [ok] + ([tries] if attempts else []),
                            "doc": f"Did '{nid}' succeed? If not: repair and retry, then ask, then fault.",
                            "_generated": f"recover:{nid}"}]
        new_edges: list[dict] = [{"from": nid, "to": check}]
        sentinel = ("", "otherwise", "default", "else", "always", "true", "_")
        if len(outs) == 1 and str(outs[0].get("guard") or "").strip().lower() in sentinel:
            new_edges.append({"from": check, "to": str(outs[0]["to"]), "guard": ok})
        elif outs:
            passn = f"{nid}__pass"
            gen.append({"id": passn, "type": "BRANCH", "reads": list(_list(n.get("writes"))),
                        "doc": f"'{nid}' succeeded: continue as the program says.", "_generated": f"recover:{nid}"})
            new_edges.append({"from": check, "to": passn, "guard": ok})
            for e in outs:
                e2 = dict(e)
                e2["from"] = passn
                new_edges.append(e2)
        else:
            notes.append(f"recover: '{nid}' has no out-edge; a success ends the run there")

        if attempts:
            _declare(ir, tries, {"type": "int", "produced_by": count, "doc": f"repairs made to '{nid}'s inputs so far"})
            rep = _dict(rec.get("repair"))
            rw = _repair_writes(ir, n, rec)
            reads = list(dict.fromkeys([str(r) for r in _list(n.get("reads"))] + [err]))
            doc = (str(rep.get("doc") or "").strip() + "\n\n"
                   f"The instruction '{nid}' failed; its error is in {err}. Change only its inputs"
                   + (f" ({', '.join(rw)})" if rw else "") + " or the environment, so that the same "
                   "instruction succeeds when it runs again. Do not produce its result yourself.")
            d = {"id": repair, "type": "DELEGATE", "reads": reads, "writes": rw, "doc": doc,
                 "_generated": f"recover:{nid}"}
            if rep.get("tools"):
                d["autonomy"] = {"tools": [str(t) for t in _list(rep.get("tools"))]}
            gen.append(d)
            tool = f"{s}__count"
            _tools(ir)[tool] = {"sig": f"({tries}) -> int", "surface": "OBSERVE", "serves": [count],
                                "body": f"def {tool}({tries}):\n    return int({tries} or 0) + 1\n",
                                "doc": f"count one repair of '{nid}'"}
            gen.append({"id": count, "type": "COMPUTE", "tool": tool, "reads": [tries], "writes": [tries],
                        "_generated": f"recover:{nid}"})
            new_edges += [{"from": check, "to": repair, "guard": f"{tries} < {attempts}"},
                          {"from": repair, "to": count}, {"from": count, "to": nid}]

        if esc:
            escd = esc if isinstance(esc, dict) else {}
            dec = f"{s}__decision"
            _types(ir).setdefault(DECISION_TYPE, {"kind": "enum", "members": list(DECISION_MEMBERS),
                                                  "doc": "a person's answer to a failed instruction"})
            _ensure_status_type(ir)
            _declare(ir, dec, {"type": DECISION_TYPE, "produced_by": ask,
                               "doc": f"retry or abort, as the person answered for '{nid}'"})
            _declare(ir, status_carry(ask), {"type": STATUS_TYPE, "produced_by": ask,
                                             "doc": f"what became of the question about '{nid}'"})
            q = (str(escd.get("doc") or "").strip() or f"The step '{nid}' failed and could not repair itself.")
            q += (f"\n\nIts error is in {err}. Fix the cause, then answer retry to run '{nid}' again, "
                  "or abort to stop the run."
                  + ("" if _idempotent(ir, n) or _op(n) != "ACT" else
                     f" '{nid}' has an external effect and is not declared idempotent: check whether "
                     "it already took effect before you answer retry."))
            e_node = {"id": ask, "type": "ESCALATE", "reads": list(dict.fromkeys([err] + [str(r) for r in _list(n.get("reads"))])),
                      "writes": [dec], "doc": q, "_generated": f"recover:{nid}"}
            if escd.get("timeout") is not None:
                e_node["timeout"] = escd.get("timeout")
            gen.append(e_node)
            sc = status_carry(ask)
            if attempts:
                gen[0]["reads"].append(sc)
            else:
                gen[0]["reads"] = [ok, sc]
            new_edges += [{"from": check, "to": ask, "guard": f"{sc} == pending"},
                          {"from": ask, "to": nid, "guard": f"{dec} == retry"},
                          {"from": ask, "to": check, "guard": f"{dec} == abort"}]

        # A reached from outside the region is a new execution of A: its counters start
        # over, or a second pass (a LOOP around A) would find the repairs spent and the
        # question answered. Every in-edge from outside goes through A__enter, which
        # writes the region's state back to its initial values (§5.1). The retry edges
        # (A__count, A__escalate) are inside and keep going straight to A. The first
        # entry needs nothing: a run starts with every carry at its initial value.
        resets: dict = {}
        if attempts:
            resets[tries] = 0
        if esc:
            resets[status_carry(ask)] = STATUS_MEMBERS[0]
            resets[f"{s}__decision"] = DECISION_MEMBERS[0]
        inside = {count, ask}
        entering = [e for e in edges + new_edges
                    if isinstance(e, dict) and str(e.get("to")) == nid and str(e.get("from")) not in inside]
        if entering and resets:
            enter = f"{nid}__enter"
            tool = f"{s}__enter"
            ws = list(resets)
            _tools(ir)[tool] = {"sig": "() -> (" + ", ".join(ws) + ")", "surface": "OBSERVE", "serves": [enter],
                                "body": f"def {tool}():\n    return {resets!r}\n",
                                "doc": f"start a new execution of '{nid}': no repairs made, no question asked"}
            gen.append({"id": enter, "type": "COMPUTE", "tool": tool, "reads": [], "writes": ws,
                        "_generated": f"recover:{nid}"})
            for e in entering:
                e["to"] = enter
            new_edges.append({"from": enter, "to": nid})

        # the region sits right after A in program order (the entry stays the entry)
        at = nodes.index(n) + 1
        nodes[at:at] = gen
        edges.extend(new_edges)
        notes.append(f"recover: '{nid}' expanded into {', '.join(g['id'] for g in gen)}"
                     + (f" ({attempts} repair(s)" + (", then a person)" if esc else ")") if attempts else " (a person)"))
    return notes


def expanded(ir: Any) -> Any:
    """A deep copy of `ir`, expanded. The document a caller holds is left as written."""
    c = copy.deepcopy(ir)
    expand(c)
    return c


def recover_back_edges(ir: Any) -> set:
    """(from, to) pairs that close a recovery region's retry: they are bounded by the
    region's attempt counter and its single escalation, not by a LOOP cap."""
    out: set = set()
    if not isinstance(ir, dict):
        return out
    for n in _list(ir.get("nodes")):
        if isinstance(n, dict) and n.get("outcome"):
            nid = str(n["id"])
            out.add((f"{nid}__count", nid))
            out.add((f"{nid}__escalate", nid))
            out.add((f"{nid}__escalate", f"{nid}__check"))
    return out
