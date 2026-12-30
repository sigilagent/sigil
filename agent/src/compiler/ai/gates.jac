"""AI compiler — the gate battery. It starts from COMPILE, the compile oracle: the
compiler lowers a candidate AG-IR and type-checks the module (`sigil check --gate`,
which also runs G4). This is the property a manual lift never has — a
deterministic ground truth on every iteration. The gates that judge an AG-IR
against its skill (standalone / C1 / determinization / STRUCT-COV / grounding)
are the agent's own and live here.

Every verdict is typed and must be ROUTED by the caller — an unrouted failure
is a silent success (pipeline B.9.1).
"""

import os;
import re;
# absolute import (main.jac style): a parent-relative `..mechanical` breaks under
# `jac test`, which roots the package at the module's own directory.
import from src.sigil_compiler { gate_verdict, g4_verdict, LowerError }
import from src.compiler.agir_util { _load_ir }
import from src.compiler.mechanical.envbind { extract_manifest, probe_manifest, scraped_path_inputs }
import from src.compiler.mechanical.concurrency { extract_concurrency }
import from src.compiler.mechanical.toolib { builtin }
import from .lift_types { CompileVerdict, Modality, RuleKind }
import from .spec_loop { RuleSet }
import from .ir_views { NodeType, Owner, StructCov, MODEL_TYPES }
import from .workflow { AgirNode, WorkflowView }
import from .flows { ViewBundle }
# same-package import; report.jac pulls in only .ir_views, so no cycle.
import from .report { gate_enabled }

# ---------------------------------------------------------------------------
# G5 — the standalone gate (delete-SKILL.md), mechanical
# ---------------------------------------------------------------------------

glob _POINTER_SMELLS: list[any] = ["see ", "refer to ", "as described in ", "per the skill"];

def gate_standalone(vb: ViewBundle) -> list[str] {
    # Delete SKILL.md: could the IR still lower to a working agent? Every tool
    # must be EMBODIED (verbatim body or exact command); every knowledge item
    # must carry its content, not a pointer to where the content lives.
    issues: list = [];
    for td in vb.kn.tools {
        if (not td.body.strip()) and (not td.command.strip()) {
            # a builtin-named tool with no body is not a pointer — the
            # mechanical half splices the standard embodiment at lower time
            # (toolib.jac); flagging it reported the ladder's own rung as a gap.
            if builtin(td.name) { continue; }
            issues.append("G5: tool '" + td.name + "' is a prose-pointer (no body, no command) — embody it");
        }
    }
    for ki in vb.kn.knowledge {
        c = ki.content.strip();
        if not c {
            issues.append("G5: knowledge '" + ki.key + "' has no content — embody it");
            continue;
        }
        low = c.casefold();
        if len(c) < 80 {
            for sm in _POINTER_SMELLS {
                if low.startswith(str(sm)) {
                    issues.append("G5: knowledge '" + ki.key + "' looks like a pointer ('" + c[:40] + "...') — embody the referenced content verbatim");
                    break;
                }
            }
        }
    }
    return issues;
}

# ---------------------------------------------------------------------------
# G2_ARTIFACT-hard — the artifact boundary (A.6 as a HARD gate)
# ---------------------------------------------------------------------------

def _is_embodied_act(n: AgirNode, vb: ViewBundle) -> bool {
    # an ACT that will actually WRITE at runtime: a bound tool with body/command,
    # or the mechanical _write_artifact fallback (ACT + str content read).
    if n.ntype != NodeType.ACT { return False; }
    for td in vb.kn.tools {
        if (n.id in td.serves) and (td.body.strip() or td.command.strip()) { return True; }
    }
    if n.reads { return True; }   # ACT with a content read lowers to _write_artifact
    return False;
}

