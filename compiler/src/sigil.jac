"""sigil — the Sigil compiler: check an AG-IR, and lower it to Jac or an agent framework.

    sigil check <file.agir> [--target <t>]... [--name <name>] [--json] [--require-typecheck]
    sigil check <file.agir> --gate [--no-typecheck | --require-typecheck] [--name <name>] [--json]
    sigil lower <file.agir> --target jac|adk|openai-agents|maf [-o <dir>] [--name <name>] [--module]
    sigil targets
    sigil skill [-o <file>]
    sigil version

It reads an AG-IR that already exists (written by hand, by the coding agent you
already use, or by the Sigil agent), checks it, and lowers the text to a Jac
program (Sigil's own back-end), or to a Google ADK, OpenAI Agents SDK or Microsoft
Agent Framework program. It makes no model call, opens no network connection,
starts no server and keeps no state: every command reads the file it is given and
writes only where `-o` points.

Exit status: 0 ok, 1 the AG-IR failed a check (or is not UTF-8 text, or
--require-typecheck found no jac), 2 the command line was wrong (a file that is
missing or cannot be read included).
"""

import os;
import sys;
import json;
import tomllib;
import from jaclang.comptime { embed }

glob SKILL_MD: str = embed("../skill/SKILL.md").decode("utf-8");

glob JAC_TOML: str = embed("../jac.toml").decode("utf-8");

glob USAGE: str = "\n".join([
    "sigil - check an AG-IR and lower it to an agent framework (no model call)",
    "",
    "  sigil check <file.agir> [--target <t>]... [--name <name>] [--json] [--require-typecheck]",
    "      check names (edges, carries, guards), run the gate (COMPILE, G4,",
    "      G2_OVERLOAD), then lower to each target and parse what it emits.",
    "      No --target checks every target. --require-typecheck fails the check",
    "      when no jac is there to type-check the Jac program with.",
    "  sigil check <file.agir> --gate [--no-typecheck | --require-typecheck] [--name <name>] [--json]",
    "      run the gate alone and report each of its checks; --json also gives the",
    "      lowered module and the carry types G4 would declare",
    "  sigil lower <file.agir> --target <t> [-o <dir>] [--name <name>]",
    "      write <dir>/<name>/agent.py for a framework target, or <dir>/<name>.jac",
    "      for --target jac (default dir: the current one); --module writes the",
    "      Jac module alone, without the program's entry point and MCP server",
    "  sigil targets",
    "      list the targets",
    "  sigil skill [-o <file>]",
    "      print the skill file that teaches a coding agent to write an AG-IR and use",
    "      this compiler; -o writes it to a file instead",
    "  sigil version",
    "",
    "exit status: 0 ok, 1 the AG-IR failed a check, 2 bad command line",
    "(a file that is missing or cannot be read is a bad command line)",
]);

def version -> str;

def _read(path: str) -> str;

def _default_name(path: str, text: str) -> str;

def _parse(args: list[str], bare: list[str], takes: list[str]) -> tuple[list[str], dict[str, list[str]]];

def _opt(opts: dict[str, list[str]], names: list[str]) -> str;

def cmd_check(args: list[str]) -> int;

def cmd_lower(args: list[str]) -> int;

def skill_text -> str;

def cmd_skill(args: list[str]) -> int;

glob AGENT_VERBS: list[str] = [
    "add-mcp",
    "api",
    "approvals",
    "channel",
    "chat",
    "compile",
    "config",
    "configure",
    "connect",
    "connections",
    "cron",
    "daemon",
    "disconnect",
    "docs",
    "eject-agent",
    "eval",
    "forget",
    "gate",
    "hook",
    "kill",
    "library",
    "lint",
    "login",
    "mcp",
    "mcp-serve",
    "migrate",
    "models",
    "observatory",
    "plugin",
    "recall",
    "register-skill",
    "relearn",
    "relower",
    "remove-mcp",
    "secret",
    "serve",
    "session",
    "setup",
    "solve",
    "soul",
    "start",
    "tasks",
    "teach",
    "tools",
    "update",
    "where",
];

def agent_hint(verb: str) -> str;

def main(argv: list[str]) -> int;
