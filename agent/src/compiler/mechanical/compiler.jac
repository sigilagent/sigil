"""AG-IR -> OSP transpiler (the LOWER step, mechanized) — native Jac.

Reads an `agent.ir` (YAML; the typed graph, four views) and emits an `agent.jac`
(OSP: nodes + edges + walker) per the lowering table in
docs/skill-to-agent-pipeline.md Part B. It lowers the IR *as written* into a
compiling, runnable scaffold — it does NOT reproduce the post-hoc, benchmark-
hardened tool bodies of the hand-lowered production agents (those bug-fixes are
not in the IR and are out of scope for a mechanical transpile).

Written in pure Jac, importing Python stdlib directly. The *generated* agents
carry Python for verbatim tool bodies — the faithful "run the skill's
prescribed snippet, can't drift" choice (pipeline B.4). Emitters write it as
`::py::` blocks and pyembed.embed_py_blocks rewrites them last, since jac 0.40
removed inline Python.

Public API (used by the playground backend):
    transpile_ir(ir_text: str, name: str) -> str        # IR YAML -> .jac source

CLI / test harness:
    jac run transpiler.jac                               # transpile every agent*.ir in the repo
"""

import os;
import re;
import from .toolib { builtin, builtin_names, builtin_catalogue }
import from .envbind { extract_manifest, preflight_src, runpy_src, exec_subprocess_tools }
import from .pyembed { embed_py_blocks }
import from .agir_expand { expand as agir_expand, status_carry as escalate_status_carry }
import from src.sigil_agir_yaml { load_agir }
import from src.sigil_ais { PSEUDO_TOOLS }
import glob as _glob;
import textwrap;
import traceback;
import yaml;

# The instructions that lower to a `by llm()` slot: the four semantic opcodes, and
# DELEGATE, which is the same slot with a tool surface (paper Table 3).
glob GEN_TYPES: list[any] = ["GENERATE", "SELECT", "EXTRACT", "MUTATE", "DELEGATE"];

# guard values that mean "unconditional" — never lower as a literal condition
glob GUARD_SENTINELS: list[any] = ["", "otherwise", "default", "else", "always", "true", "_"];
# The left side of a guard: a carry, then any mix of `.field`, `['key']` /
# `["key"]` / `[0]` and `.get('key')`. A dict carry is read by key in the IR as
# often as an obj carry by field, and a guard on `ctx['has_topic']` that the
# lowerer could not parse became `True` — on BOTH arms of the route, so every
# run took the first one (caught live: a topic logger that always asked for its
# topic, given one, and never searched).
glob GUARD_PATH: str = r"[A-Za-z_]\w*(?:\.\w+(?:\(\s*(?:'[^']*'|\"[^\"]*\")\s*\))?|\[\s*(?:'[^']*'|\"[^\"]*\"|-?\d+)\s*\])*";

# Max carries handed to a by-llm slot. ONE constant on purpose: the slot's
# declared arity and every call site that invokes it must agree, and when this
# was duplicated as a bare `[:6]` in seven places, raising one emitted an
# 8-param slot called with 6 arguments. It also has to be generous enough not
# to silently drop declared reads — a verification-gate repair reads the
# attempt plus one verdict per check and blows straight past six.
glob SLOT_ARITY_CAP: int = 12;

# Per-slot output budget. An uncapped slot has no reason to stop: measured on the
# compliance suite, slots ran to 30-70k characters and a weak model's graph
# stalled part-way through -- the nodes downstream never fired at all, and the
# cell scored as non-compliance rather than as the stall it was. Capping the
# slots took those cells to 100. The budget is derived from the slot's DECLARED
# output type, which is the mechanical form of "answer only this".
#
# TRUNCATION IS THE COST, and it is worth stating plainly: byllm surfaces
# `finish_reason == "length"` as an error only for TOOL CALLS (it retries them);
# a truncated plain-text answer comes back as ordinary content. So a budget that
# is too small silently shortens a deliverable. Hence two rules here:
#   - types that BOUND their own output (enum, bool, int, float) get tight caps
#     they cannot legitimately exceed -- pure protection, no truncation risk;
#   - prose gets PROSE_BUDGET, the value measured sufficient on the suite, not a
#     value chosen to be tidy. Raise it before suspecting the model.
glob PROSE_BUDGET: int = 2500;
# Scalars/enums used to get 8/16/32 tokens. A reasoning runtime (glm-5.2) spends
# its first tokens thinking and the budget was gone before the answer: 17 typed-
# output failures across the glm arm (8 float, 3 bool, 3 dict, 2 int, 1 list).
# Measured: bool/int/float/list all answer at 64; 96 leaves headroom and costs
# nothing on a non-reasoning model (it stops at the value anyway).
glob BUDGET_BY_KIND: dict[str, any] = {
    "bool": 96, "int": 96, "float": 96,
    "enum": 96,          # one member name (+ a reasoning model's preamble)
    "obj": 1500,         # a filled schema
    "list": 2000,
};

def _slot_budget(ret: str, types: any) -> int {
    # 0 means "no cap" to byllm's filter_params, and is how the operator turns
    # the whole feature off without the emitter growing a second code path.
    env = str(os.environ.get("SIGIL_SLOT_BUDGET", "")).strip().lower();
    if env in ["0", "off", "false", "no"] { return 0; }
    r = str(ret).strip();
    if r in ["bool", "int", "float"] { return int(BUDGET_BY_KIND[r]); }
    if r.startswith("list[") or (r == "list") { return int(BUDGET_BY_KIND["list"]); }
    # a dict return is a filled schema, the same shape of answer as an object --
    # bounded by its keys, not open prose.
    if r.startswith("dict[") or (r == "dict") { return int(BUDGET_BY_KIND["obj"]); }
    if r in types {
        k = str(types[r].get("kind") or "");
        if k == "enum" { return int(BUDGET_BY_KIND["enum"]); }
        if k == "object" { return int(BUDGET_BY_KIND["obj"]); }
    }
    # prose (str, or anything that fell back to it)
    if env.isdigit() and int(env) > 0 { return int(env); }
    return int(PROSE_BUDGET);
}

# Tool params that name a DESTINATION rather than a value — an ACT tool's write
# path. Kept in sync with the `ppar` sniff in the embodiment ladder.
glob PATH_PARAMS: list[any] = ["path", "out", "dest", "outfile", "filename", "file",
    "out_path", "output_path", "outpath", "target", "target_path", "dest_path"];

# Exact names were never enough: a skill names its locations in its own domain
# terms — `input_media`/`output_media` (ffmpeg), `image_paths` (object-counter),
# `wav_path`, `script_path`. None matched, so no input carry was minted and the
# artifact shipped _EJ_PARAM_KEYS = [] with the filename mined from the task
# sentence. Match the SHAPE of the name as well as the name, and keep content
# params out of it — binding content to a path param is the misbinding that
# wrote a 0-byte file named after its own contents.
glob _PATH_SUFFIXES: list[any] = ["_path", "_paths", "_file", "_files", "_dir",
    "_folder", "_media", "_image", "_images", "_doc", "_workbook"];

def is_path_param(name: any) -> bool {
    n = str(name or "").lower();
    if not n { return False; }
    if n in CONTENT_PARAMS { return False; }
    if n in PATH_PARAMS { return True; }
    for suf in _PATH_SUFFIXES {
        if n.endswith(suf) { return True; }
    }
    if n.startswith("input_") or n.startswith("output_") or n.startswith("dest_") {
        return True;
    }
    return False;
}

# Tool params that carry the CONTENT being written. A write tool's content param
# must bind to the node's content carry BY ROLE — the blind positional fallback
# bound reads[0] (the content) to `path` and left `content` None, so every
# compiled deliverable was a 0-byte file named after its own content (caught
# live: algorithmic-art wrote an empty file literally called "Organic Fusion").
glob CONTENT_PARAMS: list[any] = ["content", "text", "data", "body", "code",
    "source", "markdown", "html", "payload"];

def _pathish_carry(name: any) -> bool {
    nl = str(name).lower();
    if nl in ["task"] { return False; }
    for sfx in ["_path", "_file", "_filename", "_dest", "_out", "_target"] {
        if nl.endswith(sfx) { return True; }
    }
    return ("path" == nl) or ("filename" == nl);
}

# Embodiment-ladder rung-3 fallbacks recorded during a transpile: tools with no
# runnable body that were lowered to the scoped GENERATE author-run envelope instead
# of a silent `pass`. Reset per _transpile; reported by _main (loud, not silent).
glob _FALLBACKS: list = [];

# Carries written by one node and READ by another: scratch files on the way to
# the deliverable, never the deliverable itself. Reset per transpile, like
# _FALLBACKS, and consulted by _bind_args before it mines a name out of the task.
glob _INTERMEDIATES: list[any] = [];

# Jac/Python reserved words that must not be emitted as bare identifiers.
glob RESERVED: list[any] = [
    "True", "False", "None", "and", "or", "not", "in", "is", "if", "else",
    "elif", "for", "while", "def", "class", "return", "import", "from", "as",
    "walker", "node", "edge", "obj", "has", "can", "with", "visit", "spawn",
    "report", "root", "global", "nonlocal", "lambda", "del", "try", "except",
    "async", "await", "yield", "pass", "enum", "sem", "here", "self", "visitor"
];

# binding convention: agent.ir tool-body bare-names -> OpArgs accessors (pdf §tools)
glob BIND: dict[str, any] = {
    "input": "args.inputs[0] if args.inputs else None",
    "inputs": "args.inputs",
    "out": "_clean_path(args.output_spec.path)",
    "out_dir": "_clean_path(args.output_spec.path)",
    "out_prefix": "_clean_path(args.output_spec.path)",
    "layout": "False"
};

# ---------------------------------------------------------------------------
# coercion + string helpers — keep everything `any` to dodge dict/list generics
# ---------------------------------------------------------------------------
def _list(x: any) -> any {
    return x if x else [];
}

def _dict(x: any) -> any {
    return x if x else {};
}

# normalize a value (None | str | list) to a list[str]
def _aslist(x: any) -> list[any] {
    if x is None { return []; }
    if isinstance(x, list) { return [str(i) for i in x]; }
    return [str(x)];
}

# Every mapping section of an AG-IR — `types`, `tools`, `knowledge`, the walker's
# `carries`, a type's `fields` — reaches the emitters through here, as [name, spec].
#
# The contract asks for a mapping (`upcase: {sig: ...}`), but YAML makes a sequence
# of dicts just as natural and an authoring model reaches for `- name: upcase` often
# enough that it was the single most common way a compile died: `dd[k]` indexed a
# list with a dict, and the TypeError named no section, so the repair loop re-authored
# the same shape three times and gave up. All three spellings lower the same way now:
#
#     tools: {upcase: {sig: ...}}          # the contract
#     tools: [{name: upcase, sig: ...}]    # sequence, name inline
#     tools: [{upcase: {sig: ...}}]        # sequence of single-entry mappings
glob _NAME_KEYS: list[any] = ["name", "id", "key"];

def _items(d: any) -> any {
    r = [];
    dd = d if d else {};
    if isinstance(dd, list) {
        i = 0;
        for e in dd {
            i += 1;
            if not isinstance(e, dict) { r.append([str(e), {}]); continue; }
            ks = list(e);
            # `- upcase: {...}` — one entry whose value is the spec itself
            if (len(ks) == 1) and isinstance(e[ks[0]], dict) { r.append([str(ks[0]), e[ks[0]]]); continue; }
            named = "";
            for nk in _NAME_KEYS { if (not named) and e.get(nk) { named = str(nk); } }
            if not named {
                # Fail with the shape problem, not a TypeError 40 frames down: this
                # message is what the repair pass gets handed, so it has to say what
                # to change.
                raise ValueError(
                    "AG-IR shape: a mapping section was written as a list, and entry #" + str(i)
                    + " has no name — its keys are " + str(sorted([str(k) for k in ks]))[:120]
                    + ". Write the section as a mapping (`<name>: {...}`), or give every"
                    + " entry a `name:` key."
                );
            }
            r.append([str(e.get(named)), {k: e[k] for k in e if k != named}]);
        }
        return r;
    }
    for k in dd { r.append([k, dd[k]]); }
    return r;
}

def _j(sep: str, items: any) -> str {
    return sep.join([str(x) for x in items]);
}

def _toolfn_prefix(nm: any) -> str {
    # an IR tool named `_progress` must not become `__progress` — a double
    # leading underscore triggers python name-mangling inside the walker class
    return "_" + str(_safe(nm)).lstrip("_");
}

def _camel(s: any) -> str {
    parts = [p for p in re.split(r"[^0-9a-zA-Z]+", str(s)) if p];
    out = "";
    for p in parts { out += str(p).capitalize(); }
    return out;
}

def _safe(s: any) -> str {
    r = str(re.sub(r"[^0-9a-zA-Z_]", "_", str(s)));
    if r and r[0:1].isdigit() { r = "_" + r; }
    if r in RESERVED { r = r + "_"; }
    return r;
}

# Node archetype name from a node id. Must not collide with a TYPE name
# (an `obj`/`enum`), or `node X {}` clashes with `obj X {}` (E0077). e.g.
# mcp-builder has node id `plan` AND type `Plan`.
def _arch(nid: any, types: any) -> str {
    c = _camel(nid);
    if c in list(types) { return c + "Nd"; }
    return c;
}

# A cognitive slot is named after its node; if that collides with a walker carry
# of the same name, prefix it so the module def and the field don't shadow.
def _slot_name(nid: any, carries: any) -> str {
    s = _safe(nid);
    if s in list(carries) { return "gen_" + s; }
    return s;
}

# SPAWN worker-slot name (the by-llm slot one sibling walker runs). Derived from
# the node id only, so _emit_slots and _emit_walker agree without threading state.
def _spawn_worker(nid: any) -> str {
    return _safe(str(nid)) + "_worker";
}

def _q(s: any) -> str {
    t = "" if s is None else str(s);
    t = t.replace("\\", "\\\\");
    t = t.replace("\"", "\\\"");
    t = t.replace("\n", " ");
    t = t.replace("\r", " ");
    return "\"" + t + "\"";
}

def _block_lit(s: any) -> str {
    t = "" if s is None else str(s);
    t = t.replace("\\", "\\\\");
    t = t.replace("\"\"\"", "\\\"\\\"\\\"");
    # a leading/trailing quote in the content abuts the triple-quote delimiter
    # (\"\"\"\" -> unterminated string) — pad with a newline, harmless for sems/knowledge
    lead = "\n" if t.startswith("\"") else "";
    tail = "\n" if t.endswith("\"") else "";
    return "\"\"\"" + lead + t + tail + "\"\"\"";
}

# Sanitize a sig param token to a valid Python identifier (sigs sometimes use
# CLI-ish notation: `[out_prefix]`, `[--cols N]`, `model_id?`).
def _param(nm: any) -> str {
    r = str(re.sub(r"[^0-9a-zA-Z_]", "_", str(nm))).strip("_");
    if not r { return "_arg"; }
    if r[0:1].isdigit() { r = "_" + r; }
    return r;
}

def _parse_sig(sig: any) -> list[any] {
    if not sig { return [[], "any"]; }
    m: any = re.match(r"\s*\((.*?)\)\s*(->\s*(.*))?$", str(sig).strip());
    if not m { return [[], "any"]; }
    params_raw = str(m.group(1)).strip();
    ret = str(m.group(3) or "any").strip();
    params: list = [];
    if params_raw {
        for p in params_raw.split(",") {
            raw = p.split("=")[0].split(":")[0].strip();   # drop default + type ann
            nm = _param(raw);
            if nm and (nm not in params) { params.append(nm); }
        }
    }
    return [params, ret];
}

# IR type string -> [jac_type, default_expr]. Honors B.2 (no `T|None`; sentinels).
def _jac_type(tstr: any, types: any) -> list[any] {
    if tstr is None { return ["any", "None"]; }
    t = str(tstr).strip().rstrip("?").strip();
    base = t.split("[")[0].split("|")[0].strip();
    if base in types {
        kind = types[base].get("kind");
        if kind == "enum" {
            members = _list(types[base].get("members") or ["OTHER"]);
            m0 = members[0];
            return [base, f"{base}.{m0}"];
        }
        # Only enum and object types are DECLARED in the emitted module (see the
        # type-emission pass). Any other kind names an external Python class the
        # IR merely refers to — typing a carry with it emitted
        #     has doc_in: DocxDocument = DocxDocument();
        # against a name that exists nowhere in the module, so the walker died at
        # instantiation with NameError and every cell scored 0 (offer-letter/docx,
        # observed live). An undeclared type is `any`, exactly as an unknown one.
        if kind == "object" { return [base, f"{base}()"]; }
        return ["any", "None"];
    }
    me: any = re.match(r"enum\{(.+)\}", t);
    if me {
        first = str(me.group(1)).split(",")[0].strip();
        return ["str", _q(first)];
    }
    ml: any = re.match(r"list\[(.+)\]", t);
    if ml {
        inner = str(ml.group(1)).strip();
        ib = inner.split("|")[0].strip();
        if ib == "int" { return ["list[int]", "[]"]; }
        if ib in ["str", "path"] { return ["list[str]", "[]"]; }
        if ib in types { return [f"list[{ib}]", "[]"]; }
        return ["list[any]", "[]"];
    }
    if "|" in t { return ["any", "None"]; }
    mapping: dict[str, any] = {
        "str": ["str", "\"\""], "path": ["str", "\"\""],
        "int": ["int", "0"], "float": ["float", "0.0"],
        "bool": ["bool", "False"], "any": ["any", "None"],
        # jac >=0.37 rejects a bare generic (E1036): the emitted artifact names
        # its element types, `any` where the IR left them open
        "dict": ["dict[str, any]", "{}"], "list": ["list[any]", "[]"]
    };
    if t in mapping { return list(mapping[t]); }
    return ["any", "None"];
}

def _bind_arg(param: any, arg_fields: any, sense: bool = False) -> str {
    p = str(param);
    pl = p.lower();
    if p in BIND { return str(BIND[p]); }
    if p in arg_fields { return f"args.{p}"; }
    # CHANGE (binding layer): fuzzy-match a tool param to an OpArgs field or a command
    # literal, so pipeline/command dispatch threads real data instead of None.
    if pl.startswith("input") or pl in ["src", "source"] { return "(args.inputs[0] if args.inputs else None)"; }
    if pl.startswith("original") { return "(args.inputs[0] if args.inputs else None)"; }
    if pl.startswith("output") or pl in ["out", "dest", "outfile", "filename", "file"] { return "_clean_path(args.output_spec.path)"; }
    if pl.startswith("unpacked") { return "\"unpacked/\""; }
    # a bare `path` is role-ambiguous: a SENSE tool's path is an INPUT (prefer
    # an explicit OpArgs input, else the task-named source via _inname — the
    # dispatcher used to bind None here and the tool's own guard killed the
    # run); an ACT tool's path is its DESTINATION, same as the output family.
    if pl in ["path", "in_path", "input_path", "src_path", "source_path", "file_path", "filepath"] {
        if sense {
            return "(args.inputs[0] if getattr(args, \"inputs\", None) else _inname(getattr(args, \"task\", \"\") or \"\"))";
        }
        return "_clean_path(args.output_spec.path)";
    }
    # strip a trailing _<ext>/_dir/_path and retry against the fields/BIND.
    base = re.sub(r"_(pptx|docx|xlsx|pdf|md|html|js|dir|path|file)$", "", pl);
    if base != pl {
        if base in arg_fields { return f"args.{base}"; }
        if base in BIND { return str(BIND[base]); }
        if base.startswith("input") { return "(args.inputs[0] if args.inputs else None)"; }
        if base.startswith("output") { return "_clean_path(args.output_spec.path)"; }
    }
    return "None";
}

# Bind a tool param to a WALKER-CARRY expression for faithful node-level dispatch:
#   carry of that name        -> self.<carry>
#   field of an object carry  -> self.<carry>.<field>   (e.g. width -> self.spec.width)
#   field of the OpArgs carry  -> self.args.<field>
#   otherwise                 -> None
# This threads real data (frames, builder, spec.width, …) node-to-node instead of
# routing everything through the args-only dispatcher (which passes None for data).
def _bind_carry_arg(param: any, carries: any, types: any) -> str {
    p = str(param);
    ck = list(carries);
    if p in ck { return "self." + _safe(p); }
    for kv in _items(carries) {
        cname = str(kv[0]);
        c = kv[1];
        if not isinstance(c, dict) { continue; }
        base = str(c.get("type", "")).split("[")[0].split("|")[0].strip();
        if (base in types) and (types[base].get("kind") == "object") {
            for fkv in _items(types[base].get("fields")) {
                if str(fkv[0]) == p { return "self." + _safe(cname) + "." + _safe(p); }
            }
        }
    }
    return "None";
}

# Standard: a TERMINAL node serializes the produced carries into `report`, never a
# constant. Build `f"<name>[{enum}] k=v ..."` over the enum/op carry + deliverable
# carries (writes of ACT·artifact nodes, plus common output names).
def _terminal_report(name: any, ir: any, carries: any, types: any) -> str {
    ck = list(carries);
    enumc = "";
    for kv in _items(carries) {
        c = kv[1];
        if not isinstance(c, dict) { continue; }
        base = str(c.get("type", "")).split("[")[0].split("|")[0].strip();
        if (base in types) and (types[base].get("kind") == "enum") { enumc = str(kv[0]); break; }
    }
    deliv: list = [];
    for nn in _list(ir.get("nodes")) {
        if not isinstance(nn, dict) { continue; }
        if (str(nn.get("type", "")) == "ACT") and ("artifact" in str(nn.get("surface", ""))) {
            for w in _list(nn.get("writes")) {
                if (w in ck) and (str(w) != "report") and (str(w) not in deliv) { deliv.append(str(w)); }
            }
        }
    }
    # "summary" earns its slot the hard way: it is what LIFT names the final
    # digest/answer carry when nothing is literally called "result" (caught live:
    # hackernews' summary was built one node before TERMINAL and never reported).
    for nm in ["artifact", "deliverable", "result", "summary", "comm", "eval_xml", "package_path", "showcase", "valid"] {
        if (nm in ck) and (nm not in deliv) { deliv.append(nm); }
    }
    head = str(name) + (("[{self." + _safe(enumc) + "}]") if enumc else "");
    parts: list[any] = [head];
    # Surface each delivered carry's CONTENT (via _artifact_text), not its file path —
    # delivery ops return the path of what the script wrote; the caller wants the answer.
    # ...and the run's own ASSESSMENT text: the review/validation/notes carries a pipeline
    # produces near its end. A report that lists only file paths hid the substance —
    # citation-management's validation JSON and review notes said which records failed to
    # resolve, but the caller saw "report_file=" and nothing else. Latest-produced first, 3 max.
    _notes: list = [];
    for kv2 in _items(carries) {
        c2 = kv2[1];
        nm2 = str(kv2[0]);
        if not isinstance(c2, dict) { continue; }
        if nm2 in deliv or nm2 == "task" or nm2 == "report" { continue; }
        if str(_jac_type(c2.get("type"), types)[0]) != "str" { continue; }
        if not re.search(r"(review|notes|analysis|findings|assessment|diagnos|report_json|verdict|explanation|rationale|critique|_report|report_|_check|check_|criteria|constants|completeness|compliance|delivery|deliverab)", nm2.lower()) { continue; }
        if not c2.get("produced_by") { continue; }
        _notes.append(nm2);
    }
    for nn2 in list(reversed(_notes))[:3] { parts.append(str(nn2) + "={str(self." + _safe(str(nn2)) + ")[:3000]}"); }
    for d in deliv[:4] { parts.append(str(d) + "={_artifact_text(self." + _safe(str(d)) + ", 1200)}"); }
    if (not enumc) and (not deliv) {
        # NEVER a bare constant (standard 3T): serialize the produced carries so
        # the report carries evidence of what the run actually made. Empty-handed
        # runs then LOOK empty-handed instead of reporting "done".
        #
        # WHICH produced carries is the trap. prod[:5] took the FIRST five in
        # carry-table order — pipeline order — so the report was all early
        # plumbing (ledger paths, fetch URLs) and never the answer, which a
        # pipeline produces LAST (caught live: hackernews' n_done reported
        # ledger_path/seen_ids while self.summary sat unread one field away;
        # the grounded eval graded that report 15/100, correctly). The
        # deliverables are the carries the pipeline does NOT consume: produced,
        # read by no node — sinks. Report sinks, latest producer first; only if
        # every produced carry is re-read, fall back to ALL produced, still
        # latest first — the terminal answer leads either way.
        reads_all: dict[str, any] = {};
        prod_at: dict[str, any] = {};   # node id -> position, to order carries by producer
        pos = 0;
        for nn2 in _list(ir.get("nodes")) {
            if not isinstance(nn2, dict) { continue; }
            for rd in _list(nn2.get("reads")) { reads_all[str(rd)] = True; }
            prod_at[str(nn2.get("id", ""))] = pos;
            pos += 1;
        }
        prod: list[any] = [];   # [order-key, tie-break, carry] — sortable without a lambda
        tie = 0;
        for kv2 in _items(carries) {
            c2 = kv2[1];
            if not (isinstance(c2, dict) and c2.get("produced_by") and (str(kv2[0]) != "report")) { continue; }
            pb = c2.get("produced_by");
            pbl = pb if isinstance(pb, list) else [pb];
            at = 0;
            for p1 in pbl { at = max(at, int(prod_at.get(str(p1), 0))); }
            prod.append([-at, tie, str(kv2[0])]);
            tie += 1;
        }
        if not prod { return "f\"" + str(name) + " done\""; }
        sinks: list[any] = [p for p in prod if str(p[2]) not in reads_all];
        pick: list[any] = sorted(sinks if sinks else prod);
        parts2: list[any] = [str(name)];
        # the run's ASSESSMENT text first (review/validation/notes carries, latest 3, 1200
        # chars) — citation-management's report was five empty *_file sinks while its
        # validation JSON and review notes (which records failed to resolve) went unread
        _picked: list[any] = [str(p[2]) for p in pick][:5];
        _notes2: list = [];
        for kv3 in _items(carries) {
            c3 = kv3[1];
            nm3 = str(kv3[0]);
            if not isinstance(c3, dict) { continue; }
            if (nm3 == "task") or (nm3 == "report") or (nm3 in _picked) { continue; }
            if str(_jac_type(c3.get("type"), types)[0]) != "str" { continue; }
            if not re.search(r"(review|notes|analysis|findings|assessment|diagnos|report_json|verdict|explanation|rationale|critique|_report|report_|_check|check_|criteria|constants|completeness|compliance|delivery|deliverab)", nm3.lower()) { continue; }
            if not c3.get("produced_by") { continue; }
            _notes2.append(nm3);
        }
        for nn3 in list(reversed(_notes2))[:3] { parts2.append(str(nn3) + "={str(self." + _safe(str(nn3)) + ")[:3000]}"); }
        for d2 in _picked {
            # a sink that IS an assessment carry gets the assessment budget, not a 300-char stub
            _cap = 3000 if re.search(r"(review|notes|analysis|findings|assessment|diagnos|report_json|verdict|explanation|rationale|critique|_report|report_|_check|check_|criteria|constants|completeness|compliance|delivery|deliverab)", str(d2).lower()) else 300;
            parts2.append(str(d2) + "={str(self." + _safe(str(d2)) + ")[:" + str(_cap) + "]}");
        }
        return "f\"" + _j(" | ", parts2) + "\"";
    }
    return "f\"" + _j(" ", parts) + "\"";
}