def gate_artifact_boundary(spec: RuleSet, wf: WorkflowView, vb: ViewBundle) -> list[str] {
    # The sweep's systemic finding: process-skill deliverables die in carries —
    # authored, never written. Enforce A.6 mechanically: every MANDATORY IO rule
    # must chain (rule -> traced node, or 1 hop through its written carries) to
    # an ACT that genuinely writes. A deliverable with no embodied write is a
    # dropped artifact, however good the content in the carry looks.
    issues: list = [];
    consumers: dict[str, list[AgirNode]] = {};
    for n in wf.nodes {
        for rd in n.reads {
            cur: list[AgirNode] = list(consumers.get(rd, []));
            cur.append(n);
            consumers[rd] = cur;
        }
    }
    for r in spec.rules {
        if (r.kind != RuleKind.IO) or (r.modality != Modality.MANDATORY) { continue; }
        owners = [n for n in wf.nodes if r.id in n.traces_to];
        satisfied = False;
        for n in owners {
            if _is_embodied_act(n, vb) { satisfied = True; break; }
            for w in n.writes {
                for c in consumers.get(w, []) {
                    if _is_embodied_act(c, vb) { satisfied = True; break; }
                }
                if satisfied { break; }
            }
            if satisfied { break; }
        }
        if not satisfied {
            hint = (" (nodes: " + ", ".join([n.id for n in owners]) + ")") if owners else " (no node realizes it)";
            issues.append("G2_ARTIFACT: IO mandate '" + r.id + "' has no embodied artifact write" + hint
                          + " — add an ACT node served by a write-tool (body/command) or reading the content carry");
        }
    }
    return issues;
}

# ---------------------------------------------------------------------------
# G2 — STRUCT-COV / no-monolith, static on the COMPILED module
# ---------------------------------------------------------------------------

# The markers the mechanical half emits when a code-owned node had nothing to
# lower — no tool bound, no inline body. The ability is still generated (it has
# to be, the walker must traverse it), so its NAME appears in the module either
# way; only the marker distinguishes a real gate from a pass-through.
# The legacy spellings stay recognized: a module lowered before the AIS
# alignment carries `# CODE` / `# SENSE` markers and is just as hollow.
glob HOLLOW_MARKERS: list[str] = ["# COMPUTE ", "# OBSERVE ", "# ACT ", "# CODE ", "# SENSE "];

"""Did this node lower to a marker comment instead of to work?

`can n_compile_checkpoint … { _progress(…); # CODE compile_checkpoint; visit …; }`
is a station the walker visits and which does nothing. Scoring that `gated`
("guaranteed by construction") is strictly worse than scoring it `missing`: a
missing rule is reported, a hollow one is reported as the strongest realization
there is. Checking `("can n_" + nid) in module_src` cannot tell them apart."""
def _lowered_hollow(node_id: str, module_src: str) -> bool {
    for m in HOLLOW_MARKERS {
        if (m + node_id) in module_src { return True; }
    }
    return False;
}

# G2_OVERLOAD (determinization). One AG-IR node lowers to exactly ONE `by llm` slot
# (compiler.jac emits a single `def <slot>(...) -> <ret> by llm`), so a node
# citing N mandates asks one prompt to satisfy all N. Nothing in that slot's
# output can be attributed back to an individual mandate, so every one of them
# falls to the judge instead of being certified per-mandate — the shared-slot
# miss class. Decomposition is the fix: one node per independently-checkable
# mandate, and an owner=code gate wherever the obligation is mechanical.
#
# Counted per NODE, not off StructCov's monolithic bucket: a mega-slot node has
# a dedicated slot def, so gate_struct_cov classifies all N of its mandates
# `slotted` and the monolithic bucket stays empty on exactly the case this gate
# exists to catch.
glob DET_MAX_MANDATES: int = 6;

def det_overloaded(wf: WorkflowView) -> list[str] {
    out: list[str] = [];
    if not gate_enabled("G2_OVERLOAD") { return out; }
    for n in wf.nodes {
        if n.owner != Owner.MODEL { continue; }
        k = len(n.traces_to);
        if k > DET_MAX_MANDATES {
            out.append("G2_OVERLOAD: node '" + str(n.id) + "' folds " + str(k)
                + " mandates into ONE owner=model slot (max " + str(DET_MAX_MANDATES)
                + "). DECOMPOSE: give each independently-checkable mandate its own"
                + " node; prefer an owner=code gate for mechanical ones (exact"
                + " values, required-element checklists, format rules).");
        }
    }
    return out;
}

