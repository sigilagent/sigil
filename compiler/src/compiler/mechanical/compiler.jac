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
import glob as _glob;
import textwrap;
import traceback;
import yaml;
import from jaclang.comptime { embed }

glob OSP_RUNTIME: str = embed("assets/osp_runtime.py.txt").decode("utf-8");

glob GEN_TYPES: list[any] = ["GENERATE", "SELECT", "EXTRACT", "MUTATE", "DELEGATE"];

glob GUARD_SENTINELS: list[any] = ["", "otherwise", "default", "else", "always", "true", "_"],
     GUARD_PATH: str = r"[A-Za-z_]\w*(?:\.\w+(?:\(\s*(?:'[^']*'|\"[^\"]*\")\s*\))?|\[\s*(?:'[^']*'|\"[^\"]*\"|-?\d+)\s*\])*";

glob SLOT_ARITY_CAP: int = 12;

glob PROSE_BUDGET: int = 2500,
     BUDGET_BY_KIND: dict[str, any] = {
         "bool": 96,
         "int": 96,
         "float": 96,
         "enum": 96,
         "obj": 1500,
         "list": 2000,
     };

def _slot_budget(ret: str, types: any) -> int;

glob PATH_PARAMS: list[any] = [
    "path",
    "out",
    "dest",
    "outfile",
    "filename",
    "file",
    "out_path",
    "output_path",
    "outpath",
    "target",
    "target_path",
    "dest_path",
];

glob _PATH_SUFFIXES: list[any] = [
    "_path",
    "_paths",
    "_file",
    "_files",
    "_dir",
    "_folder",
    "_media",
    "_image",
    "_images",
    "_doc",
    "_workbook",
];

def is_path_param(name: any) -> bool;

glob CONTENT_PARAMS: list[any] = [
    "content",
    "text",
    "data",
    "body",
    "code",
    "source",
    "markdown",
    "html",
    "payload",
];

def _pathish_carry(name: any) -> bool;

glob _FALLBACKS: list[any] = [];

glob _INTERMEDIATES: list[any] = [];

glob RESERVED: list[any] = [
    "True",
    "False",
    "None",
    "and",
    "or",
    "not",
    "in",
    "is",
    "if",
    "else",
    "elif",
    "for",
    "while",
    "def",
    "class",
    "return",
    "import",
    "from",
    "as",
    "walker",
    "node",
    "edge",
    "obj",
    "has",
    "can",
    "with",
    "visit",
    "spawn",
    "report",
    "root",
    "global",
    "nonlocal",
    "lambda",
    "del",
    "try",
    "except",
    "async",
    "await",
    "yield",
    "pass",
    "enum",
    "sem",
    "here",
    "self",
    "visitor",
];

glob BIND: dict[str, any] = {
    "input": "args.inputs[0] if args.inputs else None",
    "inputs": "args.inputs",
    "out": "_clean_path(args.output_spec.path)",
    "out_dir": "_clean_path(args.output_spec.path)",
    "out_prefix": "_clean_path(args.output_spec.path)",
    "layout": "False",
};

def _list(x: any) -> any;

def _dict(x: any) -> any;

def _aslist(x: any) -> list[any];

glob _NAME_KEYS: list[any] = ["name", "id", "key"];

def _items(d: any) -> any;

def _j(sep: str, items: any) -> str;

def _toolfn_prefix(nm: any) -> str;

def _camel(s: any) -> str;

def _safe(s: any) -> str;

def _arch(nid: any, types: any) -> str;

def _slot_name(nid: any, carries: any) -> str;

def _spawn_worker(nid: any) -> str;

def _q(s: any) -> str;

def _block_lit(s: any) -> str;

def _param(nm: any) -> str;

def _parse_sig(sig: any) -> list[any];

def _jac_type(tstr: any, types: any) -> list[any];

def _bind_arg(param: any, arg_fields: any, sense: bool = False) -> str;

def _bind_carry_arg(param: any, carries: any, types: any) -> str;

def _terminal_report(name: any, ir: any, carries: any, types: any) -> str;

def _serving_tool(ir: any, nid: any, surf_prefix: str) -> any;

def _node_tool(ir: any, nid: any, nd: any) -> any;

def _code_written_carries(ir: any) -> list[any];

def _slot_assign(tgt: any, call: str, carries: any, types: any, code_owned: any) -> str;

def _multi_writes(n: any, carries: any, types: any) -> list[any];

def _multi_out_type(nid: any, types: any) -> str;

def _record_fields(text: any) -> list[str];

def _record_fields_for(n: any, w: str, carries: any, types: any) -> list[str];

def _single_record_item(n: any, carries: any, types: any) -> str;

def _emit_record_obj(out: list[any], nid: any, fields: list[str], types: any) -> str;

def _list_inner_declared(tstr: any, types: any) -> str;

def _assign_carry(tgt: any, expr: str, carries: any, types: any) -> str;

def _assign_writes(writes: any, expr: str, carries: any, types: any) -> list[any];

def _llm_trace_in(slot: str, creads: list[any]) -> str;

def _is_input_carry(name: any, carries: any) -> bool;

glob _EDIT_STOP: list[any] = [
    "md",
    "txt",
    "text",
    "data",
    "file",
    "path",
    "dir",
    "out",
    "output",
    "result",
    "results",
    "new",
    "old",
    "updated",
    "edited",
    "migrated",
    "refactored",
    "fixed",
    "revised",
    "draft",
    "final",
    "current",
    "source",
    "src",
    "input",
    "in",
    "the",
    "a",
    "of",
    "to",
];