# Find the tool (by surface prefix) whose `serves` lists this node -> [name, params].
def _serving_tool(ir: any, nid: any, surf_prefix: str) -> any {
    for kv in _items(ir.get("tools")) {
        t = kv[1];
        if not isinstance(t, dict) { continue; }
        if not str(t.get("surface", "")).startswith(surf_prefix) { continue; }
        if nid in list(_list(t.get("serves"))) {
            return [str(kv[0]), _parse_sig(t.get("sig"))[0]];
        }
    }
    return [];
}

# Resolve the tool bound to a node (any surface): the node's explicit `tool:`, else a
# tool whose `serves` lists this node id. Returns [name, params, surface] or [].
def _node_tool(ir: any, nid: any, nd: any) -> any {
    tools = _dict(ir.get("tools"));
    tname = nd.get("tool") if isinstance(nd, dict) else None;
    # a node's `tool:` may be a list (multi-tool node) -> not hashable for `in tools`;
    # collapse to the first named tool, and only probe dict membership with a str.
    if isinstance(tname, list) { tname = tname[0] if tname else None; }
    if isinstance(tname, str) and (tname in tools) {
        return [str(tname), _parse_sig(tools[tname].get("sig"))[0], str(tools[tname].get("surface") or "")];
    }
    # tool whose `serves` lists this node
    for kv in _items(tools) {
        t = kv[1];
        if isinstance(t, dict) and (nid in list(_list(t.get("serves")))) {
            return [str(kv[0]), _parse_sig(t.get("sig"))[0], str(t.get("surface") or "")];
        }
    }
    # tool whose NAME matches the node id (common 1:1 convention, e.g. node
    # `aggregate` <-> tool `aggregate`)
    if nid in tools { return [str(nid), _parse_sig(tools[nid].get("sig"))[0], str(tools[nid].get("surface") or "")]; }
    return [];
}

# Carries that some CODE-owned or tool-bound node writes — live objects
# (workbook, builder, frames) flow through these. A model slot's TEXT return
# must never clobber one: the slot still runs (its advice rides the trace),
# but the carry keeps the code-produced value (caught live: xlsx's
# enforce_template_matching slot overwrote the openpyxl Workbook with prose —
# `'str' object has no attribute 'save'` at the save node, 9/9 cells).
def _code_written_carries(ir: any) -> list[any] {
    out: list = [];
    for n in _list(ir.get("nodes")) {
        if not isinstance(n, dict) { continue; }
        owned = (str(n.get("owner", "")) == "code") or bool(_node_tool(ir, n.get("id"), n));
        if owned {
            for w in _list(n.get("writes")) {
                if str(w) not in out { out.append(str(w)); }
            }
        }
    }
    return out;
}

def _slot_assign(tgt: any, call: str, carries: any, types: any, code_owned: any) -> str {
    if tgt and (str(tgt) in list(code_owned)) and (str(tgt) in list(carries)) {
        tt = str(_jac_type(carries[str(tgt)].get("type"), types)[0]);
        if tt != "str" {
            return "        " + call + ";  # advisory only: '" + str(tgt) + "' is code-produced — model text must not clobber the object";
        }
    }
    return _assign_carry(tgt, call, carries, types);
}

# Standard write-assignment for a code-tool dispatch whose ::py:: return is Unknown:
# str carry -> str-wrap, list carry -> list(), any -> direct, typed obj/enum -> run
# but keep default (a mechanical py return can't be assigned to a typed obj).
# A MODEL node that writes SEVERAL carries returns a typed OBJECT with one field per
# carry — never a single str. The str-slot lowering handed the model's whole reply
# ("fill two fields: state_code, nws_url" -> a JSON blob) to the first carry and left
# the rest empty via _unwrap(str, key, i>0) == "" (nws-flood-thresholds: http_get got a
# non-URL, the table came out header-only; 46 of 209 artifacts, 34 tasks).
def _multi_writes(n: any, carries: any, types: any) -> list[any] {
    if str(n.get("type", "")) not in GEN_TYPES { return []; }
    if n.get("output") and (n.get("output") in types) { return []; }
    ws = [str(w) for w in _list(n.get("writes")) if str(w) in list(carries)];
    if len(ws) < 2 { return []; }
    return ws;
}

def _multi_out_type(nid: any, types: any) -> str {
    return _arch(nid, types) + "Out";
}

# RECORD SLOTS. A model slot whose untyped `list` carry holds RECORDS ("Each
# record has story_id, title, url, publication_timestamp, source_limitations")
# has no element type to give byLLM, and both fallbacks are broken by
# construction: `list[str]` hands every consumer strings to `.get()` on, and
# the multi-write object typed the field `str`, so the walker's `list(...)` of
# the model's JSON reply split it into characters (hackernews_chat_summary's
# parse_entries -> prioritize: "'str' object has no attribute 'get'", every
# run, caught live). A generated obj with one field per named key is what
# byLLM fills reliably (measured 4/4, vs 0/4 for list[dict[str, str]]).
# Field names come only from an explicit list in the prose: `{a, b, c}` or
# "each record/item/entry ... has a, b and c". Anything vaguer yields no fields
# and the slot keeps the list[str] + _record_items fallback.
def _record_fields(text: any) -> list[str] {
    t = re.sub(r"\s+", " ", str(text or ""));
    ident = r"[A-Za-z_][A-Za-z0-9_]*";
    cands: list[str] = [];
    mb: any = re.search(r"\{\s*(" + ident + r"(?:\s*,\s*" + ident + r")+)\s*\}", t);
    if mb { cands.append(str(mb.group(1))); }
    for m2 in re.finditer(r"\b(?:each|every)\s+(?:[A-Za-z-]+\s+){0,2}?(?:record|item|entry|object|row|element|result)s?\s+(?:has|have|contains|includes|carries|holds|with)\s*:?\s*([^.;]+)", t, re.I) {
        cands.append(str(m2.group(1)));
    }
    for c in cands {
        toks: list[str] = [str(x).strip().strip("`'\"").strip() for x in re.split(r",|\band\b|\bor\b", c)];
        toks = [x for x in toks if x];
        if (len(toks) < 2) or (len(toks) > 24) or (len(set(toks)) != len(toks)) { continue; }
        # every token must be a bare identifier the module can declare as-is: a
        # renamed field (`type` -> `type_`) would break the consumer's .get("type")
        if all([(re.fullmatch(ident, x) is not None) and (_safe(x) == x) for x in toks]) {
            return toks;
        }
    }
    return [];
}

# The record fields of carry `w` written by model node `n`, or [] — only when
# `w` is the node's ONE untyped list write (the prose can't say which of two
# lists its field list describes). The carry's own doc wins over the node's.
def _record_fields_for(n: any, w: str, carries: any, types: any) -> list[str] {
    lists: list[str] = [];
    for x in _list(n.get("writes")) {
        if (str(x) in list(carries)) and (str(_jac_type(carries[str(x)].get("type"), types)[0]) == "list[any]") {
            lists.append(str(x));
        }
    }
    if lists != [str(w)] { return []; }
    c = carries.get(str(w));
    cdoc = str(c.get("doc") or "") if isinstance(c, dict) else "";
    f = _record_fields(cdoc);
    return f if f else _record_fields(n.get("doc"));
}

# The generated record element type of a SINGLE-write model slot, or "". The
# slot-emission pass declares it and the walker pass converts its elements back
# to dicts; both ask here so they cannot disagree about which slots qualify.
def _single_record_item(n: any, carries: any, types: any) -> str {
    if str(n.get("from_legacy") or "") == "CALL" { return ""; }
    if n.get("output") and (n.get("output") in types) { return ""; }
    if _multi_writes(n, carries, types) { return ""; }
    ws = _list(n.get("writes"));
    if (not ws) or (str(ws[0]) not in list(carries)) { return ""; }
    if str(_jac_type(carries[str(ws[0])].get("type"), types)[0]) != "list[any]" { return ""; }
    return (_arch(n["id"], types) + "Item") if _record_fields_for(n, str(ws[0]), carries, types) else "";
}

# Declare the record obj for a slot's list carry; returns the element type name.
def _emit_record_obj(out: list[any], nid: any, fields: list[str], types: any) -> str {
    name = _arch(nid, types) + "Item";
    out.append(f"obj {name} {{");
    for f in fields { out.append(f"    has {f}: str = \"\";"); }
    out.append("}");
    return name;
}

# `Name` when a declared type string is `list[Name]` and Name is a declared enum or
# object, else "".
def _list_inner_declared(tstr: any, types: any) -> str {
    m: any = re.match(r"^\s*list\[\s*([A-Za-z_]\w*)\s*\]\s*$", str(tstr or ""));
    if not m { return ""; }
    nm = str(m.group(1));
    td: any = (types or {}).get(nm);
    return nm if (isinstance(td, dict) and (td.get("kind") in ["enum", "object"])) else "";
}

def _assign_carry(tgt: any, expr: str, carries: any, types: any) -> str {
    if (not tgt) or (tgt not in list(carries)) { return "        " + expr + ";"; }
    tt = str(_jac_type(carries[tgt].get("type"), types)[0]);
    if tt == "str" { return f"        self.{_safe(str(tgt))} = str({expr});"; }
    if tt == "any" { return f"        self.{_safe(str(tgt))} = {expr};"; }
    # _as_list_carry, not list(): list() of a STRING is its characters, so a slot or
    # tool that handed back its list as JSON text became ['[', '{', '"', ...] and
    # the first consumer's .get() died (hackernews_chat_summary, caught live).
    if tt.startswith("list") {
        # a list OF a declared type: each element goes through that type's coercion
        # (§7.7), so a tool's list of mappings becomes a list of the objs every other
        # reader of the carry expects
        inner_t = _list_inner_declared(carries[tgt].get("type"), types);
        if inner_t {
            return f"        self.{_safe(str(tgt))} = [_sigil_as_{inner_t}(_e, {_jac_type(inner_t, types)[1]}) for _e in list(_as_list_carry({expr}))];";
        }
        return f"        self.{_safe(str(tgt))} = list(_as_list_carry({expr}));";
    }
    # A verification gate's verdict is `bool`. Without this the check RUNS and its
    # answer is thrown away — the carry keeps its default, so nothing downstream
    # (a guard edge, the TERMINAL report) can ever see a failed check. `bool()` is
    # total, so it coerces the Unknown ::py:: return without risking a raise the
    # way int()/float() would on a None; those stay conservative below.
    if tt == "bool" { return f"        self.{_safe(str(tgt))} = bool({expr});"; }
    # A dict carry is the same class as bool above, only worse when dropped: "carry
    # keeps default" left `inputs`={} forever, so EVERY downstream node ran on empty
    # input and the LLM slots hallucinated ungrounded prose (synthesize_requirement,
    # observed live). _as_dict is total: real mapping, or a JSON-object string,
    # otherwise the carry keeps its default — never a raise, never garbage.
    # `dict(...)` wraps the helper the same way the str/list/bool arms wrap theirs: a
    # py-block return is Unknown to the checker, and Unknown -> dict is E1001 (caught by
    # `jac check` on the regenerated artifact). The extra call is a shallow copy.
    if tt.startswith("dict") { return f"        self.{_safe(str(tgt))} = dict(_as_dict({expr}, self.{_safe(str(tgt))}));"; }
    # int/float: same family as bool/dict above. Left unassigned, a counter carry keeps
    # its default forever, so a route guarded on `rounds < N` either never fires or
    # never stops. _as_num is total (parses a number out of an Unknown py return,
    # else keeps the default) and the builtin wrap gives the checker a known type.
    if tt == "int" { return f"        self.{_safe(str(tgt))} = int(_as_num({expr}, self.{_safe(str(tgt))}, True));"; }
    # float() is NOT the same as int() here: `int` accepts an Unknown argument but
    # `float`'s signature is `str | Buffer | SupportsFloat | SupportsIndex`, and a
    # py-block return is Unknown to the checker — so the bare wrap that works for
    # int raises E1053 ("Cannot assign <Unknown> to parameter 'x'") and the whole
    # artifact comes out `uncompilable`. Annotating the helper does not help; jac
    # does not read annotations inside `::py::`. `str()` takes any object and
    # yields a type float() accepts, and _as_num is total — it returns a real
    # number or the carry's own float default — so the round-trip always parses.
    # Latent since the arm was written: mesh-analysis was the first skill with a
    # float carry, and it failed COMPILE on this line alone.
    if tt == "float" { return f"        self.{_safe(str(tgt))} = float(str(_as_num({expr}, self.{_safe(str(tgt))}, False)));"; }
    # A declared enum or object: the last arm of the same family. A code tool that
    # classified or built a record had its answer thrown away here, so the carry
    # kept its default and a guard on it took the default member's branch. The
    # coercion is the type's own (_emit_types): the member or obj itself, a member's
    # name, or a mapping of fields (ais-spec §7.7); anything else keeps the carry.
    if (tt in types) and isinstance(types[tt], dict) and (types[tt].get("kind") in ["enum", "object"]) {
        texpr = ("_unwrap_typed(" + expr[len("_unwrap("):]) if expr.startswith("_unwrap(") else expr;
        return f"        self.{_safe(str(tgt))} = _sigil_as_{tt}({texpr}, self.{_safe(str(tgt))});";
    }
    return f"        {expr};  # -> {tgt} ({tt}); carry keeps default";
}

# Assign a TOOL call's return across the node's write carries. LIFT-authored
# bodies conventionally return {"carry_name": value, ...}; older bodies return
# the bare value; a sig like `-> (report, status)` returns a tuple positionally
# over `writes`. Assigning only writes[0] the stringified whole return — the old
# behavior — left every carry after the first at its default forever, so a
# verdict carry never fired its guard and the walker stalled mid-graph. The
# runtime `_unwrap` resolves each carry from whichever shape came back.
def _assign_writes(writes: any, expr: str, carries: any, types: any) -> list[any] {
    wl: list[any] = [w for w in _list(writes) if w in list(carries)];
    if not wl { return ["        " + expr + ";"]; }
    if len(wl) == 1 {
        return [_assign_carry(str(wl[0]), f"_unwrap({expr}, {_q(str(wl[0]))}, 0, True)", carries, types)];
    }
    out: list[any] = ["        _rw = " + expr + ";"];
    i = 0;
    for w in wl {
        out.append(_assign_carry(str(w), f"_unwrap(_rw, {_q(str(w))}, {i}, False)", carries, types));
        i += 1;
    }
    return out;
}

# Bind a tool's params to carry expressions. Hybrid: by-NAME/field first (so a
# param `width` binds to `self.spec.width`), else POSITIONAL to the node's `reads`
# (so a param `gif_path` binds to reads[0]=`artifact` -> `self.artifact`). This
# handles both the "fields of a spec" and "renamed positional" tool conventions.
# Announce a `by llm` slot before it runs: the slot's name and the carries it was
# handed. Paired with a `_tui_llm_out(...)` on the value it produced.
def _llm_trace_in(slot: str, creads: list[any]) -> str {
    rl = _j(", ", [("(" + _q(str(r)) + ", self." + _safe(str(r)) + ")") for r in _list(creads)]);
    return "        _tui_llm_in(" + _q(str(slot)) + ", [" + rl + "]);";
}

def _is_input_carry(name: any, carries: any) -> bool {
    c = carries.get(str(name)) if isinstance(carries, dict) else None;
    return isinstance(c, dict) and (str(c.get("role")) == "input") and (not c.get("produced_by"));
}

# EDIT MODE. A MUTATE step REVISES a document it already holds; lowered as a
# whole-text slot, its output scales with the document instead of the change —
# restclient-migration's rewrite_calls re-emitted an entire Java class and hit its
# 2500-token cap. Returns the carry it revises (the edit source), or "" when the
# step is not a single-output text revision. The source is the output itself for
# an in-place repair (fix_errors: script -> script); otherwise the ONE text input
# (not the task, not a path) that shares a meaningful name token with the output
# or with the step itself: source_java -> migrated_java (java), pom_xml ->
# edited_pom (pom), adapter_source for refactor_adapter_class (adapter). Generic
# words never count, and anything but exactly one match keeps the whole-text
# lowering — a MUTATE that condenses findings into a summary is not a revision.
glob _EDIT_STOP: list[any] = ["md", "txt", "text", "data", "file", "path", "dir", "out", "output", "result", "results",
    "new", "old", "updated", "edited", "migrated", "refactored", "fixed", "revised", "draft", "final",
    "current", "source", "src", "input", "in", "the", "a", "of", "to"];

def _edit_tokens(name: any) -> list[any] {
    toks: list = [];
    for t in str(name).lower().split("_") {
        tt = t[:-1] if (len(t) > 3 and t.endswith("s")) else t;
        if tt and (tt not in _EDIT_STOP) and (tt not in toks) { toks.append(tt); }
    }
    return toks;
}

def _edit_source(n: any, carries: any, types: any, creads: list[any]) -> str {
    if not isinstance(n, dict) { return ""; }
    if str(n.get("type") or "") != "MUTATE" { return ""; }
    if str(n.get("owner") or "") != "model" { return ""; }
    ws: list[any] = [str(w) for w in _list(n.get("writes"))];
    if len(ws) != 1 { return ""; }
    w = ws[0];
    cw = carries.get(w) if isinstance(carries, dict) else None;
    if not isinstance(cw, dict) { return ""; }
    if str(_jac_type(cw.get("type"), types)[0]) != "str" { return ""; }
    cr: list[any] = [str(r) for r in _list(creads)];
    if w in cr { return w; }
    anchor: list[any] = _edit_tokens(w) + _edit_tokens(n.get("id"));
    matches: list[any] = [];
    for r in cr {
        if (r == "task") or (r == w) or _pathish_carry(r) { continue; }
        cr_m = carries.get(r) if isinstance(carries, dict) else None;
        if not isinstance(cr_m, dict) { continue; }
        if str(_jac_type(cr_m.get("type"), types)[0]) != "str" { continue; }
        if any([(t in anchor) for t in _edit_tokens(r)]) { matches.append(r); }
    }
    return matches[0] if len(matches) == 1 else "";
}

# Edit mode only pays when the document is large and the change small: a
# SEARCH/REPLACE block repeats the old text AND the new one. Measured on SkillsBench
# (glm-5.2): pom.xml (the one large source) went 692 -> 326 output tokens, while two
# small Java classes went 577 -> 1069 (edits longer than the file) and 397 ->
# 876 + 410 (edits failed to apply, then the fallback rewrite ran too). Below this
# size the step uses the whole-text slot directly.
glob EDIT_MODE_MIN_CHARS: int = 6000;

# The edit-mode instruction appended to a MUTATE slot's own prompt.
def _edit_mode_sem(src: str) -> str {
    return (" EDIT MODE: `" + str(src) + "` is the current text. Do NOT return the whole text."
        + " Return ONLY the changes, as one or more blocks, each exactly:\n"
        + "<<<<<<< SEARCH\n<lines copied exactly from `" + str(src) + "`>\n=======\n<the replacement lines>\n>>>>>>> REPLACE\n"
        + "Each SEARCH must match `" + str(src) + "` exactly, including indentation, and occur in it exactly once;"
        + " keep each block small. If nothing needs to change, answer exactly: NO CHANGES");
}

# A model step that only FILLS fields from the request sentence — EXTRACT /
# SELECT reading nothing but `task`, writing plain-str values — re-derives
# values the caller very often already holds. The travel skills asked the model
# to pull "Cleveland" back out of "Find pet-friendly accommodations in
# Cleveland": 15 of the 21 slot calls in one SkillsBench cell were such
# extractions, each a full model round-trip for a string the caller had typed.
# Returns the step's writes when it is such an extractor, else [].
# Deliberately narrow: GENERATE (drafting content) is never bypassable, a
# non-str value cannot tell "supplied 0/False" from "not supplied", and paths,
# documents and collection specs keep their own input rules (inputs / SEED FILES).
def _extractor_writes(n: any, carries: any, types: any) -> list[any] {
    import re;
    if not isinstance(n, dict) { return []; }
    if str(n.get("owner") or "") != "model" { return []; }
    if str(n.get("type") or "") not in ["EXTRACT", "SELECT"] { return []; }
    if [str(r) for r in _list(n.get("reads"))] != ["task"] { return []; }
    ws: list[any] = [str(w) for w in _list(n.get("writes"))];
    if not ws { return []; }
    _doc_ext = ["bib", "csv", "json", "md", "txt", "html", "yaml", "yml", "xml", "py", "tex", "rst", "tsv"];
    for w in ws {
        c = carries.get(w) if isinstance(carries, dict) else None;
        if not isinstance(c, dict) { return []; }
        if str(c.get("role")) == "input" { return []; }
        if str(_jac_type(c.get("type"), types)[0]) != "str" { return []; }
        if _pathish_carry(w) { return []; }
        wl = str(w).lower();
        if any([(_tk in _doc_ext) for _tk in re.split(r"[^a-z0-9]+", wl) if _tk]) { return []; }
        if wl.endswith("_spec") or wl.endswith("_ids") or wl.endswith("_list") or wl.endswith("_request") or wl.endswith("_params") { return []; }
    }
    return ws;
}