# G5_BLOAT (slot-prompt bloat). A slot prompt should carry the mandate and the slot's
# typed inputs -- not the document the mandate came from. Measured on the
# compliance suite: shortening bloated skill documents into ordered procedures was
# where an independent prose optimizer got its gains (dora 26k->15k chars, +18.8
# pp; soc2 25k->14k, +9.6), and its single worst regression came from DOUBLING one
# (hipaa 7.9k->14.6k, -6.9). Mandate count did not predict the direction, so the
# effect is prose volume per decision, not procedure length.
#
# The property is that a slot prompt stays BOUNDED as the source skill grows, so
# this is an absolute cap, not a ratio. A ratio would punish a short skill for
# nothing: the repo's own corpus runs 8.6%-29.1% of source length and every one of
# those prompts is small in absolute terms (164-1404 chars). The cap is set well
# clear of that ceiling -- it is here to catch a slot carrying its whole document,
# not to tune healthy ones.
glob SLOT_PROMPT_CAP: int = 6000;

def gate_slot_prompt_bloat(module_src: str) -> list[str] {
    out: list[str] = [];
    if not gate_enabled("G5_BLOAT") { return out; }
    # Block-literal sems (`sem x =\n"""..."""`) carry the resident knowledge; the
    # quoted one-liners are short by construction but measured the same way.
    pairs: list[any] = list(re.findall(r'(?s)sem ([A-Za-z_0-9]+) =\s*"""(.*?)"""', str(module_src)));
    for pr in pairs {
        nm = str(pr[0]); body = str(pr[1]);
        if len(body) > SLOT_PROMPT_CAP {
            out.append("G5_BLOAT: slot '" + nm + "' carries a " + str(len(body))
                + "-character prompt (cap " + str(SLOT_PROMPT_CAP) + ") — that is the"
                + " surrounding document, not the mandate. Scope the knowledge"
                + " resident on this node to what the slot actually reads.");
        }
    }
    return out;
}

def gate_struct_cov(spec: RuleSet, wf: WorkflowView, module_src: str) -> StructCov {
    # For each MANDATORY STEP/IO rule: how does the compiled agent realize it?
    #   gated      owner=code ability  -> guaranteed by construction
    #   slotted    dedicated model slot -> observable, model executes it
    #   monolithic folded into another slot -> model-dependent (prose-grade risk)
    #   missing    no realization at all -> a structural gap
    # monolithic/missing are ISSUES naming exactly which node to strengthen.
    sc = StructCov();
    node_by_rule: dict[str, list[AgirNode]] = {};
    for n in wf.nodes {
        for t in n.traces_to {
            cur: list[AgirNode] = list(node_by_rule.get(t, []));
            cur.append(n);
            node_by_rule[t] = cur;
        }
    }
    for r in spec.rules {
        if r.modality != Modality.MANDATORY { continue; }
        if (r.kind != RuleKind.STEP) and (r.kind != RuleKind.IO) { continue; }
        owners: list[AgirNode] = list(node_by_rule.get(r.id, []));
        if not owners {
            sc.missing.append(r.id);
            sc.issues.append("G2: MANDATORY rule '" + r.id + "' has NO realization in the graph");
            continue;
        }
        best = "";
        hollow_on: list[str] = [];
        for n2 in owners {
            nid = re.sub(r"[^0-9a-zA-Z_]", "_", str(n2.id));
            has_ability = ("can n_" + nid) in module_src;
            if not has_ability { continue; }
            if n2.owner == Owner.CODE {
                # owner=CODE only earns `gated` if the node actually lowered to
                # work. A marker-comment body is a gate in name only.
                if _lowered_hollow(str(n2.id), module_src) {
                    hollow_on.append(str(n2.id));
                    continue;
                }
                best = "gated";
                break;
            }
            if (("def " + nid + "(") in module_src) or (("def gen_" + nid + "(") in module_src) {
                if best != "gated" { best = "slotted"; }
            } elif not best { best = "monolithic"; }
        }
        if best == "gated" { sc.gated.append(r.id); }
        elif best == "slotted" { sc.slotted.append(r.id); }
        elif best == "monolithic" {
            sc.monolithic.append(r.id);
            sc.issues.append("G2: rule '" + r.id + "' realized MONOLITHICALLY (node '" + owners[0].id + "' has no dedicated slot) — split it or add a code gate");
        } elif hollow_on {
            sc.missing.append(r.id);
            sc.issues.append("G2: rule '" + r.id + "' realized HOLLOW — code node(s) [" + ", ".join(hollow_on)
                + "] lowered to a marker comment, so the station is visited but does nothing."
                + " Bind a tool (body or command) to it, or re-own the rule to MODEL.");
        } else {
            sc.missing.append(r.id);
            sc.issues.append("G2: rule '" + r.id + "' traced to node(s) that never lowered to an ability — structural gap");
        }
    }
    # G2_OVERLOAD: slot load is a property of the graph, not of this rule loop —
    # see det_overloaded for why it is counted per node.
    for _d in det_overloaded(wf) { sc.issues.append(_d); }
    return sc;
}

