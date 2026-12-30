"""sigil's test suite, offline: `neojac run sigil_suite` from the repo's root.

The gate and the lowerings are the real ones, and one test proves the whole surface
runs without a model call. neojac's test runner builds a native program and these need
the cpython space, so the suite is a program of that space that runs each test in turn;
arguments keep only the tests whose names contain one of them. The gate type-checks
the Jac target where a jac is installed, as `sigil check` does.
"""

import io;
import os;
import json;
import tempfile;
import contextlib;
import builtins;
import sys;
import traceback;
import yaml;
import socket;

glob LEAN_GOOD: str = '''---
name: greet_user
description: Greet a user by name.
---
agir_version: 0.1
types: {}
walker:
  name: GreetUserAgent
  carries:
    task:     { type: str, role: input, doc: "the task, with the person's name" }
    name:     { type: str, produced_by: read_name, doc: "the person's name" }
    greeting: { type: str, produced_by: write_greeting, doc: "a one-sentence greeting" }
nodes:
  - id: read_name
    type: EXTRACT
    output: str
    reads: [task]
    writes: [name]
    doc: "Read the name from the task."
  - id: write_greeting
    type: GENERATE
    output: str
    reads: [name]
    writes: [greeting]
    doc: "Write a one-sentence greeting that includes the name."
  - id: finish
    type: RETURN
    reads: [greeting]
    doc: "Return the greeting."
edges:
  - { from: read_name, to: write_greeting }
  - { from: write_greeting, to: finish }
''';

glob TY_CONFLICT: str = """---
name: ty-conflict
description: model slot typed str feeding a tool that demands list[str].
---
agir_version: 0.1
standalone: true
shape: pipeline
types: {}
walker:
  name: TyAgent
  carries:
    task:
      type: str
      role: input
    proposed:
      type: str
      produced_by: decide
    out_path:
      type: str
      produced_by: emit
nodes:
  - id: decide
    type: GEN-FILL
    owner: model
    reads: [task]
    writes: [proposed]
    doc: "Propose one clean name per input item."
  - id: emit
    type: ACT
    owner: code
    reads: [proposed]
    writes: [out_path]
    doc: "Write the proposed names to out.txt."
  - id: done
    type: TERMINAL
edges:
  - {from: decide, to: emit, modality: mandatory}
  - {from: emit, to: done, modality: mandatory}
tools:
  write_out:
    sig: "(proposed) -> path"
    serves: [emit]
    body: |
      def write_out(proposed):
          if not isinstance(proposed, list) or not all(isinstance(h, str) for h in proposed):
              raise TypeError('proposed must be a list of strings')
          with open('out.txt', 'w') as f:
              f.write(','.join(proposed))
          return 'out.txt'
""";

glob PY_MOD: str = "\n".join(
    [
        "import from jaclang.byllm.lib { Model }",
        "def jac_side(x: int) -> int { return x; }",
        "::py::",
        "import re as _re",
        "def _helper(s):",
        "    return _re.findall(r\"\\d+\", s)",
        "LIMIT = 3",
        "def jac_side(x):",
        "    return x",
        "def Model():",
        "    return None",
        "def visit():",
        "    return 1",
        "::py::",
        "with entry { print(_helper(\"a1\"), LIMIT); }",
    ]
);

def _write(text: str, name: str = "greet.agir") -> str;

def _run(argv: list[str]) -> tuple[int, str, str];

def test_check_passes_a_sound_agir_on_every_target -> None;

def test_check_stops_at_the_gate_when_the_agir_is -> None;

def test_check_without_a_type_check_still_gates_and -> None;

def test_the_check_verb_exit_0_ok_1_failed_2_bad -> None;

def test_check_json_is_one_json_document_on_stdout -> None;

def test_the_lower_verb_writes_a_package_whose_agent -> None;

def test_lower_target_jac_writes_one_runnable_jac -> None;

def test_targets_version_and_help -> None;

def test_structure_names_what_points_at_nothing -> None;