# A carry another node READS is an intermediate — the build script on the way to
# the workbook, the field values on the way to the filled form — so its filename
# must be derived, never mined from the task. Mining it handed `script_file` the
# name `gdp_modified.xlsx` (the only filename the task mentioned), so the xlsx
# skill wrote its own Python source over the deliverable and every downstream
# check died in `load_workbook`. `_consumed_downstream` in autofix.jac guards the
# caller-supplied-path twin of this; this is the lowering-time half.
# A carry whose CONTENT is generated code is a script on the way to the
# deliverable, whatever the graph says about who reads it. xlsx's `repair_file`
# is written by write_file from `repair_code` and then read by nobody — the IR
# never wires up a node to run it — so the reads-based rule below cannot see it
# is scratch, and _outname handed it the only filename the task mentioned.
glob _CODE_CARRY_SUFFIXES: list[any] = ["_code", "_script", "_source", "_src", "_py"];

def _writes_generated_code(nd: any, carries: any) -> bool {
    for r in list(nd.get("reads") or []) {
        rn = str(r).lower();
        for suf in _CODE_CARRY_SUFFIXES {
            if rn.endswith(suf) { return True; }
        }
    }
    return False;
}

def _intermediate_carries(ir: any) -> list[any] {
    nodes: list[any] = [n for n in list(ir.get("nodes") or []) if isinstance(n, dict)];
    out: list = [];
    cs = ir.get("walker").get("carries") if isinstance(ir.get("walker"), dict) else {};
    for nd0 in nodes {
        if not _writes_generated_code(nd0, cs) { continue; }
        for w0 in list(nd0.get("writes") or []) {
            if str(w0) not in out { out.append(str(w0)); }
        }
    }
    for nd in nodes {
        nid = str(nd.get("id"));
        for w in list(nd.get("writes") or []) {
            wn = str(w);
            if wn in out { continue; }
            for nd2 in nodes {
                if str(nd2.get("id")) == nid { continue; }
                # A RETURN node reads the deliverable to REPORT it — that is not
                # consumption, and treating it as such made the deliverable itself
                # look like scratch (caught by compiler.test: `exported` is read by
                # `done`, and the export lost the filename the task asked for).
                if str(nd2.get("type", "")).upper() == "RETURN" { continue; }
                if wn in [str(r) for r in list(nd2.get("reads") or [])] {
                    out.append(wn);
                    break;
                }
            }
        }
    }
    return out;
}

# A carry whose NAME says it is the destination (`output_path`, `out_file`,
# `dest_path`, `target_path`...) is an input the caller hands the write, never a
# source: the MCP schema documents it as "where to WRITE the deliverable". The
# declared-input skip below exists for the opposite case (docx's `template_file`),
# so it must not swallow these (caught live: react's write_report read
# [report_md, output_path] and still lowered to `_outname(self.task, ...)`, so
# `--output_path=` was accepted, echoed as bound, and ignored).
def _out_path_name(name: any) -> bool {
    n = str(name).lower();
    if re.match(r"^(out|output|dest|destination|target)(_?(path|file|dir|name|location))?$", n) { return True; }
    return bool(re.search(r"(_out|_output|_dest|_destination|_target)(_?(path|file|dir|name|location))$", n));
}

def _bind_args(params: any, reads: any, carries: any, types: any, write_target: str = "") -> str {
    rl: list[any] = list(_list(reads));
    ck = list(carries);
    out: list = [];
    used: list = [];
    i = 0;
    for p in _list(params) {
        pl = str(p).lower();
        b = _bind_carry_arg(p, carries, types);
        # ROLE binding for write tools, BEFORE the positional fallback: a
        # `content` param takes the node's first NON-pathish read carry; a
        # `path` param takes a pathish read carry if one exists. The blind
        # positional fallback used to hand reads[0] (the content) to `path`
        # and leave `content` None — every write became a 0-byte file named
        # after its own content (caught live: algorithmic-art / brand-guidelines).
        if (b == "None") and (pl in CONTENT_PARAMS) {
            for r in rl {
                if (str(r) in ck) and (not _pathish_carry(r)) { b = "self." + _safe(str(r)); break; }
            }
        }
        if (b == "None") and is_path_param(pl) {
            for r in rl {
                # never the carry a SOURCE param of this same call already took, and
                # never a declared input when this call WRITES: the destination would
                # then be the file the tool is reading, so the artifact overwrites its
                # own input in place and the deliverable is never created (caught
                # live: offer-letter/docx bound `path` to `template_file` and produced
                # no output file at all, 0/4 while the tool reported success).
                if str(r) in used { continue; }
                # an output-named input IS the destination of a deliverable write; an
                # intermediate keeps its derived name (never the caller's deliverable path)
                _dest_in = _out_path_name(str(r)) and (str(write_target) not in _INTERMEDIATES);
                if write_target and _is_input_carry(str(r), carries) and (not _dest_in) { continue; }
                if (str(r) in ck) and _pathish_carry(r) { b = "self." + _safe(str(r)); break; }
            }
        }
        # positional fallback — but never hand a NON-pathish read (content) to a
        # path param; that is exactly the misbinding the role pass exists to stop
        if (b == "None") and (i < len(rl)) and (rl[i] in ck)
           and (not (is_path_param(pl) and (not _pathish_carry(rl[i])))) {
            b = "self." + _safe(str(rl[i]));
        }
        # An ACT tool that takes a DESTINATION has no carry to bind it to: the IR
        # names deliverables in prose, not in the dataflow. Binding None hands the
        # tool a null path, which raises inside the generated module. Resolve it
        # the way the no-tool ACT fallback below already does — the filename the
        # task asks for, else a deterministic name off the carry being written.
        if (b == "None") and write_target and ("task" in ck) and is_path_param(pl) {
            if str(write_target) in _INTERMEDIATES {
                # scratch on the way to the deliverable: a fixed derived name, so
                # it can never collide with the file the task actually asks for
                b = _q(_safe(str(write_target)) + ".out");
            } else {
                b = "_outname(self.task, " + _q(_safe(str(write_target)) + ".out") + ")";
            }
        }
        # The SENSE twin — the read side of the same hole (caught live: the
        # first node lowered to _read_input_csv(None) and the tool's own guard
        # killed the run). The input filename lives only in the task string;
        # _inname prefers read-verb filenames, so "clean data.csv and save as
        # out.csv" binds data.csv here while the ACT rung above binds out.csv.
        if (b == "None") and (not write_target) and ("task" in ck) and is_path_param(pl) {
            b = "_inname(self.task)";
        }
        # A CALLER-SUPPLIED location wins over both prose rungs above. `_inname` /
        # `_outname` mine the filename out of the task sentence, which is the only
        # way in when the walker declares no input for it — and that is precisely
        # how a compiled skill ends up opening whatever file the phrasing happened
        # to mention first. When the bound carry IS a declared input, the flag the
        # caller passed (`--input_path=…`, the MCP schema property) decides, and
        # the prose extraction stays as the fallback for an unnamed call.
        if is_path_param(pl) and str(b).startswith("self.") {
            _cn = str(b)[5:];
            _cm = carries.get(_cn) if isinstance(carries, dict) else None;
            if isinstance(_cm, dict) and (str(_cm.get("role")) == "input") and _pathish_carry(_cn) {
                # A carry this node READS is a SOURCE, even on a call that writes.
                # Widening is_path_param to match `*_file` made the destination
                # fallback fire on `template_file` too, so docx's template got the
                # deliverable's name — the exact misbinding compiler.test guards.
                _is_src = (str(_cn) in [str(x) for x in list(reads or [])]) and (not _out_path_name(_cn));
                # the CONTENT being written is CODE (repair_code, build_script, planner_src):
                # its destination is a script file with a derived name, never the caller's
                # path input — xlsx wrote its build script INTO the workbook it was handed
                # (`(self.path or "script_file.out")`, path being a READ of that node too:
                # the in-place workbook is the input AND the deliverable, the script is neither)
                _codeish = False;
                for _rr in list(reads or []) {
                    if re.search(r"(_code|_script|_src|_program|_py|_js|_code_final)$", str(_rr)) or (str(_rr) in ["script", "code", "program", "source"]) { _codeish = True; }
                }
                if write_target and _codeish {
                    b = _q(_safe(str(write_target)) + ".py");
                } elif write_target and (not _is_src) {
                    _fbn = _q(_safe(str(write_target)) + ".out");
                    # same rule on the caller-supplied rung: an intermediate falls
                    # back to its derived name, never to a filename in the task
                    if str(write_target) in _INTERMEDIATES {
                        b = "(" + b + " or " + _fbn + ")";
                    } else {
                        b = "(" + b + " or _outname(self.task, " + _fbn + "))";
                    }
                } else {
                    b = "(" + b + " or _inname(self.task))";
                }
            }
        }
        out.append(b);
        if str(b).startswith("self.") { used.append(str(b)[5:]); }
        i += 1;
    }
    return _j(", ", out);
}

def _shared_helpers() -> str {
    here = os.path.dirname(os.path.abspath(__file__));
    p = os.path.join(here, "assets", "osp_runtime.py.txt");
    if os.path.exists(p) {
        with open(p) as f { return str(f.read()); }
    }
    return "";
}

# ---------------------------------------------------------------------------
# IR loading
# ---------------------------------------------------------------------------
def _load_ir(text: str) -> any {
    # Delegates to the shared AG-IR reader — the Observatory parses the same
    # documents to draw them, and a viewer that disagreed with the compiler about
    # what parses would render a graph the compiler never built.
    return load_agir(text);
}

# ---------------------------------------------------------------------------
# section emitters
# ---------------------------------------------------------------------------
def _dispatcher_lines(fnname: str, toollist: any, arg_fields: any, sense: bool = False) -> list[any] {
    lines: list[any] = ["", f"def {fnname}(op_name, args):"];
    # CHANGE 2 — operation = ordered pipeline. Group tools by served op (preserving IR
    # order = pipeline order). A single-tool op is a direct return; a multi-tool op runs
    # its steps in sequence over the shared workspace and returns the last. (Was: one
    # `if op==X: return tool()` per (tool,op) pair -> duplicate keys, only the first ran.)
    ops: list = [];
    by_op: dict[str, any] = {};
    for te in toollist {
        tn = te[0]; params = te[1]; serves = te[2];
        bound = _j(", ", [_bind_arg(p, arg_fields, sense) for p in params]);
        for op in serves {
            if str(op) not in by_op { by_op[str(op)] = []; ops.append(str(op)); }
            by_op[str(op)].append([_safe(str(tn)), bound]);
        }
    }
    for op in ops {
        steps = by_op[op];
        if len(list(steps)) == 1 {
            lines.append(f"    if op_name == \"{op}\": return _{steps[0][0]}({steps[0][1]})");
        } else {
            lines.append(f"    if op_name == \"{op}\":");
            k = 0;
            for st in steps {
                if k == len(list(steps)) - 1 {
                    lines.append(f"        return _{st[0]}({st[1]})");
                } else {
                    lines.append(f"        _{st[0]}({st[1]})");
                }
                k += 1;
            }
        }
    }
    # unknown op -> no-op, never raise (grounding: a missing branch must not crash the walker)
    lines.append("    return None");
    return lines;
}

# A tool body in the IR is the verbatim snippet, but NOT always Python — some are
# shell commands (pandoc/soffice/qpdf), CSS, or JSON templates. Emitting those as a
# Python function body breaks compilation. Detect + lower them so the agent loads.
def _py_ok(code: str) -> bool {
    import ast;
    try {
        ast.parse("def _f():\n" + textwrap.indent(code, "    "));
        return True;
    } except Exception { return False; }
}

glob _SHELL_CLIS: list[any] = ["pandoc", "soffice", "libreoffice", "qpdf", "pdftoppm", "pdfimages",
    "pdftotext", "tesseract", "pnpm", "npm ", "npx", "create-vite", "bash ", "sh ", "cp ",
    "mv ", "tar ", "mkdir ", "rm ", "convert ", "gs ", "./"];

def _looks_python(body: str) -> bool {
    # plainly-Python opener: tells "unparseable Python" (a compiler bug) apart
    # from a genuine non-Python asset body (CSS/JSON/template).
    lines = body.splitlines();
    first = "";
    for ln in lines {
        s = ln.strip();
        if (not s) or s.startswith("#") { continue; }
        first = s;
        break;
    }
    if not first { return False; }
    for k in ["def ", "import ", "from ", "class ", "return ", "if ", "for ", "with "] {
        if first.startswith(k) { return True; }
    }
    # A DECORATOR opens a Python body too — but so does a CSS at-rule, and
    # `@media` / `@tailwind` / `@import` / `@font-face` are how real stylesheet
    # bodies begin. Treating a bare "@" as Python sent every one of them to the
    # SyntaxError branch below instead of riding along as a string asset, which
    # is exactly what the CSS/JSON/template branch exists for. A decorator has a
    # def or a class under it; a stylesheet never does.
    if first.startswith("@") {
        for ln in lines {
            s2 = ln.strip();
            if s2.startswith("def ") or s2.startswith("class ") { return True; }
        }
    }
    return False;
}

def _looks_shell(body: str) -> bool {
    for ln in body.splitlines() {
        s = ln.strip();
        if (not s) or s.startswith("#") { continue; }
        for c in _SHELL_CLIS { if s.startswith(c) { return True; } }
    }
    return False;
}

# A tool `body` arrives in one of two shapes: bare statements (what the authoring
# contract asks for), or a COMPLETE `def` — LIFT emits the latter whenever the
# skill's snippet is itself a function. Indenting a complete def into the wrapper
# nests it and never calls it, so the tool silently returns None. `jac check`
# still passes (a nested def is valid Python), so COMPILE cannot catch it. Normalize
# the second shape by appending an explicit delegating call: the wrapper's params
# are forwarded to the inner def by NAME (as keywords). An inner param the wrapper
# does not have is OMITTED when the def gives it a default, so that default holds;
# only a required one passes None (same contract as the wrapper's `=None` defaults).
# Passing None positionally for a DEFAULTED param overrode the default: xlsx's
# `recalc_workbook(xlsx_file, timeout=30)` was called as (xlsx_file, None), soffice
# ran as `timeout None soffice ...`, exited 125 in 0.1s, the body reported "macro
# not configured", and the fix loop around it spun until the harness killed it
# (weighted-gdp-calc, jac arm: 45 rounds, 15 min, no deliverable).
def _delegating_call(body: str, params: list[any]) -> str {
    import ast;
    try { tree = ast.parse(textwrap.dedent(body)); } except Exception { return ""; }
    cands: list[any] = [];
    for st in tree.body {
        if isinstance(st, ast.FunctionDef) or isinstance(st, ast.AsyncFunctionDef) {
            _aa = st.args;
            _pos = [str(a.arg) for a in _aa.args];
            # the LAST len(defaults) positional params carry defaults
            _ndef = len(_aa.defaults);
            _req = _pos[:len(_pos) - _ndef] if _ndef else _pos;
            _kwreq = [str(a.arg) for (a, d) in zip(_aa.kwonlyargs, _aa.kw_defaults) if d is None];
            cands.append([str(st.name), _pos, _req, [str(a.arg) for a in _aa.posonlyargs], [str(a.arg) for a in _aa.kwonlyargs], _kwreq]);
        } elif isinstance(st, ast.Return) {
            return "";                      # body already returns at top level
        } elif isinstance(st, ast.Import) or isinstance(st, ast.ImportFrom) or isinstance(st, ast.Expr) {
            continue;                       # imports / docstrings ride along
        } else {
            return "";                      # real top-level work: body is statements
        }
    }
    if not cands { return ""; }
    # Several defs is the norm, not an error: LIFT authors an entry def (its
    # convention names it `run`) plus helpers above it. Bailing here left the
    # wrapper defining the function and returning None — every multi-def code
    # tool silently produced nothing. Prefer `run`, else the LAST def (helpers
    # are authored above their caller).
    pick: any = cands[-1];
    for c in cands {
        if str(c[0]) == "run" { pick = c; }
    }
    fname = str(pick[0]);
    inner: list[any] = pick[1];
    req: list[any] = pick[2];
    posonly: list[any] = pick[3];
    kwonly: list[any] = pick[4];
    kwreq: list[any] = pick[5];
    avail: list[any] = [_safe(str(p)) for p in params];
    args_out: list = [];
    for nm in posonly {
        # positional-only: cannot be named, so keep the positional slot
        s = _safe(str(nm));
        args_out.append(s if s in avail else "None");
    }
    for nm in list(inner[len(posonly):]) + list(kwonly) {
        s = _safe(str(nm));
        if s in avail { args_out.append(str(nm) + "=" + s); }
        elif (nm in req) or (nm in kwreq) { args_out.append(str(nm) + "=None"); }
        # else: defaulted and not supplied -> omitted, the def's default holds
    }
    return "    return " + fname + "(" + _j(", ", args_out) + ")";
}

# LIFT sometimes authors a tool body as a STANDALONE script: a `def tool(...)`
# plus an `if __name__ == "__main__":` harness that reads JSON off stdin and prints
# the result. That harness is for running the tool as a subprocess. Inlined into
# the ejected module as `_name__impl`, the guard is live — the ejected artifact IS
# `__main__` — so it fires, reads empty stdin, and raises JSONDecodeError before the
# real work runs. The guard is dead weight in-process; strip it, then the leftover
# single def delegates cleanly (see _delegating_call).
def _strip_main_guard(body: str) -> str {
    import re;
    lines = body.splitlines();
    guard = re.compile(r"^\s*if\s+__name__\s*==\s*['\"]__main__['\"]\s*:");
    out: list = [];
    i = 0;
    n = len(lines);
    while i < n {
        if guard.match(lines[i]) {
            # drop the guard line and everything indented beneath it
            i += 1;
            while i < n {
                nx = lines[i];
                if (nx.strip() == "") or (nx[:1] in [" ", "\t"]) { i += 1; continue; }
                break;
            }
            continue;
        }
        out.append(lines[i]);
        i += 1;
    }
    return "\n".join(out).rstrip();
}

def _rewrite_exec_subprocess(body: str) -> str {
    # Point a `subprocess.run([sys.executable, ...])` at the in-process runner.
    # Only the CALLEE changes; every argument, keyword and the result's
    # .returncode/.stdout/.stderr surface stay exactly as the tool wrote them,
    # so this is invisible to the body around it. See envbind.runpy_src for why
    # the spawned interpreter cannot see the artifact's own dependencies.
    import re;
    return str(re.sub(
        r"\b[A-Za-z_]\w*\.run\((?=\s*\[\s*[A-Za-z_]\w*\.executable\b)",
        "_sigil_run_py(", str(body)));
}

# Indent a Python tool body to nest it inside its `__impl` wrapper WITHOUT touching
# the interior of a multi-line string literal. Blindly prefixing every line put four
# spaces inside the `src = '''import numpy...'''` block of a code-EMITTING tool, so
# the string the tool returned was valid on its first line and indented on every line
# after it — `exec()` of that carry died with "IndentationError: unexpected indent
# (<string>, line 2)". Both runtimes, identically (live: drone-planning-control's
# planner_src AND controller_src; the files the same tool wrote to disk were fine,
# which is why it read as a model failure). Only strings span lines in Python — every
# other construct is tokenised per line — so any token whose end line is past its
# start line marks interior lines that must be emitted verbatim.
def _indent_py(body: str, pad: str) -> list[any] {
    import io, tokenize;
    inside: dict[int, bool] = {};
    try {
        for tk in tokenize.generate_tokens(io.StringIO(str(body)).readline) {
            if tk.end[0] > tk.start[0] {
                r = tk.start[0] + 1;
                while r <= tk.end[0] { inside[r] = True; r += 1; }
            }
        }
    } except Exception { inside = {}; }
    out: list = [];
    i = 1;
    for ln in str(body).splitlines() {
        if inside.get(i) { out.append(ln); }
        elif ln.strip() { out.append(pad + ln); }
        else { out.append(""); }
        i += 1;
    }
    return out;
}

def _py_parse_error(body: str) -> str {
    import ast;
    try {
        ast.parse("def _f():\n" + textwrap.indent(str(body), "    "));
    } except SyntaxError as e {
        # line numbers are the body's own: the wrapper def above is line 1
        ln = (int(e.lineno) - 1) if e.lineno else 0;
        return ("line " + str(ln) + ": " if ln > 0 else "") + str(e.msg);
    } except Exception as e2 {
        return str(e2)[:120];
    }
    return "";
}

# Tools whose Python body did not parse, as gate diagnostics. Such a tool lowers
# to a stub that raises SyntaxError, which is itself valid Python: `jac check`
# passes, the compile reports FAITHFUL, and the skill dies the first time the
# walker reaches the tool (hackernews_chat_summary v4: `from datetime import
# datetime import datetime, timezone` in order_records, caught live). A gate
# that reads this list fails the compile instead, with the line to fix.
def unparseable_tools(osp: str) -> list[str] {
    out: list[str] = [];
    cur = "";
    for ln in str(osp).splitlines() {
        m: any = re.match(r"def _?([A-Za-z0-9_]+?)__impl\(", ln);
        if m { cur = str(m.group(1)); continue; }
        if "sigil: tool body failed to parse as Python" in ln {
            detail = "";
            md: any = re.search(r"failed to parse as Python \((.*?)\); the compiler refused", ln);
            if md { detail = " (" + str(md.group(1)) + ")"; }
            out.append("tool '" + (cur if cur else "?") + "': body is not valid Python" + detail
                       + " — rewrite that tool's `body:` so it parses");
        }
    }
    return out;
}

def _body_lines(body: str, params: list[any]) -> list[any] {
    out: list[any] = [];
    if _py_ok(body) {
        body = _strip_main_guard(body);
        for ln in _indent_py(body, "    ") { out.append(ln); }
        tail = _delegating_call(body, params);
        if tail { out.append(tail); }
        return out;
    }
    if _looks_shell(body) {
        cmds: list = [];
        for ln in body.splitlines() {
            s = ln.strip();
            if s and (not s.startswith("#")) { cmds.append(s); }
        }
        script = "\n".join(cmds);
        out.append("    # non-Python tool body (shell) -> subprocess");
        out.append("    import subprocess as _sp");
        # executable=bash: shell=True would otherwise hand a bash-drafted
        # script to dash, which fails on the first "(" with exit 2
        out.append("    _r = _sp.run(" + repr(script) + ", shell=True, capture_output=True,"
                   + " text=True, executable=(__import__('shutil').which('bash') or '/bin/sh'))");
        out.append("    return _r.stdout if _r.returncode == 0 else _r.stderr");
    } elif _looks_python(body) {
        # A body that is plainly Python but does not parse must NOT be degraded
        # into a stub that returns its own source: the caller then uses that
        # source text as a value (observed live -- 172 chars of source passed to
        # open(), ENAMETOOLONG), and `jac check` passes because the stub is
        # itself valid Python. Fail loudly so the repair loop can see it.
        # The parse error rides in the message so `unparseable_tools` can hand
        # the compile gate (and its repair loop) the exact line to fix.
        _perr = _py_parse_error(body);
        out.append("    # unparseable Python tool body -> refuse to ship a stub");
        out.append("    raise SyntaxError(" + repr("sigil: tool body failed to parse as Python" + ((" (" + _perr + ")") if _perr else "") + "; the compiler refused to emit a string stub for it") + ")");
    } else {
        out.append("    # non-Python tool body (CSS/JSON/template) -> returned string");
        out.append("    return " + repr(body));
    }
    return out;
}

# Rung-2: extract the FIXED prefix of a bundle command (executable + script/module),
# stopping at the first `.py` script or `-m <module>`; the tool's params become the
# trailing args. First line only, inline `#` comment stripped.
def _cmd_prefix(cmd: any) -> list[any] {
    first = str(cmd or "").splitlines()[0] if str(cmd or "").strip() else "";
    first = str(first).split("#")[0].strip();
    toks: list[any] = [tk for tk in first.split(" ") if tk];
    pfx: list = [];
    i = 0;
    while i < len(toks) {
        tk = str(toks[i]);
        pfx.append(tk);
        if tk.endswith(".py") { return pfx; }
        if tk == "-m" and (i + 1) < len(toks) { pfx.append(str(toks[i + 1])); return pfx; }
        i += 1;
    }
    # No script/module -> a plain CLI invocation. Keep EVERY token, not just the
    # executable: a fixed command like `git log --oneline -10` on a param-less
    # tool has no other way to carry its args — truncating to `git` ran the bare
    # binary (usage text, exit 1) and the whole downstream graph chewed on it.
    # Params still append after the fixed tokens at run time (see _run_cmd).
    return [str(tk2) for tk2 in toks];
}