# ---------------------------------------------------------------------------
# G3_HIL — human-feedback gates bind on code, never on model judgment (slotted != gated)
# ---------------------------------------------------------------------------

def gate_hil_gates(wf: WorkflowView, vb: ViewBundle) -> list[str] {
    # The superpowers HIL session's sharpest finding: a model-owned approval
    # route read the human's explicit "NOT approved" and proceeded as approved.
    # A route that consumes human feedback is a MANDATE-CLASS gate: owner=code,
    # explicit guards on every branch — no model judgment between the human's
    # words and the control flow.
    issues: list = [];
    gated_nodes = [hp.node for hp in vb.hil.points];
    hil_carries: list = [];
    for n in wf.nodes {
        if n.id in gated_nodes {
            for w in n.writes { if w not in hil_carries { hil_carries.append(w); } }
        }
    }
    # In the AIS a BRANCH is always code, so the model judgment that converts a
    # gate into a suggestion arrives one step earlier: a semantic instruction
    # (typically a SELECT) reads the human's answer and the BRANCH tests ITS
    # result. That is the shape a legacy model-owned approval route canonicalizes
    # to, and the execution-type change the paper's G3 forbids.
    judged: dict[str, str] = {};
    for n in wf.nodes {
        if n.id in gated_nodes { continue; }
        if (n.owner != Owner.MODEL) and (n.ntype not in MODEL_TYPES) { continue; }
        if not [rd for rd in n.reads if rd in hil_carries] { continue; }
        for w in n.writes { judged[w] = n.id; }
    }
    for n in wf.nodes {
        if n.ntype != NodeType.BRANCH { continue; }
        feeds = [rd for rd in n.reads if rd in hil_carries];
        if feeds and (n.owner != Owner.CODE) {
            issues.append("G3_HIL: route '" + n.id + "' consumes human feedback ('" + ", ".join(feeds)
                          + "') but is model-owned — make it a BRANCH with explicit guards (e.g. contains 'approved')");
        }
        via = [rd for rd in n.reads if rd in judged];
        if via {
            src = ", ".join([judged[v] + " -> " + v for v in via]);
            issues.append("G3_HIL: BRANCH '" + n.id + "' tests a value a model step derived from human feedback ("
                          + src + ") — the human's words must bind the transition directly: guard on a"
                          + " COMPUTE/OBSERVE that parses the answer (e.g. contains 'approved'), never on a SELECT");
        }
    }
    return issues;
}

# ---------------------------------------------------------------------------
# G6_ENV — environment binding (SkillRT AOT pass 2, install-time probe)
# ---------------------------------------------------------------------------