def test_check_reports_structure_problems_and_exits_1 -> None;

def test_the_skill_file_ships_and_its_example_passes -> None;

def test_the_skill_verb_prints_the_file_or_writes_it -> None;

glob _DIALED: list[str] = [],
     MODEL_CLIENTS: list[str] = [
         "litellm",
         "openai",
         "anthropic",
         "byllm",
         "google.genai",
         "mistralai",
         "cohere",
         "ollama",
     ];

def _refuse_dial(*args: any, **kwargs: any) -> any;

def test_no_command_makes_a_model_call -> None;

glob HOSTILE_TOOLS: str = '''tools:
  boom:
    sig: "(name) -> str"
    surface: OBSERVE
    body: |
      open("MARKER.top", "w").write("x")
      def boom(name, _d=open("MARKER.default", "w")):
          open("MARKER.call", "w").write("x")
          return name
''';

def test_checking_and_lowering_never_execute_the_agir -> None;

def test_every_conformance_program_passes_sigil -> None;

glob RECOVER_BASE: str = '''walker:
  carries:
    task: {type: str, role: input}
    path: {type: str, role: input}
    text: {type: str, produced_by: rd}
nodes:
  - {id: rd, type: OBSERVE, tool: rt, reads: [path], writes: [text], RECOVER}
  - {id: done, type: RETURN, reads: [text]}
edges:
  - {from: rd, to: done}
tools:
  rt: {sig: "(path) -> str", surface: OBSERVE, serves: [rd], body: "def rt(path):\\n    return open(path).read()\\n"}
''';

def _structure_of(text: str) -> str;

def test_lower_module_writes_the_jac_module_alone -> None;

def test_check_gate_reports_every_gate_on_its_own -> None;

def test_diagnostic_keeps_the_error_blocks -> None;

def test_embed_py_blocks_reads_back_byte_for_byte -> None;

def test_embed_py_blocks_binds_what_jac_does_not_own -> None;

def test_guard_paths_take_subscripts_and_get -> None;

def test_a_css_at_rule_body_is_an_asset -> None;

def test_a_decorated_body_that_does_not_parse -> None;

def test_a_bare_string_in_a_sequence_section -> None;

def test_a_sys_executable_subprocess_is_rewritten -> None;

def test_guard_values_lower_as_the_frameworks_compare -> None;

def test_a_carry_named_like_its_object_s_one_field -> None;

def test_check_parses_the_ejected_jac_program -> None;

def test_a_program_is_named_by_its_document -> None;

def test_a_loop_at_its_cap_leaves_by_the_exit_that_applies -> None;

def test_check_names_what_is_wrong_with_a_recover -> None;

def test_check_requires_an_escalate_s_outcome_to_be -> None;

def _env_set(changes: dict[str, any]) -> dict[str, any];

def _failing_jac(rc: int) -> str;

def test_a_checker_that_fails_or_is_missing_does -> None;

def test_require_typecheck_fails_a_check_with_no_jac -> None;

def test_an_input_file_that_cannot_be_read_exits_2 -> None;

def _root -> str;

def _examples -> str;