# Rung-0: does this tool read/write the outside world at runtime (unscriptable)?
def _is_live_tool(name: any, surf: any) -> bool {
    n = str(name).lower();
    for pat in ["read_slack", "read_email", "read_drive", "read_calendar", "web_fetch",
                "web_search", "ask_user", "gh_get"] {
        if pat in n { return True; }
    }
    if n.endswith("_api") or n.endswith("_fetch") or n.endswith("_search") { return True; }
    return False;
}

# RUNG -1 normalization, done ONCE on the shared IR before any codegen. A tool
# named after a builtin, carrying no body/command of its own, is the compiler's
# to embody — and its CANONICAL sig must reach the NODE binding site, not just
# the wrapper. Splicing sig+body only onto a local copy inside _emit_tools left
# _node_tool reading the author's empty sig, so a builtin bound to a node lowered
# to a ZERO-ARG call: `_write_file()` -> "[write_file: no path given]", a silent
# no-op with a green compile (caught by real-run verification of the cookbook).
def _normalize_builtins(ir: any) -> None {
    tools = ir.get("tools");
    if not isinstance(tools, dict) { return; }
    for name in list(tools) {
        t = tools[name];
        if not isinstance(t, dict) { continue; }
        if str(t.get("body") or "").strip() or str(t.get("command") or "").strip() { continue; }
        bi = builtin(name);
        if bi is None { continue; }
        t["sig"] = str(bi["sig"]);
        t["body"] = str(bi["body"]);
        if not str(t.get("surface") or "").strip() { t["surface"] = str(bi["surface"]); }
    }
}

def _emit_tools(ir: any) -> str {
    out: list[any] = ["::py::", "import os, sys, json as _json, subprocess as _subprocess, glob as _glob, tempfile"];
    sense_tools: list[any] = [];
    act_tools: list[any] = [];
    for kv in _items(ir.get("tools")) {
        name = kv[0];
        t = kv[1];
        if not isinstance(t, dict) { continue; }
        # RUNG -1, the standard library: a tool named after a builtin, carrying no
        # body of its own, is the compiler's to embody. Its CANONICAL sig wins over
        # whatever the author wrote, so the inlined body's parameter names always
        # match the wrapper generated around them.
        bi = builtin(name) if not str(t.get("body") or "").strip() else None;
        if (bi is not None) and (not str(t.get("command") or "").strip()) {
            t = dict(t);
            t["sig"] = str(bi["sig"]);
            t["body"] = str(bi["body"]);
            if not str(t.get("surface") or "").strip() { t["surface"] = str(bi["surface"]); }
        }
        sig = _parse_sig(t.get("sig"));
        params = sig[0];
        surf = str(t.get("surface", ""));
        body = textwrap.dedent(str(t.get("body") or "")).rstrip();
        if not body.strip() {
            # EMBODIMENT LADDER (never a silent `pass`): rung 2 command -> rung 1 writer
            # -> rung 0 live-tool -> rung 3 scoped author.
            ppar = ""; cpar = ""; spar = "";
            if surf.startswith("ACT") {
                for p in params {
                    pl = str(p).lower();
                    if (not ppar) and (("path" in pl) or (pl in ["out", "dest", "file", "outfile", "filename"])) { ppar = _safe(str(p)); }
                    elif (not cpar) and (("content" in pl) or ("text" in pl) or ("data" in pl) or ("body" in pl) or ("code" in pl) or ("source" in pl)) { cpar = _safe(str(p)); }
                    if str(p) in ["output_spec", "args", "spec", "output"] { spar = _safe(str(p)); }
                }
            }
            cmd = str(t.get("command") or "").strip();
            pfx = _cmd_prefix(cmd) if cmd else [];
            # author-run detection from the RAW command: `<runner> <bare-file.(js|py)>` (2 toks,
            # second is a bare script filename) -> the tool receives program CONTENT, not a path.
            traw: list[any] = [tk for tk in str(cmd).splitlines()[0].split("#")[0].split(" ") if tk] if cmd else [];
            tgt = str(traw[1]) if len(list(traw)) == 2 else "";
            is_author_run = (tgt != "") and (tgt.endswith(".js") or tgt.endswith(".py")) and ("/" not in tgt) and (tgt != "op.py");
            if cmd and is_author_run {
                # CHANGE 3 author-run: write the program CONTENT to the target, then run it
                # (returns {ok,error,out} for an author-loop). Fixes `node program.js` where
                # the arg was content, not a path.
                runner = _q(str(traw[0]));
                cpar2 = _safe(str(params[0])) if params else "None";
                body = f"return _run_program({runner}, {_q(tgt)}, {cpar2})";
            } elif cmd and pfx {
                # RUNG 2: synthesize the bundle-command as a deterministic subprocess call.
                # Args go as (raw-name, value) pairs so _run_cmd can substitute each value
                # into its `{name}` placeholder in the command text (shell-quoted); values
                # without a placeholder append at the end as before.
                pfx_lit = "[" + _j(", ", [_q(x) for x in pfx]) + "]";
                args_lit = "[" + _j(", ", [("(" + _q(str(p)) + ", " + _safe(str(p)) + ")") for p in params]) + "]";
                body = f"return _run_cmd({pfx_lit}, {args_lit})";
            } elif surf.startswith("ACT") and ppar and cpar {
                body = f"return _write_artifact(str({cpar}), _clean_path({ppar}))";
            } elif surf.startswith("ACT") and ("artifact" in surf) {
                c0 = cpar if cpar else (_safe(str(params[0])) if params else "None");
                if (not spar) and (len(list(params)) > 1) { spar = _safe(str(params[1])); }
                if not spar { spar = "None"; }
                body = f"return _emit_surface({c0}, {spar})";
            } elif _is_live_tool(name, surf) {
                # RUNG 0: live-integration tool -> real fetch or honest sentinel, never scripted.
                _FALLBACKS.append(str(name) + "(live)");
                args_lit2 = "[" + _j(", ", [_safe(str(p)) for p in params]) + "]";
                body = f"return _live_tool({_q(str(name))}, {args_lit2})";
            } else {
                # EMBODIMENT LADDER rung 3: no runnable body -> a SCOPED GENERATE author-run
                # envelope (never a silent `pass`). Context = tool doc + bound inputs; the
                # runner authors a script for this job, runs it, verifies, re-authors on fail.
                _FALLBACKS.append(str(name));
                doc = str(t.get("doc") or "");
                job = str(name) + ((": " + doc) if doc else "");
                ctx = _q(job) + " + \"\\nInputs:\"";
                for p in params { ctx = ctx + " + \" " + _safe(str(p)) + "=\" + str(" + _safe(str(p)) + ")"; }
                outp = ppar if ppar else "None";
                body = f"return _scoped_author_run({ctx}, {outp})";
            }
        }
        # Default every param to None: byLLM/LLMs sometimes emit a tool call with
        # missing args; a required positional would raise TypeError ("missing
        # argument") and the model retries blindly. With defaults, the body's own
        # guards return a helpful message instead, so the model self-corrects.
        sig_params = _j(", ", [(_safe(p) + "=None") for p in params]) if params else "";
        out.append("");
        # The tool is emitted as an impl plus a thin traced wrapper. Every caller
        # (walker node, dispatcher, ReAct wrapper) hits the wrapper, so a run shows
        # the call and its return — what was handed in, what came back, how long —
        # instead of a node name with opaque work behind it.
        fnm = _toolfn_prefix(name);
        out.append("def " + fnm + "__impl(" + sig_params + "):");
        for fl in _body_lines(_rewrite_exec_subprocess(body), params) { out.append(fl); }
        pairs = _j(", ", [("(" + _q(str(p)) + ", " + _safe(str(p)) + ")") for p in params]);
        # The tool boundary (ais-spec §7.7): a declared object reaches the body as a
        # mapping and a declared enum as its member's name, whatever this backend
        # holds in the carry; the result converts back. The wrapper is the one
        # place every call passes through, so it is the one place that converts.
        fwd = _j(", ", [("_sigil_abi_in(" + _safe(str(p)) + ")") for p in params]);
        out.append("");
        out.append("def " + fnm + "(" + sig_params + "):");
        out.append("    return _tui_tool(" + _q(str(name)) + ", [" + pairs + "], "
                   + "lambda: _sigil_abi_out(" + fnm + "__impl(" + fwd + ")))");
        serves = _list(t.get("serves"));
        if surf == "OBSERVE" { sense_tools.append([name, params, serves]); }
        elif surf.startswith("ACT") { act_tools.append([name, params, serves]); }
    }
    arg_fields: list[any] = [];
    for kv2 in _items(ir.get("types")) {
        td = kv2[1];
        if isinstance(td, dict) and td.get("kind") == "object" {
            for fkv in _items(td.get("fields")) { arg_fields.append(fkv[0]); }
        }
    }
    if sense_tools { out += _dispatcher_lines("_run_sense", sense_tools, arg_fields, True); }
    if act_tools { out += _dispatcher_lines("_run_act", act_tools, arg_fields); }
    out.append(_shared_helpers());
    out.append("::py::");
    # A py-block delimiter is NOT line-anchored: ANY occurrence of the marker inside
    # the emitted python — a LIFT-authored tool body, a docstring, even a comment —
    # closes the block early, so the rest of the module (the MCP shim, the entry
    # point) gets parsed as Jac and the artifact dies with a syntax error nowhere
    # near the cause (hit live while editing the runtime; a Jac-authoring skill whose
    # body quotes the marker would hit it the same way). Neutralize every occurrence
    # inside the block, keeping only the two delimiters this function just emitted.
    return _seal_py_block(_j("\n", out));
}

# Keep exactly the outermost pair of py delimiters; defuse any marker between them.
def _seal_py_block(src: str) -> str {
    parts: list[str] = [str(p) for p in str(src).split("::py::")];
    if len(parts) <= 3 { return str(src); }
    inner: str = str(_j(":: py ::", parts[1:len(parts) - 1]));
    return str(parts[0]) + "::py::" + inner + "::py::" + str(parts[len(parts) - 1]);
}

# Typed Jac wrappers + `sem` for the autonomy (ReAct) tools a GEN slot exposes.
# byLLM builds the tool schema from these — a bare ::py:: impl with =None params
# and no docstring yields a weak/optional schema, so the model fumbles (empty
# {} calls, or guessing the arg key like `code`). A typed REQUIRED param + a sem
# description makes the call deterministic. The wrapper just forwards to the impl.
def _emit_tool_wrappers(ir: any) -> str {
    autos: list = [];
    for n in _list(ir.get("nodes")) {
        if not isinstance(n, dict) { continue; }
        au = _dict(n.get("autonomy"));
        for tt in _list(au.get("tools")) {
            if (str(tt).upper() not in PSEUDO_TOOLS) and (str(tt) not in autos) { autos.append(str(tt)); }
        }
    }
    tools = _dict(ir.get("tools"));
    out: list = [];
    for tn in autos {
        t = tools.get(tn);
        params = _parse_sig(t.get("sig"))[0] if isinstance(t, dict) else [];
        sig = _j(", ", [(_safe(p) + ": str") for p in params]);
        callargs = _j(", ", [_safe(p) for p in params]);
        out.append(f"def {_safe(tn)}({sig}) -> str {{ return str(" + _toolfn_prefix(tn) + f"({callargs})); }}");
        doc = (t.get("doc") if isinstance(t, dict) else "") or ("invoke the " + str(tn) + " tool");
        out.append(f"sem {_safe(tn)} = {_q(doc)};");
    }
    return _j("\n", out);
}

def _emit_knowledge(ir: any) -> str {
    out: list = [];
    for kv in _items(ir.get("knowledge")) {
        name = kv[0];
        k = kv[1];
        if not isinstance(k, dict) { continue; }
        for key in ["pattern", "template", "fix", "body"] {
            if k.get(key) {
                gname = _safe(name).upper();
                out.append(f"glob {gname}: str =\n{_block_lit(k[key])};");
                break;
            }
        }
    }
    return _j("\n", out);
}

def _emit_types(ir: any) -> str {
    out: list = [];
    types = ir.get("types");
    for kv in _items(types) {
        name = kv[0];
        t = kv[1];
        if not isinstance(t, dict) { continue; }
        kind = t.get("kind");
        if kind == "enum" {
            members = _list(t.get("members"));
            out.append(f"enum {name} {{ {_j(', ', members)} }}");
            if t.get("doc") { out.append(f"sem {name} = {_q(t['doc'])};"); }
        } elif kind == "object" {
            out.append(f"obj {name} {{");
            for fkv in _items(t.get("fields")) {
                fname = fkv[0];
                f = fkv[1];
                ftype = f.get("type") if isinstance(f, dict) else f;
                jt = _jac_type(ftype, types);
                ft = jt[0];
                fd = jt[1];
                # obj fields feed byLLM structured output — it cannot generate a
                # schema for `any` (typing.Any). Demote to a typed str so EXTRACT
                # over this obj works (unions like "path|str|?" land here).
                if ft == "any" { ft = "str"; fd = "\"\""; }
                elif "any" in ft { ft = ft.replace("any", "str"); }   # list[any]/dict[..,any] also break byLLM schema
                out.append(f"    has {_safe(fname)}: {ft} = {fd};");
            }
            out.append("}");
            if t.get("doc") { out.append(f"sem {name} = {_q(t['doc'])};"); }
            for fkv2 in _items(t.get("fields")) {
                fname2 = fkv2[0];
                f2 = fkv2[1];
                if isinstance(f2, dict) and f2.get("doc") {
                    out.append(f"sem {name}.{_safe(fname2)} = {_q(f2['doc'])};");
                }
            }
        }
    }
    # The return half of the tool boundary (ais-spec §7.7). A tool body hands back
    # a declared enum as its member's name and a declared object as a mapping; the
    # walker holds the member and the obj. One typed coercion per declared type,
    # called by _assign_carry. Total like every other carry coercion here: a value
    # that does not fit leaves the carry as it was.
    for kv3 in _items(types) {
        cname = kv3[0];
        ct = kv3[1];
        if not isinstance(ct, dict) { continue; }
        if ct.get("kind") == "enum" {
            out.append(f"def _sigil_as_{cname}(v: any, cur: {cname}) -> {cname} {{");
            out.append(f"    if isinstance(v, {cname}) {{ return v; }}");
            out.append("    nm = str(getattr(v, \"name\", v)).strip();");
            for m in _list(ct.get("members")) {
                out.append(f"    if nm == {_q(str(m))} {{ return {cname}.{m}; }}");
            }
            out.append("    return cur;");
            out.append("}");
        } elif ct.get("kind") == "object" {
            out.append(f"def _sigil_as_{cname}(v: any, cur: {cname}) -> {cname} {{");
            out.append(f"    if isinstance(v, {cname}) {{ return v; }}");
            out.append("    if not isinstance(v, dict) { return cur; }");
            out.append(f"    made = {cname}();");
            for fkv3 in _items(ct.get("fields")) {
                fn3 = fkv3[0];
                fdef = fkv3[1];
                ft3 = str(_jac_type(fdef.get("type") if isinstance(fdef, dict) else fdef, types)[0]);
                fs = _safe(fn3);
                got = "v[" + _q(str(fn3)) + "]";
                if ft3 == "str" { rhs = f"str({got})"; }
                elif ft3 == "int" { rhs = f"int(_as_num({got}, made.{fs}, True))"; }
                elif ft3 == "float" { rhs = f"float(str(_as_num({got}, made.{fs}, False)))"; }
                elif ft3 == "bool" { rhs = f"bool({got})"; }
                elif (ft3 in types) and (types[ft3].get("kind") in ["enum", "object"]) { rhs = f"_sigil_as_{ft3}({got}, made.{fs})"; }
                else { rhs = ""; }
                fin = _list_inner_declared(fdef.get("type") if isinstance(fdef, dict) else fdef, types);
                if fin {
                    # a list of a declared type inside the object: fit each element
                    out.append("    if isinstance(v.get(" + _q(str(fn3)) + "), (list, tuple)) { setattr(made, " + _q(str(fs))
                               + ", [_sigil_as_" + fin + "(_e, " + str(_jac_type(fin, types)[1]) + ") for _e in list(" + got + ")]); }");
                    continue;
                }
                if rhs {
                    out.append("    if (" + _q(str(fn3)) + " in v) and (" + got + " is not None) { made." + fs + " = " + rhs + "; }");
                } else {
                    out.append("    if (" + _q(str(fn3)) + " in v) and (" + got + " is not None) { setattr(made, " + _q(str(fs)) + ", " + got + "); }");
                }
            }
            out.append("    return made;");
            out.append("}");
        }
    }
    return _j("\n", out);
}

def _node_index(ir: any) -> dict[str, any] {
    types = ir.get("types");
    idx: dict[str, any] = {};
    for n in _list(ir.get("nodes")) {
        if isinstance(n, dict) and n.get("id") {
            idx[n["id"]] = [_arch(n["id"], types), n];
        }
    }
    return idx;
}

# Gather the knowledge items RESIDENT on a node and fold their doc + code
# pattern into the slot prompt, so the GENERATE author actually SEES the owned
# helpers / scaffolds (e.g. `from core.gif_builder import GIFBuilder`) and imports
# them instead of reinventing them. This is the "knowledge sits on the node" half.
# Render any knowledge value (str / list / dict) to text so NOTHING is truncated.
def _render_val(v: any) -> str {
    if v is None { return ""; }
    if isinstance(v, str) { return str(v); }
    if isinstance(v, list) {
        rows: list = [];
        for x in v { rows.append("- " + _render_val(x)); }
        return _j("\n", rows);
    }
    if isinstance(v, dict) {
        rows2: list = [];
        for kv in v.items() { rows2.append(str(kv[0]) + ": " + _render_val(kv[1])); }
        return _j("\n", rows2);
    }
    return str(v);
}

# Render a full knowledge entry — doc + EVERY content sub-field (pattern, value,
# items, rules, presets, axes, must_be, constraints, dimensions, …). The previous
# version emitted only doc + one code field, truncating the real payload to headers
# / line-pointers (the #3 grounding gap).
def _render_knowledge(name: any, k: any) -> str {
    parts: list = [];
    if k.get("doc") { parts.append(str(k.get("doc"))); }
    for kv in k.items() {
        key = str(kv[0]);
        if key in ["resident_on", "doc", "modality", "summary_for"] { continue; }
        rv = _render_val(kv[1]);
        if rv.strip() { parts.append(key + ":\n" + rv); }
    }
    return "[" + str(name) + "]\n" + _j("\n", parts);
}

def _slot_seed(ir: any, nid: any) -> str {
    blocks: list = [];
    for kv in _items(ir.get("knowledge")) {
        k = kv[1];
        if not isinstance(k, dict) { continue; }
        if nid not in list(_aslist(k.get("resident_on"))) { continue; }
        blocks.append(_render_knowledge(str(kv[0]), k));
    }
    if not blocks { return ""; }
    return "\n\nResources resident on this node — USE these (owned helpers must be imported, not reinvented; rules/data are authoritative):\n\n" + _j("\n\n", blocks);
}

# Build a slot's call-args. Slot params are demoted `any`->`str` (byLLM can't
# schematize Any), but the walker carry `has` stays `any`; so a scalar-`any` carry
# passed straight in fails Jac's checker (E1053 Any->str). Cast those at the call.
def _slot_args(creads: any, carries: any, types: any) -> str {
    parts: list = [];
    for r in creads {
        c = carries.get(r) if isinstance(carries, dict) else None;
        # cast on the JAC-MAPPED type (what the carry `has` becomes): anything that
        # lowers to `any` (bare `any`, unions like `path | str`, etc.) is demoted to a
        # `str` slot param, so the `any` carry needs a str() cast at the call.
        jt = str(_jac_type(c.get("type"), types)[0]) if isinstance(c, dict) else "";
        # str inputs to a MODEL slot are capped (see _cap_in): a whole data file
        # routed into a decision slot blew the context window (exoplanet,
        # light-curve CSV into a SELECT). Code nodes take the full carry.
        # a list/dict carry is capped the same way, shape preserved: a whole light
        # curve as {"time": [...], "flux": [...]} went into a decision slot verbatim
        # (801k tokens on a 128k model; exoplanet gpt4o 3/4, every tool errored).
        # Tested BEFORE the `any` arm: `list[any]` / `dict[str, any]` are containers,
        # not `any` (they contain the substring since jac 0.37 forbade bare generics)
        if jt.startswith("list") { parts.append(f"list(_cap_seq(self.{_safe(r)}))"); }
        elif jt.startswith("dict") { parts.append(f"dict(_cap_seq(self.{_safe(r)}))"); }
        elif "any" in jt { parts.append(f"str(_cap_in(self.{_safe(r)}))"); }
        elif jt == "str" { parts.append(f"str(_cap_in(self.{_safe(r)}))"); }
        else { parts.append(f"self.{_safe(r)}"); }
    }
    return _j(", ", parts);
}

# byLLM cannot schematize a bare `dict`/`list` ("Untyped dict is not supported for
# schema generation"), so a slot returning one must be widened to a parameterized
# form before it can be emitted at all.
def _schematizable(t: str) -> str {
    s = str(t).strip();
    # `dict[str, any]` is what _jac_type emits for an untyped dict carry; byLLM
    # cannot schematize `any` values either, so it narrows exactly as bare `dict` did
    if (s == "dict") or (s == "dict[str, any]") { return "dict[str, str]"; }
    if s == "list" { return "list[str]"; }
    return s;
}

# A tool body annotates the params it needs — `def render(header_fields: dict)`.
# When a GEN slot writes an UNTYPED carry that such a tool consumes, coercing the
# slot to `str` hands the tool a string it will immediately `.get()` on: a runtime
# failure baked into the contract, identical on every model. Adopt the consumer's
# annotation instead. Matching is by param name, the same join `_bind_carry_arg`
# already uses to thread carries into tools.
def _consumer_hint(ir: any, carry: str) -> str {
    import ast;
    for kv in _items(ir.get("tools")) {
        t = kv[1];
        if not isinstance(t, dict) { continue; }
        body = textwrap.dedent(str(t.get("body") or ""));
        if not body.strip() { continue; }
        try { tree = ast.parse(body); } except Exception { continue; }
        for st in tree.body {
            if not (isinstance(st, ast.FunctionDef) or isinstance(st, ast.AsyncFunctionDef)) { continue; }
            for a in st.args.args {
                if str(a.arg) != str(carry) { continue; }
                ann = a.annotation;
                if ann is None { continue; }
                if isinstance(ann, ast.Name) and (str(ann.id) in ["dict", "list"]) {
                    return _schematizable(str(ann.id));
                }
            }
        }
    }
    return "";
}

# Guard-literal map: carry -> the string literals its route guards test with
# ==. A str discriminator produced by a slot is otherwise UNCONSTRAINED — the
# model can answer outside the guard set and the route dead-ends (caught live:
# xlsx's tool_choice slot said "spreadsheet_primary_io"; guards knew "pandas"/
# "openpyxl"; 8/9 cells silently no-opped). The slot's sem gets the value set.
def _guard_literals(ir: any, carries: any) -> dict[str, any] {
    import re;
    out: dict[str, any] = {};
    for e in _list(ir.get("edges")) {
        g = str(e.get("guard") or "");
        m = re.match(r"\s*(?:not\s+)?([A-Za-z_]\w*)\s*==\s*(.+)$", g);
        if not m { continue; }
        fld = str(m.group(1));
        rhs: str = str(m.group(2)).strip();
        if not (rhs.startswith("\"") or rhs.startswith("'")) {
            rhs = str(re.split(r"[\s(]", rhs, maxsplit=1)[0]);
        }
        val = rhs.strip("\"'");
        if not val { continue; }
        if val.lower() in ["true", "false"] { continue; }
        if re.match(r"^-?\d+(\.\d+)?$", val) { continue; }
        if val in list(carries) { continue; }
        cur: list[any] = list(out.get(fld, []));
        if val not in cur { cur.append(val); }
        out[fld] = cur;
    }
    return out;
}