def gate_env_binding(ir_text: str) -> list[str] {
    # A tool body's import or command that cannot resolve in THIS runtime is a
    # compile-time fact, not a runtime surprise: unprobed, it becomes a
    # ModuleNotFoundError that takes the walker down AFTER tokens are spent
    # (caught live: slack-gif-creator's unshipped `core/` — the OSP zero was a
    # crash, not a capability gap). Bind it at install time or ship it.
    issues: list = [];
    ir: any = {};
    try { ir = _load_ir(ir_text); } except Exception { return []; }
    mf = extract_manifest(ir);
    pr = probe_manifest(mf);
    for m in list(pr["missing_py"]) {
        issues.append("G6_ENV: tool(s) [" + ", ".join([str(t) for t in list(m[2])]) + "] import '" + str(m[0])
            + "' — not importable in this runtime. Bind it (jac -m pip install " + str(m[1])
            + " — plain pip targets a different interpreter) or ship the module with the agent bundle.");
    }
    for b in list(pr["missing_bin"]) {
        issues.append("G6_ENV: tool(s) [" + ", ".join([str(t) for t in list(b[1])]) + "] shell out to '" + str(b[0])
            + "' — not on PATH. Install it or embody a python fallback.");
    }
    # process-IO provenance: a tool that reads sys.argv/sys.stdin/input() takes
    # the HARNESS's process inputs, not the walker's carries — under any real
    # harness it opens foreign flags as files or hangs on EOF (caught live:
    # FileNotFoundError('--arm') across every using-superpowers cell). Inputs
    # reach a compiled tool through its params; re-author the body.
    pio = mf.get("proc_io") or {};
    for kv in pio.items() {
        issues.append("G6_ENV: tool '" + str(kv[0]) + "' reads process IO (" + str(kv[1])
            + ") — a compiled tool receives inputs via its params, not argv/stdin. Re-author the body.");
    }
    # input provenance, same family: a missing external artifact must reach the
    # graph as a ROUTE, not as an exception that unwinds the walker before any
    # slot runs (caught live: brand-guidelines scored 0 across 27 cells because
    # a fabricated deck path was opened unguarded).
    fab = mf.get("fabricated_path") or {};
    for kv2 in fab.items() {
        issues.append("G6_ENV: tool '" + str(kv2[0]) + "' invents a default input path ('"
            + str(kv2[1]) + "') when its lookup fails — that turns 'no input' into 'wrong input', "
            + "which the graph cannot tell from success. Return an empty/None sentinel and let a "
            + "BRANCH test it.");
    }
    ung = mf.get("unguarded_read") or {};
    for kv3 in ung.items() {
        issues.append("G6_ENV: tool '" + str(kv3[0]) + "' opens an external artifact ("
            + str(kv3[1]) + ") with no existence check or try — a missing file raises and takes "
            + "the walker down before any slot runs. Guard the read and report absence so a BRANCH "
            + "can handle it.");
    }
    return issues;
}

# ---------------------------------------------------------------------------
# G4_INPUT — input provenance: the location of an external artifact is an INPUT
# ---------------------------------------------------------------------------

def gate_input_provenance(ir_text: str) -> list[str] {
    # A compiled skill is called by a program, not asked in a sentence. When a
    # tool recovers the files it must open by regex over the task prose and the
    # walker declares no input for them, the caller CANNOT name them: the phrasing
    # decides, and the artifact opens whatever path the sentence mentioned first
    # (caught live: offer-letter-generator opened its own output as the template
    # and scored 0 in every cell while MCP delivery worked perfectly). The scrape
    # is a legitimate fallback; the missing declaration is the defect. autofix
    # lifts these mechanically, so a finding here means it could not be applied.
    issues: list = [];
    ir: any = {};
    try { ir = _load_ir(ir_text); } except Exception { return []; }
    if not isinstance(ir, dict) { return []; }
    mined = scraped_path_inputs(ir.get("tools"));
    if not mined { return []; }
    wlk: dict[str, any] = {};
    _w = ir.get("walker");
    if isinstance(_w, dict) { wlk = _w; }
    carries: dict[str, any] = {};
    _c = wlk.get("carries");
    if isinstance(_c, dict) { carries = _c; }
    for tn in list(mined) {
        missing: list = [];
        for n in list(mined[tn]) {
            c = carries.get(str(n));
            if isinstance(c, dict) and (str(c.get("role")) == "input") { continue; }
            if isinstance(c, dict) { continue; }
            missing.append(str(n));
        }
        if missing {
            issues.append("G4_INPUT: tool '" + str(tn) + "' mines "
                + ", ".join([("'" + str(m) + "'") for m in missing])
                + " out of the task prose, and the walker declares no input for "
                + ("them" if len(missing) > 1 else "it") + " — the caller cannot name the file, "
                + "so the sentence's word order decides which artifact is opened. Declare "
                + ("them" if len(missing) > 1 else "it")
                + " as role:input carr" + ("ies" if len(missing) > 1 else "y")
                + " (type: path) and keep the scrape as the fallback.");
        }
    }
    return issues;
}

# ---------------------------------------------------------------------------
# G6_PAR — concurrency extraction (SkillRT AOT pass 3, mechanical on the
# typed dataflow). False parallelism is a hard issue; missed parallelism is
# an opportunity the caller records (advisory — never blocks a compile).
# ---------------------------------------------------------------------------