def _edit_tokens(name: any) -> list[any];

def _edit_source(n: any, carries: any, types: any, creads: list[any]) -> str;

glob EDIT_MODE_MIN_CHARS: int = 6000;

def _edit_mode_sem(src: str) -> str;

def _extractor_writes(n: any, carries: any, types: any) -> list[any];

glob _CODE_CARRY_SUFFIXES: list[any] = ["_code", "_script", "_source", "_src", "_py"];

def _writes_generated_code(nd: any, carries: any) -> bool;

def _intermediate_carries(ir: any) -> list[any];

def _out_path_name(name: any) -> bool;

def _bind_args(params: any, reads: any, carries: any, types: any, write_target: str = "") -> str;

def _shared_helpers -> str;

def _load_ir(text: str) -> any;

def _dispatcher_lines(
    fnname: str, toollist: any, arg_fields: any, sense: bool = False
) -> list[any];

def _py_ok(code: str) -> bool;

glob _SHELL_CLIS: list[any] = [
    "pandoc",
    "soffice",
    "libreoffice",
    "qpdf",
    "pdftoppm",
    "pdfimages",
    "pdftotext",
    "tesseract",
    "pnpm",
    "npm ",
    "npx",
    "create-vite",
    "bash ",
    "sh ",
    "cp ",
    "mv ",
    "tar ",
    "mkdir ",
    "rm ",
    "convert ",
    "gs ",
    "./",
];

def _looks_python(body: str) -> bool;

def _looks_shell(body: str) -> bool;

def _delegating_call(body: str, params: list[any]) -> str;

def _strip_main_guard(body: str) -> str;

def _rewrite_exec_subprocess(body: str) -> str;

def _indent_py(body: str, pad: str) -> list[any];

def _py_parse_error(body: str) -> str;

def unparseable_tools(osp: str) -> list[str];

def _body_lines(body: str, params: list[any]) -> list[any];

def _cmd_prefix(cmd: any) -> list[any];

def _is_live_tool(name: any, surf: any) -> bool;

def _normalize_builtins(ir: any);

def _emit_tools(ir: any) -> str;

def _seal_py_block(src: str) -> str;

def _emit_tool_wrappers(ir: any) -> str;

def _emit_knowledge(ir: any) -> str;

def _emit_types(ir: any) -> str;

def _node_index(ir: any) -> dict[str, any];

def _render_val(v: any) -> str;

def _render_knowledge(name: any, k: any) -> str;

def _slot_seed(ir: any, nid: any) -> str;

def _slot_args(creads: any, carries: any, types: any) -> str;

def _schematizable(t: str) -> str;

def _consumer_hint(ir: any, carry: str) -> str;

def _guard_literals(ir: any, carries: any) -> dict[str, any];

def _is_deliverable_node(ir: any, n: any) -> bool;

def _emit_slots(ir: any) -> str;

def _join_cond(lab: str, route_conds: dict[str, any], m2e: any, carries: any, types: any) -> str;

def _guard_to_cond(guard: any, member_to_enum: any, carries: any = None, types: any = None) -> str;

def _bool_guard(fld: str, rhs: str, op: str, carries: any, types: any) -> str;

def _enum_member_of(carry: str, member: str, carries: any, types: any) -> str;

def _guard_expr(g: any, m2e: any, carries: any = None, types: any = None) -> str;

def _loop_cap(n: any) -> int;

def _loop_advance(nid: any, out_edges: any, edges: any, nodes: any, nidx: any) -> str;

def _emit_flow(
    out_edges: any, nid: any, nidx: any, m2e: any, carries: any = None, types: any = None
) -> list[any];

def _exec_repair_lines(tgt: any, aarg: str, tt: str) -> list[any];

def _emit_walker(ir: any) -> list[any];

def _emit_nodes(ir: any) -> str;

glob INPUT_FROM_TASK: str = "def _input_from_task(name: str, about: str, task: str) -> str by "
    "llm(max_tokens=600);\n"
    + "sem _input_from_task = \"A program was run with only a natural-language task, and the named "
        "input was not passed separately. Return the value the task gives for that input, as the "
        "task states it: for a topic, query, name or setting, just that phrase; for content the "
        "program should process, that content. Return an empty string when the task gives no value "
        "for it. Return only the value, with no explanation.\";\n"
    + "def _input_or_task(name: str, task: str) -> str {\n"
    + "    if not _sigil_on(\"INPUT_EXTRACT\") { return task; }\n"
    + "    about = str(_EJ_PARAM_DOCS.get(name, \"\") or name);\n"
    + "    got = \"\";\n"
    + "    try { got = str(_input_from_task(name, about, task) or \"\").strip(); } except "
        "Exception as e { got = \"\"; }\n"
    + "    return got if got else task;\n"
    + "}";

def _emit_run(ir: any, walker_name: any, env: bool = False) -> str;

def _widen_repair_reads(ir: any);

def _alias_when_guards(ir: any);

def _transpile(ir_text: str, name: str, model_name: str = "") -> str;

def transpile_ir(ir_text: str, name: str, model_name: str = "") -> str;

def ir_input_shape(ir_text: str) -> list[any];

def ir_graph(ir_text: str) -> dict[str, any];

def _repo_root -> str;

def _main;

with entry:__main__ {
    _main();
}
