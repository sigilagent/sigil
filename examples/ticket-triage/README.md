# ticket-triage — a hand-written AG-IR, run on three agent frameworks

No `SKILL.md` and no lift: [`ticket-triage.agir`](ticket-triage.agir) was written
directly, the way a workflow expert (or a visual editor) would author one, and lowered
mechanically to Google ADK, the OpenAI Agents SDK and Microsoft Agent Framework. See
[agent-framework targets](../../docs/reference/agent-framework-targets.md).

```bash
sigil lower ticket-triage.agir --target adk -o out/            # or openai-agents, maf
python out/ticket_triage/agent.py "triage this ticket" --ticket_path ticket.txt
sigil lower ticket-triage.agir --target jac -o out/ticket_triage.jac   # the same graph on Jac
jac run --no-serve out/ticket_triage.jac -- "triage this ticket" --ticket_path=ticket.txt
```

Its two tools normalise `fields` and `category` before using them: a declared object
is a dict on the framework targets and an object on Jac, and an enum is a string
there and an enum member on Jac. With that, the one file runs on all four.

The graph: `read_ticket` (code) → `classify` (SELECT over `Category`) → `extract_fields`
(EXTRACT into `TicketFields`) → `validate_fields` (a code gate, a LOOP capped at 2, that
repairs through `fix_fields`) → `route_severity` (a code BRANCH on the *validated*
severity) → `draft_page` or `draft_reply` (GENERATE) → `write_triage` (code) → `done`.

Live runs, the same AG-IR on all three frameworks and two models
(`gemini-3.5-flash-lite` and `gpt-5.4-nano`; every cell held for both):

| ticket | ADK | OpenAI Agents SDK | Microsoft Agent Framework |
|---|---|---|---|
| "charged twice for Team plan ($2,400 x2)" | billing · sev 4 · page | billing · sev 4 · page | billing · sev 4 · page |
| "is there a way to export my notes?" | other · sev 1 · reply | other · sev 1 · reply | other · sev 1 · reply |

Every run took the same path (`fields_ok` → `severity >= 3` or the default edge). The
model never picks the path: it fills four typed slots, and each route is a guard the
generated code evaluates over a value the code gate has already checked. When the model
invents an email that is not in the ticket, the gate catches it and the repair slot is
told exactly that (`test_triage_code_gate_repairs_a_hallucinated_email`, on each target).