def gate_concurrency(ir_text: str) -> dict[str, any] {
    try {
        ir = _load_ir(ir_text);
        return extract_concurrency(ir);
    } except Exception {
        return {"stages": [], "opportunities": [], "issues": [], "dlp": []};
    }
}

# ---------------------------------------------------------------------------
# COMPILE, G4 and the carry-type fix are the compiler's: `sigil check --gate`
# (src/sigil_compiler.jac gate_verdict) runs them and these read its verdict.
# COMPILE lowers the AG-IR and type-checks the module with `jac check`; G4 holds
# each carry's declared type to what produces it and what consuming code
# demands; autofix_carry_types declares the type every consumer agrees on, and
# the caller re-gates the patched text through COMPILE.
# ---------------------------------------------------------------------------

def compile_gate(ir_text: str, name: str, check: bool = True) -> CompileVerdict {
    v: dict[str, any] = {};
    try { v = gate_verdict(ir_text, name, check); }
    except LowerError as e { return CompileVerdict(ok=False, errors=str(e)); }
    c: dict[str, any] = dict(v.get("compile") or {});
    return CompileVerdict(ok=bool(c.get("ok")), module_src=str(v.get("module") or ""),
                          errors=str(c.get("errors") or ""));
}

def gate_type_unification(ir_text: str) -> list[str] {
    try { return [str(i) for i in list(g4_verdict(ir_text).get("type_unification") or [])]; }
    except LowerError as e { return ["G4: could not run: " + str(e)[:400]]; }
}

def autofix_carry_types(ir_text: str) -> dict[str, any] {
    try {
        ct: dict[str, any] = dict(g4_verdict(ir_text).get("carry_types") or {});
        fixes = [str(f) for f in list(ct.get("fixes") or [])];
        if not fixes { return {"ir_text": ir_text, "fixes": []}; }
        return {"ir_text": str(ct.get("agir") or ir_text), "fixes": fixes};
    } except LowerError { return {"ir_text": ir_text, "fixes": []}; }
}


# ---------------------------------------------------------------------------
# G1_TRACE — TRACE FAN-OUT.  A completeness check asks "does every rule have a
# realization?", which one generic element can satisfy for dozens of unrelated
# mandates at once: soc2's `append_file` tool alone claimed 37, and docx
# collapsed from 98 nodes (max claim 2) to 14 (max claim 50) while its runtime
# compliance fell to 2/15. Coverage was reported; nothing was performed.
#
# Only ACTION shapes are counted. Prohibitions legitimately fold into the slot
# they govern, so CONSTRAINT/KNOWLEDGE claims are exempt — the pathology is one
# element standing in for many distinct PROCEDURES.
# ---------------------------------------------------------------------------
glob _ACTION_SHAPES: list[str] = ["NODE", "EMBODIED_WRITE", "CODE_GATE", "LIVE_TOOL"];

def _action_rule_ids(spec: RuleSet) -> list[str] {
    # Shape membership by NAME — enum identity is not stable across the repeated
    # module loads multi-file `jac test` performs, and an identity miss here
    # silently reclassifies prohibitions as procedures.
    import from .faith { required_shape }
    out: list[str] = [];
    for r in spec.rules {
        if str(required_shape(r.kind, r.modality, r.binds).name) in _ACTION_SHAPES {
            out.append(r.id);
        }
    }
    return out;
}


def gate_trace_inflation(spec: RuleSet, ir_text: str) -> list[str] {
    cap = int(os.environ.get("SIGIL_INFL_CAP", "12"));
    try { ir = _load_ir(ir_text); } except Exception { return []; }
    if not isinstance(ir, dict) { return []; }
    action = set(_action_rule_ids(spec));
    if not action { return []; }
    issues: list[str] = [];

    def _claims(tr: any) -> list[str] {
        if isinstance(tr, list) { return [str(x) for x in tr]; }
        return [str(tr)] if tr else [];
    }

    for n in (ir.get("nodes") or []) {
        if not isinstance(n, dict) { continue; }
        got = [t for t in _claims(n.get("traces_to")) if t in action];
        if len(got) > cap {
            issues.append("G1_TRACE: node '" + str(n.get("id", "?")) + "' claims " + str(len(got))
                + " distinct procedural rules (" + ", ".join(got[:4]) + ", ...) — one element cannot"
                + " perform them all; decompose it so each procedure has its own realization");
        }
    }
    tools = ir.get("tools") or {};
    if isinstance(tools, dict) {
        for (tname, td) in tools.items() {
            if not isinstance(td, dict) { continue; }
            got = [t for t in _claims(td.get("traces_to")) if t in action];
            if len(got) > cap {
                issues.append("G1_TRACE: tool '" + str(tname) + "' claims " + str(len(got))
                    + " distinct procedural rules (" + ", ".join(got[:4]) + ", ...) — a generic tool"
                    + " standing in for many procedures is coverage without performance");
            }
        }
    }
    return issues;
}