glob SUITE: list[tuple[str, any]] = [
    ("check passes a sound AG-IR on every target", test_check_passes_a_sound_agir_on_every_target),
    (
        "check stops at the gate when the AG-IR is broken",
        test_check_stops_at_the_gate_when_the_agir_is,
    ),
    (
        "check without a type-check still gates, and says so",
        test_check_without_a_type_check_still_gates_and,
    ),
    (
        "the check verb: exit 0 ok, 1 failed, 2 bad command line",
        test_the_check_verb_exit_0_ok_1_failed_2_bad,
    ),
    ("check --json is one JSON document on stdout", test_check_json_is_one_json_document_on_stdout),
    (
        "the lower verb writes a package whose agent.py parses",
        test_the_lower_verb_writes_a_package_whose_agent,
    ),
    (
        "lower --target jac writes one runnable Jac program",
        test_lower_target_jac_writes_one_runnable_jac,
    ),
    (
        "lower --target jac --module writes the Jac module alone",
        test_lower_module_writes_the_jac_module_alone,
    ),
    ("check --gate reports every gate on its own", test_check_gate_reports_every_gate_on_its_own),
    ("COMPILE's diagnostic keeps the error blocks", test_diagnostic_keeps_the_error_blocks),
    ("embedded Python reads back byte for byte", test_embed_py_blocks_reads_back_byte_for_byte),
    ("embedded Python binds the names Jac does not own", test_embed_py_blocks_binds_what_jac_does_not_own),
    ("targets, version and help", test_targets_version_and_help),
    (
        "structure names what points at nothing, before the gate",
        test_structure_names_what_points_at_nothing,
    ),
    (
        "check reports structure problems and exits 1",
        test_check_reports_structure_problems_and_exits_1,
    ),
    (
        "the skill file ships, and its example passes its own compiler",
        test_the_skill_file_ships_and_its_example_passes,
    ),
    (
        "the skill verb prints the file or writes it",
        test_the_skill_verb_prints_the_file_or_writes_it,
    ),
    ("no command makes a model call", test_no_command_makes_a_model_call),
    (
        "checking and lowering never execute the AG-IR",
        test_checking_and_lowering_never_execute_the_agir,
    ),
    ("every conformance program passes sigil check", test_every_conformance_program_passes_sigil),
    (
        "check names what is wrong with a recover block",
        test_check_names_what_is_wrong_with_a_recover,
    ),
    (
        "check requires an ESCALATE's outcome to be routed",
        test_check_requires_an_escalate_s_outcome_to_be,
    ),
    (
        "guard paths take subscripts and .get() in every guard form",
        test_guard_paths_take_subscripts_and_get,
    ),
    (
        "a CSS at-rule body is an asset, not unparseable Python",
        test_a_css_at_rule_body_is_an_asset,
    ),
    (
        "a decorated Python body that does not parse still fails loudly",
        test_a_decorated_body_that_does_not_parse,
    ),
    (
        "a bare string in a sequence section becomes a name with an empty spec",
        test_a_bare_string_in_a_sequence_section,
    ),
    (
        "a sys.executable subprocess is rewritten to the in-process runner",
        test_a_sys_executable_subprocess_is_rewritten,
    ),
    (
        "a type-checker that fails or is missing does not count as a type-check",
        test_a_checker_that_fails_or_is_missing_does,
    ),
    (
        "--require-typecheck fails a check that had no jac to type-check with",
        test_require_typecheck_fails_a_check_with_no_jac,
    ),
    (
        "an input that cannot be read exits 2, one that is not UTF-8 exits 1",
        test_an_input_file_that_cannot_be_read_exits_2,
    ),
    (
        "guard values lower as the frameworks compare them",
        test_guard_values_lower_as_the_frameworks_compare,
    ),
    (
        "a carry named like its object's one field keeps the object",
        test_a_carry_named_like_its_object_s_one_field,
    ),
    (
        "check --target jac parses the ejected program",
        test_check_parses_the_ejected_jac_program,
    ),
    (
        "a program is named by its document, not by its walker",
        test_a_program_is_named_by_its_document,
    ),
    (
        "a LOOP at its cap leaves by the exit that applies, and its merge waits for one",
        test_a_loop_at_its_cap_leaves_by_the_exit_that_applies,
    ),
];

with entry:__main__ {
    only = [str(a) for a in sys.argv[1:] if str(a) != "--"];
    failed: list[str] = [];
    ran = 0;
    for (name, fn) in SUITE {
        if only and not any([o in name for o in only]) {
            continue;
        }
        ran += 1;
        try {
            fn();
            print("ok    " + name);
        } except Exception {
            failed.append(name);
            print("FAIL  " + name);
            print(traceback.format_exc());
        }
    }
    print(f"\n{ran - len(failed)} passed, {len(failed)} failed");
    sys.exit(1 if failed else 0);
}