# Is this node the one whose output IS the user-facing deliverable? (its written
# carry is read by an ACT/file-writing node, or by the terminal report). Those
# slots legitimately own the task's output checklist; procedural steps do not.
def _is_deliverable_node(ir: any, n: any) -> bool {
    writes = _list(n.get("writes"));
    if not writes { return False; }
    w0 = str(writes[0]);
    for m in _list(ir.get("nodes")) {
        if not isinstance(m, dict) { continue; }
        if w0 in _list(m.get("reads")) and str(m.get("type","")) in ["ACT", "RETURN"] { return True; }
    }
    # a slot that nothing downstream consumes except the final report is a deliverable too
    consumed = False;
    for m in _list(ir.get("nodes")) {
        if isinstance(m, dict) and m.get("id") != n.get("id") and w0 in _list(m.get("reads")) { consumed = True; }
    }
    return not consumed;
}

def _emit_slots(ir: any) -> str {
    out: list = [];
    types = ir.get("types");
    wlk = _dict(ir.get("walker"));
    carries = _dict(wlk.get("carries"));
    gl_map = _guard_literals(ir, carries);
    for n in _list(ir.get("nodes")) {
        if not isinstance(n, dict) { continue; }
        nt = str(n.get("type", ""));
        # SPAWN fans out to sibling walkers; each runs ONE worker slot over its
        # sub-task string. Emit that worker here (its own scoped by-llm cognition,
        # optionally with the node's autonomy tools).
        if nt == "PARALLEL" {
            wname = _spawn_worker(n["id"]);
            wtools = "";
            wau = _dict(n.get("autonomy"));
            if isinstance(wau, dict) and wau.get("tools") {
                wreal = [tt for tt in _list(wau.get("tools")) if str(tt).upper() not in PSEUDO_TOOLS];
                if wreal { wtools = f"(tools=[{_j(', ', [_safe(tt) for tt in wreal])}, *_skill_tools()])"; }
            }
            # A fan-out worker is prose like any other slot, and is the one most
            # likely to ramble: it runs unattended, N at a time, and nothing
            # downstream reads it but the join. Budget it the same way.
            _wopts: list = [];
            if wtools { _wopts.append(str(wtools)[1:-1]); }
            _wbud = _slot_budget("str", types);
            if _wbud > 0 { _wopts.append(f"max_tokens={_wbud}"); }
            _wllm = ("(" + _j(", ", _wopts) + ")") if _wopts else "";
            out.append(f"def {wname}(task: str) -> str by llm{_wllm};");
            wdoc = str(n.get("doc") or "").strip();
            wsem = (wdoc + " " if wdoc else "") + "You are ONE parallel worker handling a single sub-task from a larger fan-out. Do just this sub-task fully and return a short result of what you did and where any output landed.";
            out.append(f"sem {wname} = {_q(wsem)};");
            continue;
        }
        # Emit a by-llm slot for every node the walker invokes as cognition: the
        # semantic instructions and DELEGATE. The reader has already rewritten the
        # legacy model-owned OBSERVE/ACT/LOOP/BRANCH forms into these (sigil_ais),
        # so the opcode alone decides.
        if nt not in GEN_TYPES { continue; }
        # A DELEGATE lifted from a legacy CALL keeps that form's contract: it
        # always has context (`task` when it reads nothing) and returns text.
        legacy_call = str(n.get("from_legacy") or "") == "CALL";
        slot = _slot_name(n["id"], carries);
        # Cap the slot's arity so byLLM's schema stays manageable — but 6 was low
        # enough to silently drop real inputs: a verification-gate repair reads the
        # attempt + one verdict per check and blows past it, losing the tail with no
        # diagnostic. Losing a declared read makes the slot unable to do its job, so
        # keep the ceiling generous.
        creads = [r for r in _list(n.get("reads")) if r in list(carries)][:SLOT_ARITY_CAP];
        if legacy_call and (not creads) and ("task" in list(carries)) { creads = ["task"]; }
        params: list = [];
        for r in creads {
            jt = _jac_type(carries[r].get("type"), types);
            pt = str(jt[0]);
            if "any" in pt { pt = pt.replace("any", "str"); }   # byLLM can't schematize Any
            params.append(f"{_safe(r)}: {pt}");
        }
        outt = n.get("output");
        ret = "str";
        if legacy_call {
            ret = "str";
        } elif outt and (outt in types) {
            ret = str(outt);
        } elif n.get("writes") {
            wf = _list(n.get("writes"))[0];
            if wf in carries { jt2 = _jac_type(carries[wf].get("type"), types); ret = str(jt2[0]); }
        }
        # byLLM can't schematize Any in a slot return. Before falling back to str,
        # let the carry's CONSUMER decide: a tool that reads it as a dict must not
        # be handed a string.
        _mw = _multi_writes(n, carries, types);
        if "any" in ret {
            hint = "";
            _w0 = "";
            if n.get("writes") {
                _w0 = str(_list(n.get("writes"))[0]);
                hint = _consumer_hint(ir, _w0);
            }
            if _single_record_item(n, carries, types) {
                ret = "list[" + _emit_record_obj(out, n["id"], _record_fields_for(n, _w0, carries, types), types) + "]";
            } else { ret = hint if hint else ret.replace("any", "str"); }
        }
        ret = _schematizable(ret);
        if _mw {
            _oname = _multi_out_type(n["id"], types);
            _fields: list = [];
            for _w in _mw {
                _jt = _jac_type(carries[_w].get("type"), types);
                _pt = str(_jt[0]);
                _dv = str(_jt[1]);
                # Untyped fields follow the single-write slot's rules, never a
                # blanket `str`: a list stays a list (records get an element obj),
                # a dict stays a dict, and only a true `any` becomes text.
                if _pt == "list[any]" {
                    _wrf = _record_fields_for(n, str(_w), carries, types);
                    _pt = ("list[" + _emit_record_obj(out, n["id"], _wrf, types) + "]") if _wrf else "list[str]";
                    _dv = "[]";
                } elif "any" in _pt and _pt.startswith("dict") {
                    _pt = "dict[str, str]"; _dv = "{}";
                } elif "any" in _pt {
                    _wh = _consumer_hint(ir, str(_w));
                    if _wh { _pt = _wh; _dv = "{}" if _wh.startswith("dict") else "[]"; }
                    else { _pt = "str"; _dv = "\"\""; }
                }
                _pt = _schematizable(_pt);
                if _pt.startswith("dict") { _dv = "{}"; }
                if _pt.startswith("list") { _dv = "[]"; }
                _fields.append(f"    has {_safe(_w)}: {_pt} = {_dv};");
            }
            out.append(f"obj {_oname} {{");
            for _fl in _fields { out.append(_fl); }
            out.append("}");
            ret = _oname;
        }
        tools = "";
        au = _dict(n.get("autonomy"));
        if isinstance(au, dict) and au.get("tools") {
            real = [tt for tt in _list(au.get("tools")) if str(tt).upper() not in PSEUDO_TOOLS];
            if real {
                names = _j(", ", [_safe(tt) for tt in real]);
                # `*_skill_tools()`: the OTHER compiled skills Sigil says this run
                # may use (prelude helper; empty for an ejected artifact or any
                # harness that isn't Sigil). Appended ONLY to a slot that already
                # has tools — handing tools to a slot that had none would turn a
                # single typed generation into a ReAct loop with a finish_tool,
                # which is a different program than the IR asked for.
                # SPLAT, not `+`: the helper lives in the module's ::py:: prelude,
                # so its return type is Unknown to the checker and `list + Unknown`
                # is a type error — which COMPILE, the compile oracle, would fail on.
                tools = f"(tools=[{names}, *_skill_tools()])";
            }
        }
        psig = _j(", ", params);
        # `tools` already arrives as a complete "(tools=[...])" or "". Options are
        # merged rather than appended so a slot can carry both.
        _opts: list = [];
        if tools { _opts.append(str(tools)[1:-1]); }
        _bud = _slot_budget(ret, types);
        if _bud > 0 { _opts.append(f"max_tokens={_bud}"); }
        _llmopts = ("(" + _j(", ", _opts) + ")") if _opts else "";
        out.append(f"def {slot}({psig}) -> {ret} by llm{_llmopts};");
        seed = _slot_seed(ir, n["id"]);
        doc = str(n.get("doc") or "");
        semtext = doc + seed;
        # TASK-SCOPE (bench finding, data-privacy-expert t2): a procedural slot
        # that reads the raw `task` also sees the task's OUTPUT-FORMAT checklist
        # ("Required content: these literal strings MUST appear in your output…").
        # That stronger-worded directive hijacked `contain_breach` /
        # `preserve_evidence` into emitting the notification deliverable instead of
        # their own step (judge: MISSED). A step slot is told, explicitly, that the
        # task is context for THIS step only and the deliverable checklist is not
        # its job. Terminal/deliverable-producing slots (the ones whose write IS
        # the artifact) are left alone — for them the checklist is the point.
        if ("task" in creads) and (not legacy_call) and (not _is_deliverable_node(ir, n)) {
            semtext = semtext + " SCOPE: `task` is background context for THIS step only. Do exactly this step and return only its result. Any output-format or 'required content / literal strings' checklist inside the task applies to the FINAL deliverable, not to this step — do not produce the deliverable here.";
        }
        # discriminator slot: its written carry feeds ==-literal route guards.
        # Constrain the answer to the guard set, or the route can dead-end.
        if (ret == "str") and n.get("writes") {
            wf0 = str(_list(n.get("writes"))[0]);
            lits = list(gl_map.get(wf0) or []);
            if lits {
                semtext = semtext + " Answer with EXACTLY one of: "
                    + ", ".join(["'" + str(x) + "'" for x in lits])
                    + " — that exact string, nothing else.";
            }
        }
        if semtext.strip() {
            if seed { out.append(f"sem {slot} =\n{_block_lit(semtext)};"); }
            else { out.append(f"sem {slot} = {_q(semtext)};"); }
        }
        # EDIT MODE companion (see _edit_source): same inputs, returns only the
        # changed spans as SEARCH/REPLACE blocks; the node applies them and falls
        # back to the whole-text slot above when any block fails to apply.
        # _block_lit, not _q: the block format needs its newlines.
        _esrc = _edit_source(n, carries, types, creads);
        if _esrc and (ret == "str") {
            out.append(f"def {slot}_edits({psig}) -> str by llm{_llmopts};");
            out.append(f"sem {slot}_edits =\n{_block_lit(semtext + _edit_mode_sem(_esrc))};");
        }
    }
    # error escape hatch: a repair slot any script-running node falls back to when
    # the authored script crashes at runtime (see _exec_repair_lines).
    if "script" in list(carries) {
        out.append("def repair_script(script: str, error: str) -> str by llm;");
        out.append("sem repair_script = \"The authored script failed at runtime with the given error. Return a COMPLETE, corrected, self-contained replacement script that fixes the error (and only what the error requires) — output runnable code only, no prose, no markdown fences.\";");
    }
    return _j("\n", out);
}

# Use the guard's OWN field name (the IR guard names the routing field, e.g.
# `mode in {...}`) so we route on the carry that actually exists.
# A join's arrival term for a source that lives under a ROUTE: the label is the
# edge's guard, or `__default__:<route>` for the route's unguarded (else) edge,
# which holds exactly when none of the route's guarded edges does.
def _join_cond(lab: str, route_conds: dict[str, any], m2e: any, carries: any, types: any) -> str {
    if lab.startswith("__default__:") {
        sib = _list(route_conds.get(lab[len("__default__:"):], []));
        if not sib { return ""; }
        alts: list = [];
        for g in sib {
            c = _guard_to_cond(g, m2e, carries, types);
            if c { alts.append("(" + str(c) + ")"); }
        }
        if not alts { return ""; }
        return "not (" + _j(" or ", alts) + ")";
    }
    if lab.startswith("__nth__:") {
        # the i-th guarded edge of a BRANCH: its own guard, and none before it
        rest = lab[len("__nth__:"):];
        idx = int(rest.split(":", 1)[0]);
        sibs = _list(route_conds.get(rest.split(":", 1)[1], []));
        if idx >= len(sibs) { return ""; }
        mine = str(_guard_to_cond(sibs[idx], m2e, carries, types));
        if not mine { return ""; }
        earlier: list = [];
        for g2 in sibs[:idx] {
            c2 = _guard_to_cond(g2, m2e, carries, types);
            if c2 { earlier.append("(" + str(c2) + ")"); }
        }
        if not earlier { return mine; }
        return "(" + mine + ") and not (" + _j(" or ", earlier) + ")";
    }
    return str(_guard_to_cond(lab, m2e, carries, types));
}

def _guard_to_cond(guard: any, member_to_enum: any, carries: any = None, types: any = None) -> str {
    g = str(guard).strip();
    m: any = re.match(r"(\w+)\s+in\s+\{(.+)\}", g);
    if m {
        fld = _safe(m.group(1));
        members = [x.strip() for x in str(m.group(2)).split(",") if x.strip()];
        terms: list = [];
        for mem in members {
            en = member_to_enum.get(mem, "");
            terms.append(f"{en}.{mem}" if en else _q(mem));
        }
        joined = _j(", ", terms);
        return f"self.{fld} in [{joined}]";
    }
    m2: any = re.match(r"(\w+)\s*==\s*['\"]?(\w+)['\"]?\s*$", g);
    if m2 {
        fld2 = _safe(m2.group(1));
        mem2 = str(m2.group(2));
        # A true/false RHS is a VERDICT, not an enum member. Quoting it compared a
        # bool carry to the string "true" — both branches dead, the walker stalled
        # at the route forever. Translate by the carry's declared type instead.
        bt = _bool_guard(fld2, mem2, "==", carries, types);
        if bt { return bt; }
        en2 = member_to_enum.get(mem2, "");
        if en2 { return f"self.{fld2} == {en2}.{mem2}"; }
        # Not a verdict and not an enum member: this shape has nothing to add, and
        # quoting the right-hand side here turned `count == 0` into
        # `self.count == "0"`, an int compared with a string, false for every
        # value. The general lowerer below keeps a number a number.
    }
    # Anything else — `budget < 3`, `errors != ""`, `n >= limit` — goes to the
    # general comparison lowerer rather than degrading to `True`. The two shapes
    # above are the ROUTE-specific ones (enum membership, enum equality); the
    # rest of the guard grammar is _guard_expr's job and it has always handled
    # it for non-ROUTE edges. Returning `True` here made an unsupported guard an
    # ALWAYS-TAKEN branch: a repair edge guarded on a round budget became
    # unbounded, and the give-up edge behind it became unreachable.
    #
    # Delegate ONLY when the guard's subject is a real carry. A guard naming
    # nothing the walker holds ("more", "finished") is not lowerable at all:
    # `self.more` reads a field that does not exist, so BOTH branches go dead and
    # the route falls through instead of looping. Those keep the permissive
    # default they have always had — narrowing that is a separate change, and it
    # needs an issue channel to report the unlowerable guard rather than guess.
    cd: any = carries or {};
    subj: any = re.match(r"^(?:not\s+)?([A-Za-z_]\w*)", g);
    if cd and subj and (_safe(str(subj.group(1))) not in list(cd)) { return "True"; }
    return _guard_expr(g, member_to_enum, carries, types);
}

# Shared true/false-RHS translation for both guard lowerers. Returns "" when the
# guard isn't a boolean verdict; carries/types decide the shape: a bool carry
# lowers to its truthy form, a str/any carry to a case-normalized compare (the
# model may have stringified the verdict either way).
def _bool_guard(fld: str, rhs: str, op: str, carries: any, types: any) -> str {
    rl = str(rhs).strip().lower();
    if rl not in ["true", "false"] { return ""; }
    want = (rl == "true");
    if op == "!=" { want = not want; }
    cd: any = carries or {};
    ct = "";
    if fld in list(cd) { ct = str(_jac_type(cd[fld].get("type"), (types or {}))[0]); }
    if ct == "bool" { return (f"self.{fld}") if want else (f"not self.{fld}"); }
    if ct in ["str", "any"] {
        cmp = "==" if want else "!=";
        return f"str(self.{fld}).lower() {cmp} \"true\"";
    }
    return (f"self.{fld} == True") if want else (f"self.{fld} == False");
}

# `Enum.member` when `carry` is declared with an enum type that has `member`, else "".
def _enum_member_of(carry: str, member: str, carries: any, types: any) -> str {
    cd: any = carries or {};
    td: any = types or {};
    base = str(carry).split(".")[0];
    if base not in list(cd) { return ""; }
    ct = str((cd[base] or {}).get("type") or "").strip();
    if (ct in list(td)) and isinstance(td[ct], dict) and (td[ct].get("kind") == "enum")
       and (member in [str(x) for x in _list(td[ct].get("members"))]) {
        return ct + "." + member;
    }
    return "";
}

# General guard -> Jac boolean expression. Handles enum-in, comparisons over carry
# paths (`spec.optimize_for_size == true`, `recalc.status == "errors_found"`,
# `build_attempts < 2`), and bare/negated carries. Falls back to True (advance) so
# an unparseable guard never breaks compilation.
def _guard_expr(g: any, m2e: any, carries: any = None, types: any = None) -> str {
    s = str(g).strip();
    mi: any = re.match(r"(" + GUARD_PATH + r")\s+in\s+\{(.+)\}$", s);
    if mi {
        fp = str(mi.group(1));
        fld = _safe(fp) if re.match(r"^\w+$", fp) else fp;
        terms: list = [];
        for mem in [x.strip() for x in str(mi.group(2)).split(",") if x.strip()] {
            en = m2e.get(mem, "");
            terms.append(f"{en}.{mem}" if en else _q(mem));
        }
        return f"self.{fld} in [{_j(', ', terms)}]";
    }
    mc: any = re.match(r"(not\s+)?(" + GUARD_PATH + r")\s*(==|!=|>=|<=|>|<)\s*(.+)$", s);
    if mc {
        neg = "not " if mc.group(1) else "";
        left = "self." + str(mc.group(2));
        op = str(mc.group(3));
        rt: str = str(mc.group(4)).strip();
        # Take only the leading token of the RHS — IR guards often carry an inline
        # parenthetical/prose comment, e.g. `pages > 1 (user requested more)`. Keep
        # `1`, drop the rest, so a numeric/enum RHS doesn't get quoted as a string.
        if not (rt.startswith("\"") or rt.startswith("'")) {
            rt = str(re.split(r"[\s(]", rt, maxsplit=1)[0]);
        }
        # true/false RHS — bare OR quoted — is a verdict: translate by carry type
        # (see _bool_guard) so a bool carry never gets compared to a string.
        if (op in ["==", "!="]) and re.match(r"^\w+$", str(mc.group(2))) {
            bg = _bool_guard(_safe(str(mc.group(2))), rt.strip("\"'"), op, carries, types);
            if bg { return neg + bg; }
        }
        rl = rt.lower();
        rv = "";
        if rl == "true" { rv = "True"; }
        elif rl == "false" { rv = "False"; }
        elif (rt.startswith("\"") or rt.startswith("'")) and _enum_member_of(str(mc.group(2)), rt.strip("\"'"), carries, types) {
            # a quoted member name against an ENUM carry is the member, not a string:
            # `kind != 'alpha'` compared a member with a str and was true for every
            # value (the `==` form is caught earlier, in _guard_to_cond)
            rv = _enum_member_of(str(mc.group(2)), rt.strip("\"'"), carries, types);
        }
        elif rt.startswith("\"") or rt.startswith("'") { rv = rt; }
        elif re.match(r"^-?\d+(\.\d+)?$", rt) { rv = rt; }
        elif rt in m2e { rv = str(m2e[rt]) + "." + str(rt); }
        # RHS naming a CARRY compares against the carry's VALUE, not the quoted
        # name (caught live: `input_tokens_estimate > context_window` lowered to
        # `> "context_window"` — int>str TypeError killed all 9 claude-api cells)
        elif carries and (re.split(r"[.\[]", rt)[0] in list(carries)) { rv = "self." + str(rt); }
        else { rv = _q(rt); }
        return f"{neg}{left} {op} {rv}";
    }
    mb: any = re.match(r"(not\s+)?(" + GUARD_PATH + r")$", s);
    if mb {
        neg = "not " if mb.group(1) else "";
        return neg + "self." + str(mb.group(2));
    }
    return "True";
}

# A LOOP's declared cap, under any of the names the readers accept (the same list
# the agent-framework lowerings use), or 0 when it declares none.
def _loop_cap(n: any) -> int {
    if not isinstance(n, dict) { return 0; }
    for k in ["cap", "max_iterations", "max_iters", "max_attempts", "bound", "limit"] {
        v = n.get(k);
        if (v is None) and isinstance(n.get("loop"), dict) { v = n["loop"].get(k); }
        try {
            if (v is not None) and (int(v) > 0) { return int(v); }
        } except Exception { }
    }
    return 0;
}

# Where a LOOP goes when its cap is reached: its first out-edge that is not a back
# edge. A back edge closes a cycle, found by DFS from the entry in program order, the
# same definition the agent-framework lowerings use, so every backend advances to the
# same instruction. Returns the target's archetype name, or "" when there is none.
def _loop_advance(nid: any, out_edges: any, edges: any, nodes: any, nidx: any) -> str {
    ids: list[str] = [str(x.get("id")) for x in _list(nodes) if isinstance(x, dict) and x.get("id")];
    if not ids { return ""; }
    outs: dict[str, list[str]] = {};
    for e in _list(edges) {
        if not isinstance(e, dict) { continue; }
        f = str(e.get("from") or "");
        t = str(e.get("to") or "");
        if (f in ids) and (t in ids) and (str(e.get("modality") or "").lower() != "forbidden") {
            outs.setdefault(f, []).append(t);
        }
    }
    back: list[str] = [];
    color: dict[str, int] = {};
    stack: list[any] = [[ids[0], 0]];
    color[ids[0]] = 1;
    while stack {
        top: any = stack[-1];
        u = str(top[0]);
        succ: list[str] = outs.get(u, []);
        if int(top[1]) >= len(succ) {
            color[u] = 2;
            stack.pop();
            continue;
        }
        v = succ[int(top[1])];
        top[1] = int(top[1]) + 1;
        if color.get(v) == 1 { back.append(u + "->" + v); }
        elif v not in color {
            color[v] = 1;
            stack.append([v, 0]);
        }
    }
    for e2 in _list(out_edges) {
        t2 = str(e2.get("to") or "");
        if ((str(nid) + "->" + t2) not in back) and nidx.get(e2.get("to")) {
            return str(nidx.get(e2.get("to"))[0]);
        }
    }
    return "";
}

# Emit OSP control flow for a node from its out-edges + guards. Guarded edges ->
# if/elif conditional visits; a total else advances to a forward default; unguarded
# self-loops are never followed unconditionally (would be an infinite loop).
def _emit_flow(out_edges: any, nid: any, nidx: any, m2e: any, carries: any = None, types: any = None) -> list[any] {
    lines: list = [];
    guarded: list[any] = [];
    fwd_all: list = [];
    fwd_default = "";
    first_fwd = "";
    sentinels = GUARD_SENTINELS;
    for e in out_edges {
        ti = nidx.get(e.get("to"));
        if not ti { continue; }
        tgt = str(ti[0]);
        g = str(e.get("guard") or "");
        real = g if (g.strip().lower() not in sentinels) else "";
        if real { guarded.append([real, tgt]); }
        if str(e.get("to")) != str(nid) {
            if not first_fwd { first_fwd = tgt; }
            if (not real) and (not fwd_default) { fwd_default = tgt; }
            if (not real) and (tgt not in fwd_all) { fwd_all.append(tgt); }
        }
    }
    deflt = fwd_default if fwd_default else first_fwd;
    if guarded {
        i = 0;
        for gp in guarded {
            gpp: any = gp;
            kw = "if" if i == 0 else "elif";
            lines.append(f"        {kw} {_guard_expr(gpp[0], m2e, carries, types)} {{ visit [-->][?:{gpp[1]}]; }}");
            i += 1;
        }
        if deflt { lines.append(f"        else {{ visit [-->][?:{deflt}]; }}"); }
        else { lines.append("        else { disengage; }"); }
    } elif len(fwd_all) > 1 {
        # FAN-OUT: several unguarded forward edges (a SPAWN's parallel checks). Visit
        # EVERY one — taking only the first left the siblings unreachable, so the
        # carries they produce kept their defaults and any downstream gate reading
        # them could never pass. The visit queue is breadth-first, so all of these
        # run before the node they converge on.
        for t in fwd_all { lines.append(f"        visit [-->][?:{t}];"); }
    } elif deflt {
        # no guards: advance to the forward target (avoids following any self-loop)
        lines.append(f"        visit [-->][?:{deflt}];");
    } else {
        lines.append("        visit [-->];");
    }
    return lines;
}

