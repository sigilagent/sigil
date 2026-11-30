"""Skeleton-first authoring, Phase 0 — mechanical, no LLM.

The one-shot author must hold every rule of a skill in one context and emit a
complete AG-IR. Past a few dozen rules it stops being able to: either it drops
mandates (the gate then refuses to eject) or it "covers" them by pointing a
handful of generic nodes at dozens of rule ids (the gate passes, and the agent
does none of it at run time).

Both are failures of the same step: asking a model to achieve COMPLETENESS.
Completeness is mechanical — `faith.required_shape` already says exactly what
shape each rule kind demands, and the gate's own drop messages spell out the
missing stub. This module inverts that function: one correctly-shaped stub per
required rule, so completeness holds BY CONSTRUCTION. The model's job shrinks to
what it is actually good at — filling stubs in with content, region by region.

Binding is SPECIFIC, not generic. `Rule.quote` is the verbatim skill span, so a
rule that says "Run `scripts/completeness_checker.py`" carries the artifact path
in its own text: the stub is bound to THAT script mechanically. This is what
makes embodiment provable instead of hoped-for.
"""

import os;
import yaml;

import from .spec_loop { Rule, RuleSet }
import from .lift_types { RuleKind, Modality }
import from .faith { required_shape }

import from .skeleton_py { _artifacts, _mk_stub, emit_yaml }


def artifacts_in(quote: str) -> any {
    # (read, run) bundle artifacts this rule's verbatim span names.
    return _artifacts(quote);
}


def shape_name(r: Rule) -> str {
    # The realization shape this rule REQUIRES, as a plain string.
    #
    # Compared by NAME, never by enum identity: under multi-file `jac test` a
    # module can be loaded more than once, and two loads of the same enum are
    # not identical objects. Identity comparison then silently falls through to
    # a default — which is how a prohibition ends up classed as a procedure.
    return str(required_shape(r.kind, r.modality, r.binds).name);
}


def stub_specs(spec: RuleSet) -> list[any] {
    # One stub spec per REQUIRED rule, in spec order. OPTIONAL rules (discretionary,
    # non-agent-bound) are carried as nothing — the gate does not demand them.
    out: list[any] = [];
    for r in spec.rules {
        sh = shape_name(r);
        if sh == "OPTIONAL" { continue; }
        coh = str(r.cohesion.name);
        out.append(_mk_stub(r.id, sh, r.statement, r.quote, r.condition, coh));
    }
    return out;
}


def skeleton_ir(spec: RuleSet, name: str, description: str = "") -> str {
    # Phase 0: the mechanically complete skeleton. Deterministic — no LLM.
    stubs = stub_specs(spec);
    desc = description if description else ("Compiled from the " + str(spec.skill_name) + " skill.");
    return str(emit_yaml(stubs, name, desc, spec.sub_resources));
}


def coverage(spec: RuleSet) -> dict[str, any] {
    # What the skeleton is obliged to cover, by shape — a compile-time report.
    counts: dict[str, any] = {};
    required: list = [];
    for r in spec.rules {
        sh = shape_name(r);
        counts[sh] = counts.get(sh, 0) + 1;
        if sh != "OPTIONAL" { required.append(r.id); }
    }
    return {"by_shape": counts, "required_ids": required, "n_required": len(required),
            "n_rules": len(spec.rules)};
}