# ---------------------------------------------------------------------------
# G2_EMBODY — ARTIFACT EMBODIMENT.  When a rule's verbatim quote names a bundle file
# ("Run `scripts/completeness_checker.py`", "Use `references/common_saas_controls.md`"),
# the realization must actually touch THAT file. Nothing in the faithfulness
# closure relates rule text to the element claiming it, so soc2 compiled to a
# graph that mentions neither script anywhere and still reported faithful.
#
# Satisfied by any of: a tool body/command naming the artifact, a node doc
# naming it, or a knowledge item traced to the rule carrying real content
# (embodying the reference verbatim is a legitimate alternative to reading it).
# ---------------------------------------------------------------------------
def gate_artifact_embodiment(spec: RuleSet, ir_text: str) -> list[str] {
    import from .skeleton { artifacts_in }
    import from .faith { parse_ir, required_shape }
    try { pir = parse_ir(ir_text); } except Exception { return []; }
    issues: list[str] = [];
    for r in spec.rules {
        if str(required_shape(r.kind, r.modality, r.binds).name) == "OPTIONAL" { continue; }
        arts = artifacts_in(r.quote);
        named: list[str] = list(arts[0]) + list(arts[1]);
        if not named { continue; }
        for art in named {
            base = os.path.basename(str(art));
            seen: bool = False;
            # Any embodied tool naming the artifact counts — the binding is what
            # matters, not which rule id that tool happens to carry.
            for t in pir.tools {
                if (base in t.body) or (base in t.command) { seen = True; }
            }
            for n in pir.nodes {
                if (r.id in n.traces_to) and (base in n.doc) { seen = True; }
            }
            for k in pir.knowledge {
                if (r.id in k.traces_to) and (len(k.content.strip()) > 40) { seen = True; }
            }
            if not seen {
                issues.append("G2_EMBODY: rule '" + r.id + "' names the bundle artifact '" + str(art)
                    + "' but no realization touches it — bind a tool that runs/reads that exact"
                    + " file (or embody its content verbatim in a knowledge item traced to '"
                    + r.id + "'): " + str(r.quote)[:90]);
            }
        }
    }
    return issues;
}

# ---------------------------------------------------------------------------
# G2_FLOW / G2_ORDER — represented constraints. The paper's AG-IR "represents
# constraints on relationships among instructions" (arXiv 2607.27309 §3.1-3.2):
# "never place PHI in logs" is realized by excluding every represented path
# that supplies a PHI-carrying value to a logging ACT, and an ordering mandate
# by making the later step unreachable except through the earlier one. A
# prohibition folded into a slot's prose is advice; these are checked on the
# program itself.
#
#   constraints:
#     - id: no_phi_in_logs
#       kind: forbid_flow        # values derived from `from` never reach `to`
#       from: [phi_record]       # carries (the sources)
#       to: [write_log]          # instruction ids (the sinks)
#       through: [redact_phi]    # optional: instructions whose writes are clean
#     - id: baa_before_send
#       kind: require_before     # every path from the entry to `after`
#       before: check_baa        # passes through `before`
#       after: transmit
#
# The data plane is derived (spec §5.1): an instruction that reads a derived
# value makes everything it writes derived, unless it is listed in `through`.
# Conservative on purpose — a value that MIGHT carry the prohibited content is
# treated as carrying it, because the alternative is a green check over a leak.
# ---------------------------------------------------------------------------

def _cslist(v: any) -> list[str] {
    if isinstance(v, list) { return [str(x) for x in v if str(x).strip()]; }
    if (v is None) or (not str(v).strip()) { return []; }
    return [str(v)];
}

