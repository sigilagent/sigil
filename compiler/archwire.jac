graph layers {
    """The AG-IR itself: its classes, its YAML form, and the expansion every back-end starts from."""
    layer ir { src.sigil_ais | src.sigil_agir_yaml | src.compiler.mechanical.agir_expand; }
    src.compiler.mechanical.toolib;
    """Lowering an AG-IR to Google ADK, the OpenAI Agents SDK and Microsoft Agent Framework."""
    layer frameworks {
        src.compiler.mechanical.agir_lower | src.compiler.mechanical.adk_lower;
        src.compiler.mechanical.maf_lower | src.compiler.mechanical.openai_agents_lower;
        src.compiler.mechanical.targets;
    }
    """Lowering an AG-IR to one Jac program, and writing that program out."""
    layer jac_backend {
        src.compiler.mechanical.compiler | src.compiler.mechanical.envbind;
        src.compiler.mechanical.pyembed;
        src.compiler.mechanical.jacbin | src.compiler.mechanical.eject;
    }
    src.compiler.gate.gates;
    """sigil's commands: check, lower, targets, skill and version."""
    layer cli { src.sigil_entry | src.sigil | src.compiler.check; }
    src.sigil_suite;
}

graph spaces {
    space sigil: cpython { entry src.sigil_entry; }

    app sigil { run sigil; }

    space sigil_suite: cpython { entry src.sigil_suite; }

    app sigil_suite { run sigil_suite; }
}

graph import src {
    compiler.check ++> sigil { check_report, gate_verdict, agir_name, jac_available, all_targets, is_target, lower_jac, jac_module }
    compiler.mechanical.targets ++> sigil { eject_to }
    compiler.mechanical.eject ++> sigil { write_program }
    sigil ++> sigil_entry { main }
    sigil ++> sigil_suite { main, skill_text }
    compiler.check ++> sigil_suite { check_report, gate_report, structure, jac_available }
    compiler.mechanical.compiler ++> sigil_suite { transpile_ir, _guard_expr, _looks_python, _body_lines, _py_ok, _items, _rewrite_exec_subprocess }
    compiler.mechanical.eject ++> sigil_suite { eject_program }
    compiler.gate.gates ++> sigil_suite { _diagnostic }
    compiler.mechanical.pyembed ++> sigil_suite { embed_py_blocks, embedded_py }
    sigil_agir_yaml ++> compiler.check { load_agir }
    sigil_agir_yaml ++> compiler.mechanical.targets { load_agir }
    sigil_agir_yaml ++> compiler.gate.gates { load_agir, dump_agir }
    sigil_ais ++> compiler.gate.gates { canonical_opcode }
    sigil_agir_yaml ++> compiler.mechanical.compiler { load_agir }
    sigil_ais ++> compiler.mechanical.compiler { PSEUDO_TOOLS }
}

graph import src.compiler {
    mechanical.jacbin ++> check { jac_command }
    mechanical.targets ++> check { transpile_to, target_names, is_framework_target }
    mechanical.agir_expand ++> check { expanded as agir_expanded, problems as agir_expand_problems }
    gate.gates ++> check { compile_gate, gate_type_unification, det_overloaded, autofix_carry_types }
    mechanical.compiler ++> check { transpile_ir }
    mechanical.eject ++> check { eject_program }
    mechanical.compiler ++> gate.gates { transpile_ir, _load_ir, unparseable_tools }
    mechanical.jacbin ++> gate.gates { jac_command }
}

graph import src.compiler.mechanical {
    agir_lower ++> targets { lower_to, write_package, register_lowering, RUNTIME_TEXTS, BUILTINS as AGIR_BUILTINS, TARGETS, TARGET_ALIASES }
    adk_lower ++> targets { AdkLowering }
    maf_lower ++> targets { MafLowering }
    openai_agents_lower ++> targets { OpenAIAgentsLowering }
    toolib ++> targets { BUILTINS as TOOLIB_BUILTINS }
    toolib ++> compiler { builtin }
    envbind ++> compiler { extract_manifest, preflight_src, runpy_src, exec_subprocess_tools }
    pyembed ++> compiler { embed_py_blocks }
    pyembed ++> eject { embed_py_blocks }
    agir_expand ++> compiler { expand as agir_expand, status_carry as escalate_status_carry }
}

graph import {
    edge Ir: ir --> frameworks | jac_backend | src.compiler.gate.gates | cli;
    edge Toolib: src.compiler.mechanical.toolib --> frameworks | jac_backend;
    edge Frameworks: frameworks --> cli;
    edge JacBackend: jac_backend --> src.compiler.gate.gates | cli;
    edge Gate: src.compiler.gate.gates --> cli;
    edge Suite: cli --> src.sigil_suite;
    edge JacBackendSuite: jac_backend --> src.sigil_suite;
    src.compiler.mechanical.agir_lower --> src.compiler.mechanical.adk_lower { AgirLowering, BUILTINS, _ident, _pystr, load_toolib_builtins, lower_to, main, parse_agir_file, write_package }
    src.compiler.mechanical.agir_expand --> src.compiler.mechanical.agir_lower { expanded, recover_back_edges, status_carry }
    src.compiler.mechanical.agir_lower --> src.compiler.mechanical.maf_lower { AgirLowering, _pystr, main }
    src.compiler.mechanical.agir_lower --> src.compiler.mechanical.openai_agents_lower { AgirLowering, _pystr, main }
    src.sigil_ais --> src.sigil_agir_yaml { canonicalize_ais }
    src.compiler.mechanical.toolib --> src.compiler.mechanical.agir_lower { BUILTINS }
}