# Error escape hatch: run the authored script, and on failure hand the error back
# to the model (repair_script, by llm) to fix THAT step, retry (bounded), then
# resume. Returns the walker lines that replace a bare `_exec_script(...)` call.
def _exec_repair_lines(tgt: any, aarg: str, tt: str) -> list[any] {
    asn = "";
    if tgt and ((tt == "str") or (tt == "any")) { asn = "self." + _safe(str(tgt)) + " = str(_r[\"path\"]); "; }
    return [
        "        _att = 0; _ok = False;",
        "        while (_att <= 2) and (not _ok) {",
        "            _r = _exec_script_try(self.script" + aarg + ");",
        "            if _r[\"ok\"] { " + asn + "_ok = True; }",
        "            elif _att < 2 { self.script = str(_strip_fences(repair_script(self.script, str(_r[\"error\"])))); }",
        "            _att += 1;",
        "        }"
    ];
}

def _emit_walker(ir: any) -> list[any] {
    wlk = _dict(ir.get("walker"));
    fm = _dict(ir.get("_frontmatter"));
    name = wlk.get("name") or (_camel(fm.get("name", "agent")) + "Agent");
    carries = _dict(wlk.get("carries"));
    types = ir.get("types");
    nidx = _node_index(ir);
    edges = _list(ir.get("edges"));

    code_owned = _code_written_carries(ir);
    member_to_enum: dict[str, any] = {};
    for kv in _items(types) {
        td = kv[1];
        if isinstance(td, dict) and td.get("kind") == "enum" {
            for mem in _list(td.get("members")) { member_to_enum[mem] = kv[0]; }
        }
    }

    out: list[any] = [f"walker {name} {{"];
    # Only `task` is provided by the harness (run(task, model, skill)); it is the
    # one no-default field and must come first (Jac E2004). EVERY other carry —
    # even role:input ones — gets a default so `Agent(task=task)` constructs.
    out.append("    has task: str;");
    for kv2 in _items(carries) {
        if kv2[0] == "task" { continue; }
        c2 = kv2[1];
        jt2 = _jac_type(c2.get("type"), types);
        out.append(f"    has {_safe(kv2[0])}: {jt2[0]} = {jt2[1]};");
    }
    # Auto-declare route fields named in guards but not carried (IR gaps, e.g.
    # gh-issues routes on `mode` which it never lists as a carry). Keeps it
    # compiling; the field defaults to None so an undefined route falls through.
    ckeys = list(carries);
    gflds: list = [];
    for e0 in edges {
        g0 = e0.get("guard");
        if not g0 { continue; }
        gm: any = re.match(r"\s*(\w+)\s*(?:in|==)\s", str(g0));
        if not gm {
            # bare-word (or negated bare-word) guards route on a flag carry the IR
            # forgot to declare: `guard: accepted` -> self.accepted
            gm = re.match(r"^\s*(?:not\s+)?([A-Za-z_]\w*)\s*$", str(g0));
            if gm and (str(gm.group(1)).strip().lower() in GUARD_SENTINELS) { gm = None; }
        }
        if gm {
            gf = _safe(gm.group(1));
            if (gf not in ckeys) and (gf not in gflds) and (gf != "task") { gflds.append(gf); }
        }
    }
    for gf2 in gflds {
        out.append(f"    has {gf2}: any = None;");
        ckeys.append(gf2);
    }
    # `report` is a jac keyword (it is in RESERVED above, and a `report` statement
    # is real syntax), so the field name needs the backtick escape. Every other
    # `has` here goes through _safe(), which renames a reserved carry to `name_`;
    # this one is hardcoded and so escaped in place instead — renaming it would
    # move `agent.report`, the artifact's whole output surface. A leading backtick
    # only, never a closing one. References stay bare: after a dot no escape is
    # needed, so `self.report` and `agent.report` are unchanged.
    #
    # jac accepted the bare name through 0.36 and began rejecting it in 0.37
    # (error[E0013]), which broke EVERY emitted artifact at once — the corpus
    # compiled clean on the pinned toolchain and not at all on the next one. The
    # escape is valid on 0.34.5, 0.36.1 and 0.37.10 alike, so this is safe to
    # carry now rather than at migration time.
    out.append("    has `report: str = \"\";");
    out.append("");

    route_field = "op";
    for kv3 in _items(carries) {
        c3 = kv3[1];
        base = str(c3.get("type", "")).split("[")[0].strip();
        if (base in types) and types[base].get("kind") == "enum" { route_field = str(kv3[0]); break; }
    }

    # DAG JOINS: a node with several MANDATORY in-edges (no route alternative among
    # them, no loop through it) executes ONCE, on its LAST arrival. jac's visit queue
    # reaches it once per incoming path, and every early visit ran the node on inputs
    # the other branch had not produced yet, then re-visited everything downstream —
    # citation-management (42 nodes, 48 edges) made 122 visits and every report came
    # out empty. A TERMINAL join likewise disengaged on its FIRST arrival, dropping
    # the still-queued branch. 28 of 209 SkillsBench artifacts carry such joins.
    _ntype_of: dict[str, any] = {};
    for _jn in _list(ir.get("nodes")) {
        if isinstance(_jn, dict) { _ntype_of[str(_jn.get("id"))] = str(_jn.get("type") or "").upper(); }
    }
    _succ: dict[str, any] = {};
    for _je in edges {
        if not isinstance(_je, dict) { continue; }
        _succ.setdefault(str(_je.get("from")), []).append(str(_je.get("to")));
    }
    # Guard CONTEXT of every node: the guard labels on each path from the entry.
    # A join whose in-edges come from ALTERNATIVE branches (both arms of a ROUTE
    # merging at the TERMINAL) must NOT wait for every in-edge: only the arm that
    # ran ever arrives (caught live: citation-management's validation arm reached
    # `done` once, the gate wanted 4, the tool reported "INCOMPLETE ... no
    # deliverable" over a written report). The expected arrival count is therefore
    # emitted as a RUNTIME expression: one term per in-edge, `1` when the source
    # is unconditional, `(1 if <its guards> else 0)` when it lives under a route.
    _entry_id: str = "";
    for _jn0 in _list(ir.get("nodes")) {
        if isinstance(_jn0, dict) { _entry_id = str(_jn0.get("id")); break; }
    }
    _elabel: dict[tuple[str, str], str] = {};        # (from, to) -> guard label, "" when unconditional
    _route_conds: dict[str, any] = {};   # route id -> guard labels of its guarded out-edges
    for _je2 in edges {
        if not isinstance(_je2, dict) { continue; }
        _g2 = _je2.get("guard") if (_je2.get("guard") is not None) else _je2.get("when");
        _gl = str(_g2 or "").strip();
        _fr = str(_je2.get("from"));
        _to = str(_je2.get("to"));
        if _gl and (_gl.lower() not in GUARD_SENTINELS) {
            _elabel[(_fr, _to)] = _gl;
            if _ntype_of.get(_fr, "") == "BRANCH" {
                # A BRANCH takes the FIRST guard that holds (§4.4.1), so its i-th edge
                # is taken only when its guard holds and no earlier one does. Labelling
                # the edge with the bare guard counted an arrival for EVERY guard that
                # held: with overlapping guards (`n >= 10`, then `word == 'blue'`) the
                # merge after the branch waited for arrivals that could not come, never
                # ran, and the run ended INCOMPLETE.
                _route_conds.setdefault(_fr, []).append(_gl);
                _elabel[(_fr, _to)] = "__nth__:" + str(len(_route_conds[_fr]) - 1) + ":" + _fr;
            }
        } elif _ntype_of.get(_fr, "") == "BRANCH" {
            _elabel[(_fr, _to)] = "__default__:" + _fr;
        } else { _elabel[(_fr, _to)] = ""; }
    }
    _ctx: dict[str, any] = {};   # node -> distinct guard-label sets seen on paths from the entry
    _stk: list[any] = [[_entry_id, []]];
    _walked = 0;
    while _stk {
        _cur = _stk.pop();
        _cx = str(_cur[0]);
        _cg = sorted(set(_cur[1]));
        _seenl = _ctx.setdefault(_cx, []);
        if _cg in _seenl { continue; }
        _seenl.append(_cg);
        _walked += 1;
        if _walked > 20000 { break; }
        for _nx in _succ.get(_cx, []) {
            _lab = str(_elabel.get((_cx, str(_nx)), ""));
            _stk.append([str(_nx), list(_cg) + ([_lab] if _lab else [])]);
        }
    }
    join_indeg: dict[str, any] = {};   # join id -> arrival-count EXPRESSION (a literal when static)
    for _jn2 in _list(ir.get("nodes")) {
        if not isinstance(_jn2, dict) { continue; }
        _jid = str(_jn2.get("id"));
        _ins = [_e for _e in edges if isinstance(_e, dict) and str(_e.get("to")) == _jid];
        if len(_ins) < 2 { continue; }
        _ok = True;
        _terms: list[any] = [];   # per reachable in-edge: the guard labels its arrival depends on
        for _ie in _ins {
            _fr2 = str(_ie.get("from"));
            _lab2 = str(_elabel.get((_fr2, _jid), ""));
            _mod = str(_ie.get("modality") or "mandatory");
            if _fr2 == _jid { _ok = False; break; }
            if (_mod != "mandatory") and (not _lab2) { _ok = False; break; }   # optional and unconditioned: unknowable
            _sets = _ctx.get(_fr2);
            if not _sets { continue; }   # unreachable from the entry: never arrives
            # every distinct route to the predecessor, not only the labels they share:
            # a predecessor two routes reach (an OR-merge itself) arrives when EITHER
            # holds. Their intersection is often empty, and an empty context read as
            # "always arrives" made a later merge wait for an arrival that never came
            # (an ESCALATE whose timeout and refusal both lead to `hold`, ais-spec §4.6).
            _terms.append([[sorted(set(_st)) for _st in _sets], _lab2]);   # [routes, the in-edge's own guard]
        }
        if (not _ok) or (len(_terms) < 2) { continue; }
        # no cycle through the join: it must not be reachable from itself
        _seen: list[any] = [];
        _stack: list[any] = list(_succ.get(_jid, []));
        _cyc = False;
        while _stack {
            _x = _stack.pop();
            if _x == _jid { _cyc = True; break; }
            if _x in _seen { continue; }
            _seen.append(_x);
            for _y in _succ.get(_x, []) { _stack.append(_y); }
        }
        if _cyc { continue; }
        _parts: list = [];
        _dyn = False;
        for _t2 in _terms {
            _conds: list = [];
            _alts: list = [];
            _always = False;
            _routes: list[any] = _list(_t2[0]);
            if len(_routes) > 8 {
                # past a handful of routes the disjunction grows with every branch on
                # the way (2^n through a chain of two-way branches): keep the labels all
                # routes share, as before
                _shared: any = set(_list(_routes[0]));
                for _r9 in _routes[1:] { _shared = _shared & set(_list(_r9)); }
                _routes = [sorted(_shared)];
            }
            for _route in _routes {
                _rc: list = [];
                for _lab3 in _list(_route) {
                    # an upstream guard that does not translate is treated as unconditional
                    # (the pre-context behaviour: the static count never looked upstream)
                    _c = _join_cond(str(_lab3), _route_conds, member_to_enum, carries, types);
                    if _c { _rc.append("(" + _c + ")"); }
                }
                if not _rc { _always = True; break; }
                _alts.append("(" + _j(" and ", _rc) + ")");
            }
            _alts = list(dict.fromkeys(_alts));
            if (not _always) and _alts {
                _conds.append(_alts[0] if len(_alts) == 1 else "(" + _j(" or ", _alts) + ")");
            }
            _own = str(_t2[1]);
            if _own {
                _c2 = _join_cond(_own, _route_conds, member_to_enum, carries, types);
                if _c2 { _conds.append("(" + _c2 + ")"); }
                elif not _own.startswith("__default__:") { _ok = False; break; }   # an in-edge guard we cannot express: no gate (as before)
            }
            if _conds { _parts.append("(1 if (" + _j(" and ", _conds) + ") else 0)"); _dyn = True; }
            else { _parts.append("1"); }
        }
        if not _ok { continue; }
        if not _dyn { join_indeg[_jid] = str(len(_parts)); continue; }
        join_indeg[_jid] = "max(1, " + _j(" + ", _parts) + ")";
    }

    spawn_sibs: list[any] = [];   # [[sibling_walker_name, worker_slot_name], …] emitted after the main walker
    for n in _list(ir.get("nodes")) {
        if not isinstance(n, dict) { continue; }
        nid = n["id"];
        arch = _arch(nid, types);
        ntype = n.get("type");
        writes = _list(n.get("writes"));
        reads = _list(n.get("reads"));
        out_edges = [e for e in edges if e.get("from") == nid];
        out.append(f"    can n_{_safe(nid)} with {arch} entry {{");
        if str(nid) in join_indeg {
            # early arrivals leave without running the body or visiting onward
            out.append(f"        if not _join_arrive({_q(str(nid))}, {join_indeg[str(nid)]}) {{ return; }}");
        }
        out.append(f"        _progress({_q(nid)});");   # live: mark current node

        if ntype == "RETURN" {
            out.append(f"        self.report = {_terminal_report(name, ir, carries, types)};");
            out.append("        disengage;");
            out.append("    }");
            out.append("");
            continue;
        }

        body: list[any] = [];
        can_dispatch = ("args" in ckeys) and (route_field in ckeys);
        if (ntype == "DELEGATE") and (str(n.get("from_legacy") or "") == "CALL") {
            # A DELEGATE lifted from a legacy CALL: the sub-agent slot over the
            # caller's carries, then — when the module authors a program — exec the
            # produced script into the target's artifact carry, as CALL always did.
            tgtc = writes[0] if writes else None;
            slot = _slot_name(nid, carries);
            ccreads = [r for r in reads if r in ckeys][:SLOT_ARITY_CAP];
            if (not ccreads) and ("task" in ckeys) { ccreads = ["task"]; }
            callc = f"{slot}({_slot_args(ccreads, carries, types)})";
            if "script" in ckeys {
                body.append(f"        self.script = str(_strip_fences({callc}));");
                ttc = str(_jac_type(carries[tgtc].get("type"), types)[0]) if (tgtc and (tgtc in ckeys)) else "str";
                for fl in _exec_repair_lines(tgtc, "", ttc) { body.append(fl); }
            } else {
                body.append(_slot_assign(tgtc, callc, carries, types, code_owned));
            }
        } elif ntype in GEN_TYPES {
            # MUST match the cap in _emit_slots: that one fixes the slot's declared
            # arity, this one the call site. Let them drift and the emitted program
            # calls an 8-param slot with 6 arguments.
            creads = [r for r in reads if r in ckeys][:SLOT_ARITY_CAP];
            call_args = _slot_args(creads, carries, types);
            call = f"{_slot_name(nid, carries)}({call_args})";
            tgt = writes[0] if writes else None;
            mw = _multi_writes(n, carries, types);
            if mw {
                body.append(_llm_trace_in(_slot_name(nid, carries), creads));
                body.append(f"        _rw = {call};");
                body.append("        _tui_llm_out(str(_rw));");
                for _w in mw {
                    _wt = str(_jac_type(carries[_w].get("type"), types)[0]);
                    if (str(_w) in list(code_owned)) and (_wt != "str") { continue; }
                    _fx = f"_field(_rw, {_q(str(_w))})";
                    if _wt == "str" { _fx = f"_strip_fences({_fx})"; }
                    # same cleanup the single-write list slot gets: phantom
                    # elements dropped, record objs/JSON strings back to dicts
                    if _wt.startswith("list") {
                        _fx = f"_record_items(_clean_strlist(_as_list_carry({_fx})))";
                        if (_wt == "list[any]") and _record_fields_for(n, str(_w), carries, types) {
                            _fx = f"_record_dicts({_fx}, {_q(_arch(nid, types) + 'Item')})";
                        }
                    }
                    body.append(_assign_carry(str(_w), _fx, carries, types));
                }
            } elif tgt and (tgt in ckeys) {
                tt = _jac_type(carries[tgt].get("type"), types)[0];
                val = call;
                # EVERY model slot that produces text can wrap it in a markdown
                # fence, not just the raw ones. xlsx's `fix_errors` is a MUTATE
                # returning the corrected build script; unfenced only for GENERATE,
                # its ```python line 1 was written to _sigil_build_model_fixed.py
                # and executed, so 16 of 18 calls came back "REBUILD FAILED:
                # invalid syntax (<unknown>, line 1)" and the cell scored 0/8.
                # _strip_fences only fires when the WHOLE output is one fenced
                # block, so a document containing fenced examples is untouched.
                if tt == "str" { val = f"str(_strip_fences({call}))"; }
                # A list-returning slot is where byLLM's JSON leakage shows up as a
                # phantom element ("" or '"},{"'), which every downstream count check
                # then reads as a real item. Strip contentless entries at the source.
                # list()-wrapped: the helper's ::py:: return is Unknown, which a
                # TYPED list carry (G4-unified) rejects at jac check.
                # …and a record the model handed back as a JSON-object STRING is
                # turned back into the dict its consumers .get() from (_record_items).
                if str(tt).startswith("list") {
                    val = f"_record_items(_clean_strlist(_as_list_carry({call})))";
                    _ri = _single_record_item(n, carries, types);
                    if _ri { val = f"_record_dicts({val}, {_q(_ri)})"; }
                    val = f"list({val})";
                }
                # Bracket the model's turn so a run shows which slot ran, what it
                # read, and what it produced — the same visibility tools now get.
                body.append(_llm_trace_in(_slot_name(nid, carries), creads));
                # a GEN slot's TEXT must never clobber a code-produced OBJECT
                # carry (caught live: xlsx's SELECT enforce_template_matching
                # overwrote the openpyxl Workbook with prose — every save died)
                if (str(tgt) in list(code_owned)) and (str(tt) != "str") {
                    body.append(f"        {call};  # advisory only: '{tgt}' is code-produced — model text must not clobber the object");
                    body.append("        _tui_llm_out(\"(advisory)\");");
                } else {
                    # EDIT MODE (see _edit_source): ask for the changed spans only,
                    # apply them in code, and fall back to the whole-text slot when
                    # any block fails to apply — the revision is never partial.
                    _esrc2 = _edit_source(n, carries, types, creads) if tt == "str" else "";
                    if _esrc2 {
                        # SIZE GATE (see EDIT_MODE_MIN_CHARS): edits only when the
                        # document is big enough for them to be cheaper than a rewrite
                        _es = _safe(_esrc2);
                        body.append(f"        if len(str(self.{_es})) >= {EDIT_MODE_MIN_CHARS} {{");
                        body.append(f"            _ed = str({_slot_name(nid, carries)}_edits({call_args}));");
                        body.append(f"            _ap = str(_apply_edits(str(self.{_es}), _ed));");
                        body.append(f"            if _ap {{ self.{_safe(tgt)} = _ap; }} else {{ self.{_safe(tgt)} = {val}; }}");
                        body.append(f"        }} else {{ self.{_safe(tgt)} = {val}; }}");
                    } else {
                        body.append(f"        self.{_safe(tgt)} = {val};");
                    }
                    if tt == "str" {
                        # an EMPTY text answer is retried once without thinking: glm-5.2 under
                        # reasoning_effort=low returned "" for a whole solver script (exam-block:
                        # empty model file -> "no JSON payload"); think=False returned it
                        body.append(f"        if not str(self.{_safe(tgt)}).strip() {{ _nothink_push(); self.{_safe(tgt)} = {val}; _nothink_pop(); }}");
                    }
                    body.append(f"        _tui_llm_out(self.{_safe(tgt)});");
                    # MULTI-WRITE GEN slot: the IR may declare a model node that produces
                    # SEVERAL carries (`writes: [selected_cluster, target_file]`), but only
                    # writes[0] was ever assigned — every later carry kept its default
                    # forever. Live consequence: migrate_residue's `target_file` stayed ""
                    # and the apply_edits write it feeds became a silent no-op on an empty
                    # path, so the agent "completed" a burn-down having edited nothing.
                    # Resolve the rest from the slot's own return exactly as _assign_writes
                    # does for a tool dispatch; _unwrap is total, so a carry that cannot be
                    # recovered from the returned shape simply keeps its default.
                    xi = 1;
                    for xw in writes[1:] {
                        if (str(xw) not in ckeys) or (str(xw) in list(code_owned)) { continue; }
                        body.append(_assign_carry(str(xw), f"_unwrap(self.{_safe(tgt)}, {_q(str(xw))}, {xi}, False)", carries, types));
                        xi += 1;
                    }
                }
                # author+execute fold: a GENERATE (or DELEGATE) that writes a `script` carry needs
                # the authored code RUN so the deliverable is produced.
                if (ntype in ["GENERATE", "DELEGATE"]) and (tgt == "script") {
                    # Does the node own a run_*/exec autonomy tool?
                    au_fold = _dict(n.get("autonomy"));
                    runtool = "";
                    for tt in _list(au_fold.get("tools")) {
                        tl = str(tt).lower();
                        if ("run" in tl) or ("exec" in tl) { runtool = _toolfn_prefix(str(tt)); }
                    }
                    if runtool {
                        # Tool-owning author: byLLM lets the model EITHER return the
                        # script as the slot value OR drive the run-tool with it (it
                        # often does the former and calls the tool with empty args).
                        # Feed the slot's authored script through the node's own
                        # run-tool and capture its RESULT into the node's data carry
                        # (e.g. frames), so the downstream assemble/emit nodes can
                        # thread it into the deliverable — faithful node separation.
                        datacarry = "";
                        for w3 in writes {
                            if (str(w3) != "script") and (w3 in ckeys) and (not datacarry) {
                                dt = _jac_type(carries[w3].get("type"), types)[0];
                                if str(dt).startswith("list") { datacarry = str(w3); }
                            }
                        }
                        if datacarry {
                            # The run-tool's return is the by-llm loop's feedback (a
                            # status string), and the model's final message often
                            # isn't the script. Prefer the data the tool STASHED
                            # during the loop; fall back to re-deriving from the
                            # final authored script.
                            body.append(f"        self.{_safe(datacarry)} = list(_unstash({_q(datacarry)}) or _exec_var(self.script, {_q(datacarry)}));");
                        } else {
                            body.append(f"        {runtool}(self.script);");
                        }
                    } else {
                        # No run-tool: run the script directly (e.g. xlsx author_create).
                        aarg = ", self.args" if ("args" in ckeys) else "";
                        artW = "";
                        for w2 in writes {
                            if (w2 != "script") and (w2 in ckeys) and (not artW) { artW = str(w2); }
                        }
                        if artW {
                            w2t = str(_jac_type(carries[artW].get("type"), types)[0]);
                            for fl in _exec_repair_lines(artW, aarg, w2t) { body.append(fl); }
                        }
                    }
                }
            } else {
                body.append(f"        {call};");
            }
        } elif ntype == "ESCALATE" {
            # ESCALATE (ais-spec §4.6): ask a person through the runtime's channel. The
            # status is always written; the answer only when the reply is an allowed one.
            ansE = str(writes[0]) if writes else "";
            stE = str(escalate_status_carry(nid));
            atE = str(carries[ansE].get("type") or "str") if (ansE and (ansE in ckeys)) else "str";
            optE = "None";
            if (atE in types) and isinstance(types[atE], dict) and (types[atE].get("kind") == "enum") {
                optE = "[" + _j(", ", [_q(str(m)) for m in _list(types[atE].get("members"))]) + "]";
            } elif atE.strip().lower() == "bool" { optE = "[\"yes\", \"no\"]"; }
            opsE = _j(", ", [("[" + _q(str(r)) + ", self." + _safe(str(r)) + "]") for r in reads if (r in ckeys) and (str(r) != "task")]);
            toE = "None";
            if n.get("timeout") is not None {
                try { toE = str(float(str(n.get("timeout")))); } except Exception { toE = "None"; }
            }
            body.append(f"        _esc = _sigil_escalate({_q(str(nid))}, {_q(str(n.get('doc') or ''))}, [{opsE}], {optE}, {toE}, {_q(atE)});");
            if stE in ckeys { body.append(_assign_carry(stE, "_field(_esc, \"status\")", carries, types)); }
            if ansE and (ansE in ckeys) {
                body.append("        if str(_field(_esc, \"status\")) == \"answered\" {");
                body.append("    " + _assign_carry(ansE, "_field(_esc, \"answer\")", carries, types));
                body.append("        }");
            }
        } elif ntype == "BRANCH" {
            # A code ROUTE usually DECIDES before it branches: its tool folds the
            # carries it reads into the verdict its guards test (six check_*_ok
            # flags -> all_checks_passed). Emitting only the branch left that carry
            # at its `False` default forever, so the guard could never go true and
            # the route looped through its repair edge until the step budget blew.
            stR = _node_tool(ir, nid, n);
            if stR and writes {
                exprR = _toolfn_prefix(str(stR[0])) + "(" + _bind_args(stR[1], reads, carries, types) + ")";
                for alR in _assign_writes(writes, exprR, carries, types) { body.append(alR); }
            }
            branches: list[any] = [];
            default_target = "";
            for e in out_edges {
                tinfo = nidx.get(e.get("to"));
                if not tinfo { continue; }
                tgt2 = tinfo[0];
                g = e.get("guard");
                if g and (str(g).strip().lower() not in GUARD_SENTINELS) {
                    branches.append([_guard_to_cond(g, member_to_enum, carries, types), tgt2]);
                } else { default_target = str(tgt2); }
            }
            for (i, br) in enumerate(branches) {
                brc: any = br;
                kw = "if" if i == 0 else "elif";
                body.append(f"        {kw} {brc[0]} {{ visit [-->][?:{brc[1]}]; }}");
            }
            if default_target {
                if branches { body.append(f"        else {{ visit [-->][?:{default_target}]; }}"); }
                else { body.append(f"        visit [-->][?:{default_target}];"); }
            } elif len(list(branches)) > 1 {
                # a MULTI-branch route whose discriminator matched none of its
                # guards is a real dead-end -> the walk used to END SILENTLY with
                # ok=True (caught live: xlsx's tool_choice slot answered outside
                # the guard set, 8/9 cells no-opped). Abort loudly, naming the node.
                genR = str(n.get("_generated") or "");
                baseR = genR[len("recover:"):] if genR.startswith("recover:") else "";
                if baseR and (str(nid) == baseR + "__check") {
                    # a recovery region's check (ais-spec §10.6): no success, no attempt
                    # left, no escalation left that could say retry
                    errR = "";
                    for nR in _list(ir.get("nodes")) {
                        if isinstance(nR, dict) and (str(nR.get("id")) == baseR) { errR = str(nR.get("outcome_error") or ""); }
                    }
                    detR = (" + \": \" + str(self." + _safe(errR) + ")[:300]") if (errR and (errR in ckeys)) else "";
                    body.append(f"        else {{ raise RuntimeError(\"unrecovered failure: '{baseR}' failed and its recovery is exhausted\"{detR}); }}");
                } else {
                    body.append(f"        else {{ raise RuntimeError(\"route dead-end at {nid}: no guard matched — discriminator value outside the route's guard set\"); }}");
                }
            } elif branches {
                # a SINGLE guarded edge that is MANDATORY: the guard is a
                # precondition on a transition that must happen anyway (caught
                # live: canvas-design's `begin_aspects == true` on a mandatory
                # edge, where begin_aspects is never produced). Raising here
                # killed the whole aspect sequence; take the edge instead.
                only_target = str(branches[0][1]);
                body.append(f"        else {{ visit [-->][?:{only_target}]; }}");
            }
            if (not branches) and (not default_target) { body.append("        visit [-->];"); }
        } elif ntype == "OBSERVE" {
            tgt3 = writes[0] if writes else None;
            st3 = _node_tool(ir, nid, n);
            if st3 {
                expr3 = _toolfn_prefix(str(st3[0])) + "(" + _bind_args(st3[1], reads, carries, types) + ")";
                for al3 in _assign_writes(writes, expr3, carries, types) { body.append(al3); }
            } elif can_dispatch and tgt3 and (tgt3 in ckeys) {
                body.append(f"        self.{_safe(tgt3)} = _run_sense(self.{route_field}.name, self.args);");
            } else {
                body.append(f"        # OBSERVE {nid} (no recognized tool dispatch)");
            }
        } elif ntype == "ACT" {
            tgt5 = writes[0] if writes else "artifact";
            # a writes-less ACT's write TARGET HINT names its deliverable for
            # the _outname extension match. The generic "artifact" told _outname
            # nothing — every export of a multi-file skill landed on the task's
            # FIRST filename (caught live: the HTML artifact wrote philosophy.md,
            # then the philosophy write clobbered it). Derive the hint from the
            # node's primary read carry (html_artifact -> ext hint html -> the
            # task's sketch.html). Hint only — tgt5 keeps gating typing/dispatch.
            wt5 = str(tgt5);
            if (not writes) and (wt5 == "artifact") {
                for rc0 in reads {
                    if (rc0 in ckeys) and (wt5 == "artifact") { wt5 = str(rc0); }
                }
            }
            # ::py:: dispatcher returns are Unknown: assign only to str (str-wrapped)
            # or `any` carries; for a typed obj/list carry, run the tool but leave the
            # carry at its default (a mechanical transpile can't type the py return).
            tt5 = "str";
            if tgt5 in ckeys { tt5 = str(_jac_type(carries[tgt5].get("type"), types)[0]); }
            canA = (tt5 == "str") or (tt5 == "any");
            wl = "str(" if (tt5 == "str") else "";
            wr = ")" if (tt5 == "str") else "";
            expr = "";
            exprlines: list[any] = [];
            if ("script" in reads) and ("script" in ckeys) and (tgt5 in ckeys) {
                # run the authored script with the error escape hatch (repair + retry)
                aarg = ", self.args" if ("args" in ckeys) else "";
                exprlines = _exec_repair_lines(tgt5, aarg, tt5);
            } elif ("data" in reads) and ("data" in ckeys) and ("args" in ckeys) and (tgt5 in ckeys) {
                expr = "_emit(self.data, self.args)";
            } elif can_dispatch and (tgt5 in ckeys) and (str(n.get("owner_declared") or "") != "model") {
                # (an ACT authored model-owned reached its bound tool directly, and
                # still does now that the reader re-owns it to code)
                expr = "_run_act(self." + route_field + ".name, self.args)";
            }
            # Standard node-level dispatch: a tool bound to this node (its `tool:` or
            # a tool whose `serves` lists it) -> call it with carry-threaded args
            # (frames, builder, spec.width, …), realizing the IR's node separation.
            stA = _node_tool(ir, nid, n);
            tool_exprA = False;
            if (not expr) and stA {
                expr = _toolfn_prefix(str(stA[0])) + "(" + _bind_args(stA[1], reads, carries, types, wt5) + ")";
                tool_exprA = True;
            }
            # ACT with no tool but a str content carry it reads -> write it to a
            # deterministic run-dir file (app-controlled path). Applies regardless
            # of surface annotation: an ACT holding authored content must never
            # lower to a comment-only no-op (standard gap #1) — the superpowers
            # sweep showed deliverables dying in carries exactly here.
            if (not expr) {
                # the caller's destination (an output-named input this node reads) wins,
                # the task-mined filename stays the fallback - same rule as _bind_args
                _dest5 = "";
                for rd5 in reads {
                    if (rd5 in ckeys) and _is_input_carry(str(rd5), carries) and _out_path_name(str(rd5)) and (str(wt5) not in _INTERMEDIATES) { _dest5 = "self." + _safe(str(rd5)); break; }
                }
                for rc in reads {
                    if (rc in ckeys) and (rc != "artifact") and (not expr) and (str(rc) != str(_dest5)[5:]) {
                        if str(_jac_type(carries[rc].get("type"), types)[0]) == "str" {
                            _on5 = "_outname(self.task, " + _q(_safe(str(rc)) + ".out") + ")";
                            if _dest5 { _on5 = "(" + _dest5 + " or " + _on5 + ")"; }
                            expr = f"_write_artifact(str(self.{_safe(str(rc))}), {_on5})";
                        }
                    }
                }
            }
            if exprlines { for el in exprlines { body.append(el); } }
            elif expr and tool_exprA { for alA in _assign_writes(writes, expr, carries, types) { body.append(alA); } }
            elif expr { body.append(_assign_carry(tgt5, expr, carries, types)); }
            else { body.append(f"        # ACT {nid} (no recognized tool dispatch)"); }
        } elif ntype == "CALL" {
            # CALL invokes another named procedure (paper Table 3): a tool of this
            # module is called directly; any other name is a separately compiled
            # skill, run through the host's skill registry. Either way the result
            # is a value the program can branch on, never an exception.
            proc = str(n.get("procedure") or "").strip();
            tgtP = writes[0] if writes else None;
            stP = _node_tool(ir, proc, {"tool": proc}) if proc else [];
            if stP {
                exprP = _toolfn_prefix(str(stP[0])) + "(" + _bind_args(stP[1], reads, carries, types) + ")";
                for alP in _assign_writes(writes, exprP, carries, types) { body.append(alP); }
            } elif proc {
                argP = "self.task";
                for rP in reads {
                    if (rP in ckeys) and (argP == "self.task") { argP = "str(self." + _safe(str(rP)) + ")"; }
                }
                exprP2 = f"_call_skill({_q(proc)}, {argP})";
                if tgtP and (tgtP in ckeys) { body.append(_assign_carry(tgtP, exprP2, carries, types)); }
                else { body.append(f"        {exprP2};"); }
            } else {
                body.append(f"        # CALL {nid} (no procedure named)");
            }
        } elif ntype == "LOOP" {
            # bounded revise/retry: author/produce, then advance (the back-edge guard
            # is lowered with the edges in Stage D). Emit the productive call.
            stL = _node_tool(ir, nid, n);
            if stL {
                expr = _toolfn_prefix(str(stL[0])) + "(" + _bind_args(stL[1], reads, carries, types) + ")";
                for alL in _assign_writes(writes, expr, carries, types) { body.append(alL); }
            } else {
                body.append(f"        # LOOP {nid}");
            }
        } elif ntype == "PARALLEL" {
            # Fork one sibling walker per sub-task, run them CONCURRENTLY via Jac's
            # flow/wait over `root spawn` (the sigil_subagents mechanism), then join
            # and aggregate their results into the write carry. Real parallelism for
            # I/O-bound worker cognition; N workers finish in ~1x wall-clock, not Nx.
            sib_name = str(name) + _camel(nid) + "Sib";   # name is already CamelCase
            worker = _spawn_worker(nid);
            spawn_sibs.append([sib_name, worker]);
            conc = _dict(n.get("concurrency"));
            iso = str(conc.get("isolation") or "shared_read");
            # Fan-out source: a list-typed read carry (data-parallel) > a literal
            # concurrency.spawn list (fixed branches) > the task itself (degenerate).
            list_src = "";
            for r in reads {
                if (r in ckeys) and str(carries[r].get("type") or "").strip().startswith("list") { list_src = str(r); break; }
            }
            if list_src {
                tasks_expr = f"[str(_x) for _x in self.{_safe(list_src)}]";
            } elif isinstance(conc.get("spawn"), list) and conc.get("spawn") {
                tasks_expr = "[" + _j(", ", [_q(str(s)) for s in _list(conc.get("spawn"))]) + "]";
            } else {
                tasks_expr = "[self.task]";
            }
            body.append(f"        # PARALLEL {nid}: fan out workers concurrently (isolation: {iso}; siblings write-isolated by idx, worktree isolation deferred to host runtime)");
            body.append(f"        _tasks = {tasks_expr};");
            body.append(f"        _futs = [flow (root spawn {sib_name}(task=_t, idx=_i)) for (_i, _t) in enumerate(_tasks)];");
            body.append("        _sibs = [wait _f for _f in _futs];");
            agg = str(writes[0]) if writes else "";
            if agg and (agg in ckeys) {
                if str(_jac_type(carries[agg].get("type"), types)[0]) == "str" {
                    body.append(f"        self.{_safe(agg)} = \"\\n\\n\".join([str(_s.result) for _s in _sibs]);");
                } else {
                    body.append(_assign_carry(agg, "[_s.result for _s in _sibs]", carries, types));
                }
            } else {
                body.append("        _spawn_results = [_s.result for _s in _sibs];");
            }
        } elif ntype == "COMPUTE" {
            stC = _node_tool(ir, nid, n);
            if stC {
                # a CODE node served by an ACT-surface tool is a WRITE: its path
                # param must resolve write-side (_outname), not read-side. The
                # untagged call bound `path` via _inname, which by design skips
                # save-claimed filenames — save_workbook got path="" and every
                # xlsx cell died at .save (caught live). The write-target hint
                # comes from writes[0], else the primary read carry.
                surfC = str(stC[2]) if len(list(stC)) > 2 else "";
                wtC = "";
                if surfC.startswith("ACT") {
                    wtC = str(writes[0]) if writes else "";
                    if not wtC {
                        for rcC in reads {
                            if (rcC in ckeys) and (not wtC) { wtC = str(rcC); }
                        }
                    }
                }
                expr = _toolfn_prefix(str(stC[0])) + "(" + _bind_args(stC[1], reads, carries, types, wtC) + ")";
                for alC in _assign_writes(writes, expr, carries, types) { body.append(alC); }
            } elif n.get("body") {
                tgtC = writes[0] if writes else None;
                inb = textwrap.dedent(str(n.get("body"))).strip();
                # inline single-expression CODE bodies (e.g. a dict lookup) as an assign
                if tgtC and ("\n" not in inb) and inb.startswith("self.") {
                    body.append("        " + inb + ";");
                } else {
                    body.append(f"        # COMPUTE {nid} (inline body not lowerable)");
                }
            } else {
                body.append(f"        # COMPUTE {nid}");
            }
        }

        # a `recover:` region's instruction (ais-spec §10.6): its attempt reports its
        # outcome into two carries instead of raising, and the region's check routes on it
        okO = str(n.get("outcome") or "");
        errO = str(n.get("outcome_error") or "");
        if okO and (okO in ckeys) and body {
            wrapO: list[any] = ["        try {"];
            for blO in body { wrapO.append("    " + str(blO).replace("\n", "\n    ")); }
            wrapO.append(f"            self.{_safe(okO)} = True;");
            if errO and (errO in ckeys) { wrapO.append(f"            self.{_safe(errO)} = \"\";"); }
            wrapO.append("        } except Exception as _rec_e {");
            wrapO.append(f"            self.{_safe(okO)} = False;");
            if errO and (errO in ckeys) {
                wrapO.append(f"            self.{_safe(errO)} = type(_rec_e).__name__ + \": \" + str(_rec_e)[:300];");
            }
            wrapO.append("        }");
            body = wrapO;
        }
        has_flow = False;
        for b in body {
            if ("visit" in b) or ("disengage" in b) { has_flow = True; }
        }
        # EXTRACTOR GUARD (pairs with EXTRACTOR VALUES at spawn): when the caller
        # supplied every value this task-only extraction step produces, skip the
        # model call. Only a flow-free body is wrapped, so the walk continues
        # exactly as authored whether or not the step ran.
        _xg = _extractor_writes(n, carries, types) if ntype in GEN_TYPES else [];
        if _xg and body and (not has_flow) {
            _xcond = " and ".join(["str(self." + _safe(str(_w2)) + ").strip()" for _w2 in _xg]);
            _gbody: list[any] = ["        if not (" + _xcond + ") {"];
            for _bl in body { _gbody.append("    " + str(_bl).replace("\n", "\n    ")); }
            _gbody.append("        }");
            body = _gbody;
        }
        # Nodes that didn't emit their own flow (everything but ROUTE/TERMINAL) get
        # guard-aware OSP flow: guarded edges -> conditional visits, total else, and
        # no unconditional self-loop.
        if not has_flow {
            flow_lines: list[any] = _emit_flow(out_edges, nid, nidx, member_to_enum, carries, types);
            # A LOOP's cap (ais-spec §4.4.2): "control advances when the verdict passes
            # or the cap is reached". Without this the back edge was taken for as long
            # as the verdict failed, so a model that never repaired its answer spun the
            # walker to the step budget (256 visits, each a model call) and the run
            # ABORTED where the program said to stop after `cap` tries and go on.
            lcap = _loop_cap(n) if str(ntype or "").upper() == "LOOP" else 0;
            ladv = _loop_advance(nid, out_edges, edges, ir.get("nodes"), nidx) if lcap else "";
            if lcap and ladv and (len(list(out_edges)) > 1) {
                body.append(f"        if _sigil_loop_tick({_q(str(nid))}) >= {lcap} {{ visit [-->][?:{ladv}]; }}");
                body.append("        else {");
                for fl in flow_lines { body.append("    " + str(fl).replace("\n", "\n    ")); }
                body.append("        }");
            } else {
                for fl in flow_lines { body.append(fl); }
            }
        }
        for b2 in body { out.append(b2); }
        out.append("    }");
        out.append("");
    }
    out.append("}");
    # Sibling walkers for every SPAWN node: a focused worker spawned on `root`,
    # runs its worker slot over one sub-task, exposes `result`/`ok` to the join.
    for sp in spawn_sibs {
        spp: any = sp;
        out.append("");
        out.append(f"walker {spp[0]} {{");
        out.append("    has task: str;");
        out.append("    has idx: int = 0;");
        out.append("    has result: str = \"\";");
        out.append("    has ok: bool = True;");
        out.append("    can run with Root entry {");
        out.append("        try {");
        out.append(f"            self.result = str({spp[1]}(self.task));");
        out.append("        } except Exception as _e {");
        out.append("            self.result = \"spawn worker error: \" + str(_e)[:200];");
        out.append("            self.ok = False;");
        out.append("        }");
        out.append("    }");
        out.append("}");
    }
    return [_j("\n", out), name];
}