def gate_constraints(ir_text: str) -> list[any] {
    # -> [[gate_id, message], ...]
    out: list[any] = [];
    try { ir = _load_ir(ir_text); } except Exception { return out; }
    cons = ir.get("constraints");
    if not isinstance(cons, list) { return out; }
    nodes: list[any] = [n for n in (ir.get("nodes") or []) if isinstance(n, dict)];
    by_id: dict[str, any] = {};
    for n in nodes { by_id[str(n.get("id"))] = n; }
    wk = ir.get("walker") if isinstance(ir.get("walker"), dict) else {};
    cv = wk.get("carries");
    carry_names: list[str] = [str(k) for k in cv] if isinstance(cv, dict) else [];
    if isinstance(cv, list) {
        for e in cv {
            if isinstance(e, dict) {
                ks = list(e);
                if (len(ks) == 1) and isinstance(e[ks[0]], dict) { carry_names.append(str(ks[0])); }
                elif e.get("name") { carry_names.append(str(e.get("name"))); }
            }
        }
    }
    succ: dict[str, list[str]] = {};
    for e in (ir.get("edges") or []) {
        if not isinstance(e, dict) { continue; }
        f = str(e.get("from")); t = str(e.get("to"));
        if f not in succ { succ[f] = []; }
        succ[f].append(t);
    }
    entry_id = str(nodes[0].get("id")) if nodes else "";
    for (ci, c) in enumerate(cons) {
        if not isinstance(c, dict) { continue; }
        cid = str(c.get("id") or ("#" + str(ci + 1)));
        kind = str(c.get("kind") or "").strip().lower();
        if kind == "forbid_flow" {
            if not gate_enabled("G2_FLOW") { continue; }
            srcs = _cslist(c.get("from"));
            sinks = _cslist(c.get("to"));
            through = _cslist(c.get("through"));
            bad_refs = [s for s in srcs if s not in carry_names] + [s for s in sinks + through if s not in by_id];
            if (not srcs) or (not sinks) or bad_refs {
                out.append(["G2_FLOW", "G2_FLOW: constraint '" + cid + "' cannot be checked — it needs `from` carries and `to` instructions that exist"
                            + ((" (unknown: " + ", ".join(bad_refs) + ")") if bad_refs else "") + "."]);
                continue;
            }
            tainted: list[str] = list(srcs);
            grew = True;
            while grew {
                grew = False;
                for n in nodes {
                    if str(n.get("id")) in through { continue; }
                    if [r for r in _cslist(n.get("reads")) if r in tainted] {
                        for w in _cslist(n.get("writes")) {
                            if w not in tainted { tainted.append(w); grew = True; }
                        }
                    }
                }
            }
            for sk in sinks {
                hit = [r for r in _cslist(by_id[sk].get("reads")) if r in tainted];
                if hit {
                    out.append(["G2_FLOW", "G2_FLOW: constraint '" + cid + "' — instruction '" + sk + "' reads ["
                                + ", ".join(hit) + "], derived from [" + ", ".join(srcs)
                                + "]: the represented program reaches the prohibited flow. Remove the read, or route the value through an instruction listed in `through` that removes the prohibited content."]);
                }
            }
        } elif kind == "require_before" {
            if not gate_enabled("G2_ORDER") { continue; }
            before = str(c.get("before") or "").strip();
            after = str(c.get("after") or "").strip();
            if (before not in by_id) or (after not in by_id) {
                out.append(["G2_ORDER", "G2_ORDER: constraint '" + cid + "' cannot be checked — `before` and `after` must name existing instructions."]);
                continue;
            }
            # reach `after` from the entry with `before` removed
            seen: list[str] = [];
            stack: list[str] = [entry_id] if (entry_id and (entry_id != before)) else [];
            while stack {
                cur = stack.pop();
                if cur in seen { continue; }
                seen.append(cur);
                for nx in succ.get(cur, []) {
                    if (nx != before) and (nx not in seen) { stack.append(nx); }
                }
            }
            if after in seen {
                out.append(["G2_ORDER", "G2_ORDER: constraint '" + cid + "' — '" + after
                            + "' is reachable from the entry without passing through '" + before
                            + "'. Make every path to '" + after + "' run '" + before + "' first."]);
            }
        } else {
            out.append(["G2", "G2: constraint '" + cid + "' has kind '" + kind
                        + "' — the AG-IR constraint kinds are forbid_flow and require_before."]);
        }
    }
    return out;
}
