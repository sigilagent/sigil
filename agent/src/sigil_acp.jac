"""The authoring agent, on any ACP agent.

Sigil has two places where a tool-using agent edits an artifact against the
compile oracle: the `--agent` front-end (compiler/ai/author_agent.jac) writes an
AG-IR from a skill, and the repair escalation (compiler/ai/repair.jac) fixes one
that will not compile. Both used to call the Claude Code CLI directly. They now
call `author_run`, which runs whichever agent `SIGIL_AUTHOR_AGENT` names:

    claude-cc            the built-in Claude Code runner (default; unchanged)
    gemini | codex | …   a known Agent Client Protocol agent (see PRESETS)
    acp:<command line>   any other ACP agent, e.g. `acp:kiro-cli acp`

    sigil-agent compile SKILL.md --agent --author gemini

ACP (https://agentclientprotocol.com) is the protocol editors such as Zed use to
drive coding agents, so any agent that works in an ACP editor can author here.
The client lives in sigil_acp_py.py: it opens one session in the scratch
workspace, sends the brief, serves file reads and writes inside that workspace
only, and returns when the turn ends. Permission prompts are where an ACP agent
is confined (the built-in runner uses a tool allowlist instead): reads and edits
inside the workspace and the `sigil-agent gate` oracle are allowed once each; any other
command, network fetch, or path outside the workspace is rejected. The caller
then reads the artifact from the workspace, exactly as before.
"""

import os;
import from .sigil_acp_py { AcpError, PRESETS, DEFAULT_SPEC, author_spec, resolve_agent, author_agents, acp_run, pick_permission, permits }
import from .sigil_claude_cc { agent_run, FIXER }


def author_run(prompt: str, cwd: str, max_turns: int = 40, persona: any = None, model: str = "",
               spec: str = "", on_event: any = None) -> dict[str, any] {
    # Run an authoring agent over `cwd`: `spec` if given, else the configured one
    # (SIGIL_AUTHOR_AGENT). Same result keys as agent_run (num_turns,
    # total_cost_usd), plus "agent" naming who ran. `on_event` sees an ACP
    # agent's session updates as they happen; the built-in runner reports only
    # at the end.
    spec = spec or author_spec();
    agent: dict[str, any] = resolve_agent(spec);
    if not agent["argv"] {
        r: dict[str, any] = dict(agent_run(
            prompt=prompt, cwd=cwd, model=model, max_turns=max_turns,
            persona=persona if persona else FIXER
        ));
        r["agent"] = "claude-cc";
        return r;
    }
    text = str(persona[2]) if persona else "";
    return acp_run(str(agent["spec"]), prompt, cwd, text, max_turns, 0.0, on_event, oracle_commands());
}


def oracle_commands() -> list[str] {
    # The one command line an authoring agent may run: the compile oracle its
    # brief names (`<sigil-agent> gate agent.ir <name>`), however the agent is
    # reached. Not `sigil`: that is the compiler, which has no `gate`.
    import shutil;
    import from .sigil_runtime { project_root }
    out: list[str] = ["sigil-agent gate", "./sigil gate"];
    found = shutil.which("sigil-agent");
    if found { out.append(str(found) + " gate"); }
    local = os.path.join(project_root(), "sigil");   # the checkout's launcher, beside src/
    if os.path.exists(local) { out.append(local + " gate"); }
    return out;
}


def author_label() -> str {
    # For a compile's notes: "claude-cc", "acp:gemini", "acp:goose acp" ...
    try { return str(resolve_agent(author_spec())["spec"]); } except Exception { return author_spec(); }
}