def _emit_nodes(ir: any) -> str {
    types = ir.get("types");
    out: list = [];
    for n in _list(ir.get("nodes")) {
        if isinstance(n, dict) and n.get("id") { out.append(f"node {_arch(n['id'], types)} {{}}"); }
    }
    return _j("\n", out);
}

# An input the caller did not pass, read out of the task. Emitted once, ahead
# of run(), into any module whose entry reads a raw-`str` input besides `task`.
# The model returns the value as the task states it (the topic in "find posts
# about agentic AI", or the content a note-taking skill should save); nothing
# back, or SIGIL_INPUT_EXTRACT=0, leaves the old answer: the task text itself.
glob INPUT_FROM_TASK: str = "def _input_from_task(name: str, about: str, task: str) -> str by llm(max_tokens=600);\n"
    + "sem _input_from_task = \"A program was run with only a natural-language task, and the named input was not passed separately. Return the value the task gives for that input, as the task states it: for a topic, query, name or setting, just that phrase; for content the program should process, that content. Return an empty string when the task gives no value for it. Return only the value, with no explanation.\";\n"
    + "def _input_or_task(name: str, task: str) -> str {\n"
    + "    if not _sigil_on(\"INPUT_EXTRACT\") { return task; }\n"
    + "    about = str(_EJ_PARAM_DOCS.get(name, \"\") or name);\n"
    + "    got = \"\";\n"
    + "    try { got = str(_input_from_task(name, about, task) or \"\").strip(); } except Exception as e { got = \"\"; }\n"
    + "    return got if got else task;\n"
    + "}";

def _emit_run(ir: any, walker_name: any, env: bool = False) -> str {
    types = ir.get("types");
    edges = _list(ir.get("edges"));
    nodes = _list(ir.get("nodes"));
    # _run_reset() FIRST: under `--mcp` the program is one long-lived process and
    # run() is called once per tools/call; every run-scoped runtime global (step
    # budget, input/dest/written path registries, task text, join arrivals) must
    # start over here, BEFORE the input registry below records this call's paths.
    out: list[any] = ["def run(task: str, model: Model, skill: str, params: dict[str, any] = {}) -> str {", "    _run_reset();", "    llm = model;", ""];
    if env {
        # environment binding (SkillRT AOT pass 2): probe the manifest BEFORE
        # the walker runs — a missing dep fails loud here, not mid-graph
        out.append("    _env_preflight();");
        out.append("");
    }
    var: dict[str, any] = {};
    for n in nodes {
        nid = n.get("id");
        if not nid { continue; }
        v = "n_" + _safe(nid);
        var[nid] = v;
        out.append(f"    {v} = {_arch(nid, types)}();");
    }
    out.append("");
    first = nodes[0]["id"] if nodes else "";
    if first { out.append(f"    root ++> {var[first]};"); }
    for e in edges {
        ef = e.get("from");
        et = e.get("to");
        if (ef in var) and (et in var) { out.append(f"    {var[ef]} ++> {var[et]};"); }
    }
    out.append("");
    if first {
        # `task` is not always the only input the IR declares. A carry marked
        # `role: input` that no node produces can ONLY come from the invocation —
        # if we bind just `task`, that field keeps its "" default and the first
        # node reading it dies on empty input. (Same class as #85: the lowering
        # dropping IR data on the way to the walker.) Bind every such string
        # input to the task text, which is what the invocation actually carries.
        wcar = (ir.get("walker") or {}).get("carries");
        # Entry-node reads gate the task-text fallback below: the invocation text is
        # what the ENTRY node grounds from, so only an input the entry node consumes
        # may inherit it. A later node's input (a reviewer decision, an audience) is
        # runtime-supplied — binding the task there clobbered `reviewer_decision`
        # with the task string, so a task phrased "approve …" would have silently
        # satisfied the human-review gate (observed live, synthesize_requirement).
        _ir_nodes = _list(ir.get("nodes"));
        _entry_reads: list[any] = [str(r) for r in _list((_ir_nodes[0] if _ir_nodes else {}).get("reads"))];
        extra_in: list = [];
        _from_task = False;
        pkeys: list = [];
        # …and what each one MEANS. The MCP schema described every input as
        # "Exact value for input 'x'", so the model matched on the name alone and
        # fed `network_path` the maths write-up while network.json sat beside it
        # (energy-ac, 32 calls, 0/24). The carry's own doc is the description.
        pdocs: dict[str, any] = {};
        # how many caller inputs name a FILE — decides whether a prose-extracted
        # filename is an unambiguous fallback or a coin flip between two of them
        _n_path_inputs: int = 0;
        for _kv0 in _items(wcar) {
            _k0 = str(_kv0[0]);
            _m0 = _kv0[1];
            if (_k0 == "task") or (not isinstance(_m0, dict)) { continue; }
            if str(_m0.get("role")) != "input" { continue; }
            if _m0.get("produced_by") { continue; }
            if _pathish_carry(_k0) { _n_path_inputs += 1; }
        }
        for kv in _items(wcar) {
            k = str(kv[0]);
            meta = kv[1];
            if (k == "task") or (not isinstance(meta, dict)) { continue; }
            if str(meta.get("role")) != "input" { continue; }
            if meta.get("produced_by") { continue; }
            # A non-`str` role:input used to be dropped here entirely -- it never
            # reached _EJ_PARAM_KEYS nor the spawn kwargs, so it kept its type
            # default and the walker ran on [] / {} / 0. Empty-input checks then
            # pass vacuously, so the artifact reports success having done nothing.
            # The MCP inputSchema types every key as a string, so bind by decoding.
            _jt = str(_jac_type(meta.get("type"), types)[0]);
            _jd = str(_jac_type(meta.get("type"), types)[1]);
            if (_jt == "any") or (_jt not in ["str", "int", "float", "bool", "dict", "list"] and not _jt.startswith("list[")) { continue; }
            # _safe the carry name: an autofix-minted lane can be path-shaped
            # (e.g. './canvas-fonts'), and the `has` decl is already _safe'd — the
            # spawn kwarg MUST match it or the module is a syntax error (caught
            # live: canvas-design's minted font-dir carry broke its whole compile).
            # Direct args (#argparse): a caller-supplied `--<carry>=<value>` binds
            # the input verbatim; the task text remains the fallback. This removes
            # the lossy NL round-trip for callers that already hold the values.
            sk = _safe(k);
            pkeys.append(sk);
            _pd = str(meta.get("doc") or "").strip();
            if _pd { pdocs[sk] = _pd[:240]; }
            # The task-text fallback (#85) is ONLY for the raw-`str` input the entry
            # node reads — the subject of the invocation. A `path`-typed input is
            # never the task prose (it lowered `target_dir` = the whole sentence,
            # observed live, migrate_residue), and a non-entry input is not either.
            # …and for an input that names a FILE, the fallback is the filename the
            # task mentions, never the sentence itself. The type is the author's
            # word and a lift that types `data_file` as `str` still means a path:
            # handing it the whole prompt made the artifact call open() on it —
            # "[Errno 36] File name too long" before the first slot (caught live:
            # offer-letter-generator/docx). `_inname` extracts the filename, but
            # only when there is exactly ONE such input to extract for: with two
            # (a template AND its data) it would hand both the same file, turning
            # "no input" into "wrong input", which the graph cannot tell from
            # success. Two locations must be named by the caller — which is what
            # the flags and the MCP schema are for.
            if (str(meta.get("type") or "").strip() == "str") and (k in _entry_reads)
               and (not _pathish_carry(k)) {
                # absent -> the task-named file whose extension matches the param
                # (draft_bib <- test.bib), else the input's value as the task
                # states it (_input_or_task), else the task text. The task text
                # alone was right for a content input and wrong for a parameter:
                # hackernews_topic_log searched Algolia for the whole sentence
                # "Find recent Hacker News posts about the topic: agentic AI ..."
                # (0 hits; "agentic AI" alone has 73), so every run found nothing
                # and appended nothing, as designed.
                extra_in.append(str(sk) + "=str(_text_or_file(params.get('" + str(sk) + "', (_task_file_for('" + str(sk) + "', task) or _input_or_task('" + str(sk) + "', task)))))");
                _from_task = True;
            } elif _pathish_carry(k) and (_jt == "str") and (_n_path_inputs == 1) {
                extra_in.append(f"{sk}=str(params.get('{sk}', _inname(task)))");
            } elif (_jt == "str") and (not _pathish_carry(k)) and (not is_path_param(str(k))) {
                # a CONTENT input (anything not path-shaped: draft_bib, codebook_text,
                # csv_data) handed a PATH reads the file — callers do that as often
                # as they paste text (citation-check: draft_bib="/root/test.bib" ->
                # the parser saw one line of path and found 0 entries)
                extra_in.append(f"{sk}=str(_text_or_file(params.get('{sk}', '')))");
            } elif _jt == "str" {
                extra_in.append(f"{sk}=str(params.get('{sk}', ''))");
            } else {
                # typed carry: decode the string param, falling back to the same
                # default the `has` declaration uses
                # _as_param is untyped python; cast to the DECLARED jac type or the
                # assignment to the walker carry is <Unknown> -> error[E1053]
                _cast = "bool";
                if _jt == "int" { _cast = "int"; }
                elif _jt == "float" { _cast = "float"; }
                elif (_jt == "dict") or _jt.startswith("dict[") { _cast = "dict"; }
                elif _jt == "list" or _jt.startswith("list[") { _cast = "list"; }
                # float(<Unknown>) is the one cast jac's checker rejects
                # (E1053: the SupportsFloat union); route it through str()
                # exactly as the float carry-assignment arm does
                _wrap = f"_as_param(params.get('{sk}', ''), {_jd})";
                if _cast == "float" { _wrap = f"str({_wrap})"; }
                extra_in.append(f"{sk}={_cast}({_wrap})");
            }
        }
        # EXTRACTOR VALUES (see _extractor_writes). Each plain value a
        # task-only EXTRACT/SELECT step produces becomes an OPTIONAL flag, so
        # a caller that already holds it (a city, a route) passes it instead of
        # paying a model round-trip to re-read it out of its own sentence. The
        # step is skipped (guard at emission) only when EVERY value it produces
        # was supplied. Unsupplied binds "" — never the task text — so the
        # extraction runs exactly as authored and nothing is fabricated.
        for _xn in _ir_nodes {
            _xw = _extractor_writes(_xn, wcar, types);
            if not _xw { continue; }
            for _w in _xw {
                _sw = _safe(_w);
                if _sw in pkeys { continue; }
                pkeys.append(_sw);
                _wm = wcar.get(_w) if isinstance(wcar, dict) else None;
                _wd = str((_wm.get("doc") if isinstance(_wm, dict) else "") or "").strip();
                pdocs[_sw] = ((_wd + " - " if _wd else "") + "OPTIONAL: pass the value itself when you already know it. If every value step '" + str(_xn.get("id")) + "' extracts (" + ", ".join(_xw) + ") is supplied, that model call is skipped; otherwise it is read from the task.")[:240];
                extra_in.append(f"{_sw}=str(params.get('{_sw}', ''))");
            }
        }
        # SEED FILES for model-extracted collections. A model slot that reads
        # only `task` and writes a list/dict carry (station_ids, tickers, ...)
        # sees exactly what the caller typed into the task string. When the task
        # points at a FILE ("stations are in /root/data/x.txt") the caller has no
        # input to hand that file over, so the extractor invents or truncates —
        # observed live: flood-risk-analysis, usgs-data-download advertised
        # ['output_path'] only and never saw michigan_stations.txt. Mint an
        # OPTIONAL `<carry>_path` input per such carry; when the caller supplies
        # it, the file's text rides into the task the extractor reads.
        _seed_pairs: list[any] = [];
        for kv in _items(wcar) {
            k = str(kv[0]);
            meta = kv[1];
            if (k == "task") or (not isinstance(meta, dict)) { continue; }
            _pb = meta.get("produced_by");
            if not _pb { continue; }
            _ty = str(meta.get("type") or "");
            _pn = None;
            for _nd in _ir_nodes { if str(_nd.get("id")) == str(_pb) { _pn = _nd; } }
            if not isinstance(_pn, dict) { continue; }
            if [str(r) for r in _list(_pn.get("reads"))] != ["task"] { continue; }
            # a model slot extracting a collection, OR a code parser (regex over the
            # task) producing a spec/ids/list carry — usgs-data-download's parse_task
            # scraped station ids from the task string while they lived in
            # /root/data/michigan_stations.txt (flood-risk-analysis: download_ok=False)
            _is_coll = (_ty == "list") or (_ty == "dict") or _ty.startswith("list[") or _ty.startswith("dict[");
            _kl = str(k).lower();
            _is_spec = (_ty == "str") and (_kl.endswith("_spec") or _kl.endswith("_ids") or _kl.endswith("_list") or _kl.endswith("_request") or _kl.endswith("_params"));
            # a str carry a MODEL drafts from the task whose name carries a document
            # extension (draft_bib, source_csv, spec_md): when the task names such a
            # file, the "draft" must be that file — citation-check's validator never
            # opened /root/test.bib; it validated entries the model made up from the prose
            _doc_ext = ["bib", "csv", "json", "md", "txt", "html", "yaml", "yml", "xml", "py", "tex", "rst", "tsv"];
            _is_doc = (_ty == "str") and any([(_tk in _doc_ext) for _tk in re.split(r"[^a-z0-9]+", _kl) if _tk]);
            if str(_pn.get("owner", "")) == "code" {
                if not (_is_coll or _is_spec) { continue; }
            } elif not (_is_coll or _is_doc) { continue; }
            sp = _safe(k) + "_path";
            if sp in pkeys { continue; }
            pkeys.append(sp);
            pdocs[sp] = ("OPTIONAL file to READ when the task points at a file for '" + k + "' instead of listing the values inline; its contents are handed to the extractor together with the task. Pass the exact path the task names.")[:240];
            _seed_pairs.append([k, sp]);
        }
        # Record every INPUT path this run was handed (caller params + the
        # task-named input) so no write target can ever resolve onto one of them.
        # BEFORE the seeds: the registry scrapes the RAW task, and the seed default
        # below (_task_input_file) is defined as "the one registered input the task names".
        # An input that NAMES a destination is not a file the run was given to read.
        # The binder already treats `out_path` and `report_out_path` as where a write
        # goes (_out_path_name); this list only knew `output*` and `dest*`, so the
        # built-in write_file was handed `out_path`, found it registered as an input,
        # and wrote `<path>.out` instead of the file the caller asked for.
        _path_keys = [str(_pk) for _pk in pkeys if is_path_param(str(_pk)) and not str(_pk).startswith("output") and not str(_pk).startswith("dest") and not _out_path_name(str(_pk))];
        if _path_keys {
            out.append(f"    for _ipk in {_path_keys} {{ _note_input_path(params.get(_ipk, '')); }}");
        }
        out.append("    _note_input_path(_inname(task));");
        out.append("    _note_task_files(task, params.get('output_path', ''));");
        if _seed_pairs {
            out.append("    # seed files: splice each supplied <carry>_path file into the task text;");
            out.append("    # default = the file the carry name points at, else the ONE input document the task names");
            out.append("    _seed_txt: str = \"\";");
            for _spair in _seed_pairs {
                # py-block returns are <Unknown> to jac's checker: wrap in str()
                # or `str + Unknown` is E1055 and the assignment is E1001
                out.append("    _sv_" + str(_spair[1]) + ": str = str(_seed_file_text(params.get('" + str(_spair[1]) + "', '') or _task_file_path_for('" + str(_spair[0]) + "', task)) or _seed_file_text(_task_input_file(task, params.get('output_path', '')), 8000));");
                out.append(f"    if _sv_{_spair[1]} {{ _seed_txt = str(_seed_txt + \"\\n\\n[{_spair[0]} - contents of \" + str(params.get('{_spair[1]}', '') or _task_file_path_for('{_spair[0]}', task) or _task_input_file(task, params.get('output_path', ''))) + \"]\\n\" + _sv_{_spair[1]}); }}");
            }
            out.append("    if _seed_txt { task = str(task) + _seed_txt; }");
        }
        # deliverable-format contract (after the input registry, so a .json the
        # task only READS does not trigger it; names no file, so the scrapes hold)
        out.append("    task = str(_note_task_text(_format_contract(task)));");
        out.append("    _join_reset();");
        sargs = _j(", ", ["task=task"] + extra_in);
        if _from_task { out.insert(0, INPUT_FROM_TASK); }
        out.insert(0, f"glob _EJ_PARAM_KEYS: list[any] = {pkeys};");
        out.insert(1, f"glob _EJ_PARAM_DOCS: dict[str, any] = {pdocs};");
        # what this program IMPLEMENTS, for the tool contract: the LIFT's own
        # description of the compiled agent plus its step ids. A skill that covers
        # several procedures (pdf: extract/merge/split/forms) compiles to ONE; the
        # SKILL.md blurb ("comprehensive PDF toolkit") then over-claims and the caller
        # sends an extraction request to a form filler (flink-query 2/3).
        _fm = ir.get("_frontmatter") if isinstance(ir.get("_frontmatter"), dict) else {};
        _purpose = " ".join(str(ir.get("description") or _fm.get("description") or "").split())[:400];
        _steps = [str(_sn.get("id")) for _sn in _list(ir.get("nodes")) if isinstance(_sn, dict) and str(_sn.get("type") or "").upper() not in ("BRANCH", "RETURN") and str(_sn.get("id") or "") not in ("done", "end", "terminal")][:24];
        out.insert(2, f"glob _EJ_PURPOSE: str = {_q(_purpose)};");
        out.insert(3, f"glob _EJ_STEPS: list[any] = {_steps};");
        out.append(f"    agent = {var[first]} spawn {walker_name}({sargs});");
        out.append("    if not agent.report {");
        out.append("        # loud, not silent: an empty report means the walker stopped at a");
        out.append("        # dead-end/escape-hatch node without reaching RETURN (see the");
        out.append("        # AGIR_PROGRESS trace for the exact node).");
        out.append("        return \"INCOMPLETE: traversal ended without reaching RETURN — no deliverable was produced\";");
        out.append("    }");
        out.append("    return agent.report;");
    } else {
        out.append("    return \"\";");
    }
    out.append("}");
    return _j("\n", out);
}

# ---------------------------------------------------------------------------
# top-level
# ---------------------------------------------------------------------------
# A repair node (MUTATE) rewrites a carry that another node already produced.
# LIFT tends to wire it to read only the REJECTED attempt plus the gate's boolean
# verdicts — which makes it repair blind: told THAT the column count is wrong but
# never what the input was, it cannot know the answer, and a small model fills the
# gap by inventing (`extra_column`, `placeholder_column`). The gate then rejects
# that too and the route loops until the step budget blows.
#
# Give the repair the same inputs the ORIGINAL producer had. Only carries are
# added, never anything the repair itself writes, so this cannot introduce a
# self-referential read.
def _widen_repair_reads(ir: any) -> None {
    nodes = _list(ir.get("nodes"));
    ck = list(_dict(_dict(ir.get("walker")).get("carries")));
    for n in nodes {
        if str(n.get("type")) != "MUTATE" { continue; }
        writes = [str(w) for w in _list(n.get("writes"))];
        if not writes { continue; }
        reads: list[any] = [str(r) for r in _list(n.get("reads"))];
        extra: list = [];
        for p in nodes {
            if str(p.get("id")) == str(n.get("id")) { continue; }
            pw = [str(w) for w in _list(p.get("writes"))];
            shared = False;
            for w in writes {
                if w in pw { shared = True; }
            }
            if not shared { continue; }
            for r in _list(p.get("reads")) {
                rr = str(r);
                if (rr in ck) and (rr not in reads) and (rr not in extra) and (rr not in writes) {
                    extra.append(rr);
                }
            }
        }
        # FRONT, not back: slot params are capped, so the ground truth the repair
        # is derived from must not be the thing that falls off the end.
        if extra { n["reads"] = extra + reads; }
    }
}

def _alias_when_guards(ir: any) -> None {
    # LIFT writes an edge condition as `when:` at least as often as `guard:`
    # (6 of the 8 conditional edges across 202 SkillsBench IRs). Every reader
    # here — _emit_flow, G-REACH, the autofixes — keys on `guard`, so a `when`
    # edge lowered as UNCONDITIONAL: the pdf skill's route_fillability visited
    # only its last target and every fillable form went down the flat-form
    # branch (0 of 155 fields filled, court-form-filling). One name, one key.
    for e in _list(ir.get("edges")) {
        if isinstance(e, dict) and (not e.get("guard")) and e.get("when") {
            e["guard"] = e.get("when");
        }
    }
}

def _transpile(ir_text: str, name: str, model_name: str = "") -> str {
    ir = _load_ir(ir_text);
    # ESCALATE's status carry and every `recover:` region are defined by rewriting into
    # ordinary instructions (agir_expand.py, ais-spec §4.6, §10.6); every backend lowers
    # the same expanded document
    agir_expand(ir);
    # `types` and `tools` are optional sections, and most programs declare no types.
    # Every emitter below indexes them, so an AG-IR that simply left `types:` out died
    # here with "TypeError: 'NoneType' object is not iterable" and the gate reported a
    # transpile failure for a well-formed document. Absent means empty.
    for _sec in ["types", "tools", "knowledge"] {
        if not isinstance(ir.get(_sec), (dict, list)) { ir[_sec] = {}; }
    }
    _alias_when_guards(ir);
    _normalize_builtins(ir);            # builtin sig/body onto the shared IR, before node binding
    _widen_repair_reads(ir);
    fm = _dict(ir.get("_frontmatter"));
    _FALLBACKS.clear();                 # embodiment-ladder fallbacks for THIS transpile
    _INTERMEDIATES.clear();             # scratch carries for THIS transpile
    for _ic in _intermediate_carries(ir) { _INTERMEDIATES.append(_ic); }
    tools_block = _emit_tools(ir);
    wk = _emit_walker(ir);
    walker_block = wk[0];
    walker_name = wk[1];

    parts: list[any] = [];
    sk = fm.get("name", name);
    shape = ir.get("shape", "?");
    parts.append(f"\"\"\"OSP agent — transpiled from agent.ir by agir-playground/transpiler.jac.\n\nSkill: {sk}\nShape: {shape}\nMechanical lowering of the IR as written (not the hand-tuned production agent).\n\"\"\"");
    parts.append("import from jaclang.byllm.lib { Model }");
    parts.append(tools_block);
    envs = preflight_src(extract_manifest(ir));
    if envs { parts.append("# ===== ENVIRONMENT (binding manifest + preflight; SkillRT AOT pass 2) =====\n" + envs); }
    if exec_subprocess_tools(ir.get("tools")) {
        parts.append("# ===== IN-PROCESS PYTHON (a spawned interpreter cannot see .jac/pydeps) =====\n"
                     + runpy_src());
    }
    kn = _emit_knowledge(ir);
    if kn { parts.append("# ===== KNOWLEDGE (static globs) =====\n" + kn); }
    mn = model_name if model_name else "gpt-4o-mini";
    parts.append(f"glob llm: Model = Model(model_name=\"{mn}\");");
    ty = _emit_types(ir);
    if ty { parts.append("# ===== TYPES =====\n" + ty); }
    tw = _emit_tool_wrappers(ir);
    if tw { parts.append("# ===== AUTONOMY TOOL WRAPPERS (typed + sem for byLLM) =====\n" + tw); }
    sl = _emit_slots(ir);
    if sl { parts.append("# ===== COGNITIVE SLOTS (SELECT / EXTRACT / MUTATE / GENERATE / DELEGATE) =====\n" + sl); }
    if _FALLBACKS {
        # Rung-3 authoring slot for un-embodied tools (see _scoped_author_run). Scoped:
        # it receives only the tool's job + inputs, and returns a runnable script.
        gs: list[any] = ["# ===== EMBODIMENT FALLBACK (scoped author for un-embodied tools) ====="];
        gs.append("def _gen_scoped(context: str) -> str by llm();");
        gs.append("sem _gen_scoped = \"You are given ONE specific sub-task and its inputs. Author a COMPLETE, self-contained Python script that performs exactly that sub-task and writes its output file(s) to the current working directory. Ground the script strictly in the described job; do not add unrelated steps. Return ONLY the script — no prose, no explanation, no markdown fences.\";");
        parts.append(_j("\n", gs));
    }
    parts.append("# ===== NODES =====\n" + _emit_nodes(ir));
    parts.append("# ===== WALKER =====\n" + walker_block);
    parts.append("# ===== ENTRYPOINT =====\n" + _emit_run(ir, walker_name, env=bool(envs)));
    return _j("\n\n", parts) + "\n";
}

def transpile_ir(ir_text: str, name: str, model_name: str = "") -> str {
    # The emitters write `::py::` blocks; embed_py_blocks turns them into the form
    # jac >= 0.40 accepts (see pyembed.jac). Last, so every emitter is covered.
    return embed_py_blocks(_transpile(ir_text, name, model_name));
}

# Detect an agent's INPUT SHAPE beyond the task text: does it expect an image
# and/or an input file? Signals: image/file-loading tools (load_image, read_*),
# and OpArgs/spec fields (image_path, input, inputs, file, source). Returns a list
# of {kind: 'image'|'file', label, hint} the studio renders as capture widgets.
def ir_input_shape(ir_text: str) -> list[any] {
    try { ir = _load_ir(ir_text); } except Exception as ex { return []; }
    has_image = False;
    has_file = False;
    img_hint = "";
    file_hint = "";
    for kv in _items(ir.get("tools")) {
        n = str(kv[0]).lower();
        if "image" in n { has_image = True; img_hint = str(kv[0]); }
        elif ("read" in n) or ("load" in n) or ("unpack" in n) or ("extract" in n) {
            has_file = True; file_hint = str(kv[0]);
        }
    }
    for tkv in _items(ir.get("types")) {
        td = tkv[1];
        if not isinstance(td, dict) { continue; }
        for fkv in _items(td.get("fields")) {
            fl = str(fkv[0]).lower();
            if ("image" in fl) and (("path" in fl) or ("file" in fl) or (fl == "image")) { has_image = True; }
            if fl in ["input", "inputs", "file", "source_path", "in_path", "src"] { has_file = True; }
        }
    }
    wk = _dict(ir.get("walker"));
    for ckv in _items(wk.get("carries")) {
        cl = str(ckv[0]).lower();
        if cl in ["uploaded", "image", "img"] { has_image = True; }
    }
    out: list[any] = [];
    if has_image { out.append({"kind": "image", "label": "Image (upload or paste)", "hint": img_hint or "the agent can use an uploaded image"}); }
    if has_file { out.append({"kind": "file", "label": "Input file", "hint": file_hint or "the agent reads an input file"}); }
    return out;
}

# Parse an IR into a plain node/edge graph (for the playground's visualizer).
# Returns {ok, error, name, shape, nodes:[{id,type,owner,doc,surface}], edges:[...]}.
def ir_graph(ir_text: str) -> dict[str, any] {
    try {
        ir = _load_ir(ir_text);
    } except Exception as ex {
        return {"ok": False, "error": str(ex), "name": "", "shape": "", "nodes": [], "edges": []};
    }
    nodes: list[any] = [];
    for n in _list(ir.get("nodes")) {
        if isinstance(n, dict) {
            au = _dict(n.get("autonomy"));
            nodes.append({
                "id": str(n.get("id", "")), "type": str(n.get("type", "")),
                "owner": str(n.get("owner", "")), "doc": str(n.get("doc", "")),
                "surface": str(n.get("surface", "")), "output": str(n.get("output", "")),
                "tool": str(n.get("tool", "")), "autonomy": _aslist(au.get("tools")),
                "reads": _aslist(n.get("reads")), "writes": _aslist(n.get("writes"))
            });
        }
    }
    edges: list[any] = [];
    for e in _list(ir.get("edges")) {
        if isinstance(e, dict) {
            edges.append({
                "from": str(e.get("from", "")), "to": str(e.get("to", "")),
                "modality": str(e.get("modality", "")), "guard": str(e.get("guard", ""))
            });
        }
    }
    # dataflow source: each carried datum + the node(s) that produce it
    carries: list[any] = [];
    wk = _dict(ir.get("walker"));
    for kv in _items(wk.get("carries")) {
        c = kv[1];
        pb = c.get("produced_by") if isinstance(c, dict) else None;
        carries.append({"name": str(kv[0]), "produced_by": _aslist(pb)});
    }
    # context/knowledge source: each static knowledge item + the nodes it sits on
    # + its FULL embodied content (the SKILL.md know-how compiled into the IR).
    knowledge: list[any] = [];
    for kv2 in _items(ir.get("knowledge")) {
        k = kv2[1];
        ro = k.get("resident_on") if isinstance(k, dict) else None;
        kcontent = _render_knowledge(str(kv2[0]), k) if isinstance(k, dict) else "";
        knowledge.append({"name": str(kv2[0]), "resident_on": _aslist(ro), "content": kcontent});
    }
    # tools — the deterministic surface; which node each serves + its signature
    tools: list[any] = [];
    for kv3 in _items(ir.get("tools")) {
        t = kv3[1];
        if isinstance(t, dict) {
            tools.append({
                "name": str(kv3[0]), "surface": str(t.get("surface", "")),
                "serves": _aslist(t.get("serves")), "sig": str(t.get("sig", ""))
            });
        }
    }
    fm = _dict(ir.get("_frontmatter"));
    return {
        "ok": True, "error": "", "name": str(fm.get("name", "")),
        "shape": str(ir.get("shape", "")), "nodes": nodes, "edges": edges,
        "carries": carries, "knowledge": knowledge, "tools": tools
    };
}

def _repo_root() -> str {
    here = os.path.dirname(os.path.abspath(__file__));
    return os.path.dirname(here);
}

def _main() {
    repo = _repo_root();
    out_dir = os.path.join(repo, "agir-playground", "generated");
    os.makedirs(out_dir, exist_ok=True);
    irs = sorted(_glob.glob(os.path.join(repo, "**", "agent*.ir"), recursive=True));
    print(f"found {len(irs)} agent.ir files\n");
    ok = 0;
    for p in irs {
        rel = os.path.relpath(p, repo);
        skill = os.path.basename(os.path.dirname(p));
        base = os.path.basename(p).replace("agent", "").replace(".ir", "").strip(".");
        gen_name = skill + (("_" + base) if base else "");
        try {
            with open(p) as f { src = _transpile(str(f.read()), gen_name); }
            with open(os.path.join(out_dir, gen_name + ".jac"), "w") as f2 { f2.write(src); }
            fb = "" if not _FALLBACKS else f"   [embodiment-fallback: {len(_FALLBACKS)} un-embodied tool(s) -> scoped author: {_j(', ', _FALLBACKS)}]";
            print(f"  [gen]  {rel}  ->  generated/{gen_name}.jac{fb}");
            ok += 1;
        } except Exception as ex {
            print(f"  [FAIL] {rel}: {str(ex)}");
            traceback.print_exc();
        }
    }
    print(f"\ntranspiled {ok}/{len(irs)} (jac check separately to verify compile)");
}

with entry:__main__ {
    _main();
}
