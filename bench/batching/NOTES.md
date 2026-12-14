# Batching LLM calls in AG-IR `PARALLEL` — running notes

Project: a SIGIL compiler pass that packs the independent per-item LLM calls of a list-driven `PARALLEL` into batched slot calls. It validates each batched answer, re-runs only the failed items through the original worker, and measures calls, latency, tokens and accuracy across batch sizes K. The requirements are in the course overview (*583 Project: Batching LLM Calls in AG-IR Loops*). Every step lands as its own PR into `chris`.

## Status

| Step | What | State |
|---|---|---|
| 0a | Sync `chris` with upstream sigil `main` `2a379f5` (jac 0.40.2); fix `examples/run-on-claude.sh` for the sidecar layout | merged (PR #2) |
| 0b | Test baseline, `extract_concurrency` report, dev fixtures, flag-off goldens, eval runner (dry-run + live) | merged (PR #3) |
| 0c | Fix the fan-out late-binding bug (Finding 1); re-record goldens; regression tests in CI | merged (PR #4) |
| 1 | Batch detection in `concurrency.jac`, `batch:` field, G6_PAR advisory output | merged (PR #5) |
| 2 | Batched slot + K-scaled budget | merged (PR #6) |
| 3 | Chunked lowering + unpacking | merged (PR #7) |
| 4 | Validation + per-item fallback + fallback log | merged (PR #8) |
| 5 | K parameter end to end, sweep, plots, report skeleton | merged (PR #9) |
| 5b | Live sweep on claude-cc/haiku (1,620 calls + 2 calibration), failure analysis, report filled | merged (PR #10) |
| 6 | Fix Finding 8: batch `sem` asks for answers, identical-answer check; label-sorted test data | merged (PR #11) |
| 6b | Live re-run of Step 6 (3,459 calls + 3 calibration), raw-reply analysis, Findings 9 and 11, plot label placement; audit of every reported figure | merged (PR #12) |
| 7 | Address Finding 11: explicit `'id'`/`'result'` keys and no markdown fences in `BATCH_SEM_RULES` (Option A); deterministic parse-error recovery `_batch_recover_rows` for fenced JSON and single-list wrappers (Option B) | merged (PR #13) |
| 7b | Follow-up to PR #13: generic key rule, recovered chunks logged and counted, sturdier recovery, stale outputs regenerated; live re-run of the batched cells (Finding 11); pre-submission audit and its fixes | this PR |

Branches are named `chris-step-<N>-<slug>`. The `chris/step-<N>-…` form is impossible because git can't create `chris/…` while a branch named `chris` exists.

## Test baseline (jac 0.40.2, `chris` @ `0a65cfb`, no model calls)

Run under a scrubbed environment so nothing can reach a model: API keys unset, `SIGIL_CLAUDE` unset, `SIGIL_CLAUDE_BIN=/nonexistent`, `SIGIL_KEYLESS_SEARCH=0`, `SIGIL_CHATGPT_SEARCH=0`, `AGIR_TUI=0`. As in CI, only the chat smoke step sets `SIGIL_NO_DAEMON=1 SIGIL_NO_SERVE=1`.

| Suite | Command | Result |
|---|---|---|
| CI main | `jac test src/*.test.jac src/report_fix_tests.jac src/lowering_fix_tests.jac` | 478 passed |
| CI AI compiler | `jac test src/compiler/ai/*.test.jac` | 235 passed (236 from Step 1 on: +1 `gates.test.jac` test for the batch lines) |
| CI scenarios | `jac run --no-serve src/compiler/ai/scenarios/{spec_loop,adjudicate,workflow_loop,lift_e2e,lift_direct,runtime_budget,raise2_canonicalize}.jac` | 7/7 rc=0 |
| CI chat smoke | `printf '/exit\n' \| jac run --no-serve src/main.jac -- chat` | rc=0 |
| Mechanical annexes (not in CI) | `jac test src/compiler/mechanical/*.test.jac` | 36 passed, **2 errors (pre-existing, Finding 2)** |
| Batching golden (new) | `jac test bench/batching/tools/golden.test.jac` | 3 passed |
| Batching regressions (0c + 1–4 + 6 + 7b, on the CI line) | `jac test src/batching_tests.jac` | 26 passed |
| Fallback scenario (new, 4; Step 6, 7 and 7b cases added, in CI) | `jac run --no-serve src/compiler/mechanical/scenarios/batch_fallback.jac` | ok |
| Batched fan-out scenario (new, 3, in CI) | `jac run --no-serve src/compiler/mechanical/scenarios/batch_fanout.jac` | ok |
| Batched-slot scenario (new, 2, in CI) | `jac run --no-serve src/compiler/mechanical/scenarios/batch_slot.jac` | ok |
| Batch-field gate scenario (new, 1, in CI) | `jac run --no-serve src/compiler/mechanical/scenarios/batch_field_gate.jac` | ok |
| Fan-out scenario (new, 0c, in CI) | `jac run --no-serve src/compiler/mechanical/scenarios/fanout_binding.jac` | ok |

**Known failures to ignore in later steps:** the `concurrency.test.jac` and `compiler.test.jac` load errors. Any other failure is new.

## Findings

1. **FIXED in Step 0c. The `PARALLEL` fan-out handed most siblings the wrong item once the list was longer than the thread pool.**
   - **Where:** `compiler.jac` (the `PARALLEL` branch of `_emit_walker`) emits `_futs = [flow (root spawn <W><Node>Sib(task=_t, idx=_i)) for (_i, _t) in enumerate(_tasks)];`.
   - **Mechanism:** jac lowers `flow X` to `thread_run(lambda: X)` (jaclang `compiler/backends/py/jcir_gen_pass.impl/stmt.impl.jac`, `exit_concurrent_expr`), and `thread_run` submits it to the shared pool (`runtime/impl/runtime.impl.jac`, `JacContext.thread_run`). The lambda captures the comprehension variables `_t`/`_i` by reference. A sibling still queued when the comprehension finishes reads the final `_t`.
   - **Pool size** is min(32, CPUs + 4), which is 16 on the 12-CPU dev box.
   - **Evidence:** a dry run, where KeyedMock records each worker call's real arguments (`results/dryrun/*_n50_r0.json`, `calls.arg_log`). At 50 items the worker received only **17 distinct items**; `[r50]` was received 34 times. At 20 items: 17 distinct. At 5 items: 5 distinct. Dry-run accuracy, which is 1.0 by construction, falls to 0.90/0.56 (sentiment) and 0.85/0.34 (email) at 20/50 items.
   - **Impact:**
     - Spec §4.4.4 says "one sibling per element"; the lowering violates it for any list-driven `PARALLEL` with more items than pool threads.
     - The unbatched (K = 1) baseline is wrong at the 20- and 50-item sizes the PDF asks for.
     - The batched lowering has to avoid the same trap: it also uses `flow` per chunk.
   - **Fix (Step 0c):** each `PARALLEL` emits `def _fork_sib_<node>(t: str, i: int) -> any { return flow (root spawn <Sib>(task=t, idx=i)); }`, and the fan-out comprehension calls it. A function parameter is bound per call, so each sibling keeps its own item.
     - Only programs with a `PARALLEL` lower differently: one changed line plus the 3-line function. The goldens were re-recorded at the fix commit.
     - The dry runs now show N distinct worker inputs and accuracy 1.0 at 5/20/50 items.
     - Regression tests: `src/batching_tests.jac` (emitted text) and `src/compiler/mechanical/scenarios/fanout_binding.jac`, a 64-item run. Both fail on the old lowering ("64 siblings received only 17 distinct items") and both are in CI.
   - **Same pattern elsewhere, not fixed (out of scope):** `src/sigil_subagents.jac:83`, `futures = [flow (root spawn SubAgent(task=t)) for t in tasks]`. It is the chat agent's sub-agent fan-out, and the chat agent is outside this project. It is named in the upstream issue draft.
   - **Rule for the batched lowering (Step 3):** never put `flow` inline in a loop or comprehension. Launch each chunk through a function whose parameters carry the chunk.
2. **The mechanical annexes can't load under `jac test`.** `jac test` imports an annex's module inside a synthetic one-level package (`_jac_test_pkg_N`, `_ensure_test_package` in jaclang `testing/impl/test_runner.impl.jac`). `concurrency.jac`/`compiler.jac` import `...sigil_ais`/`...sigil_agir_yaml` (three levels up) and fail with `attempted relative import beyond top-level package`. This is pre-existing: the jac 0.37.25 runner uses the same scheme, and CI never runs these files. `src/lowering_fix_tests.jac` (relative import from `src/`) and annexes next to modules that import absolutely (`bench/batching/tools/golden.test.jac`) work. **Decided:** new compiler tests go in the standalone `src/batching_tests.jac`, named on the CI test line like `lowering_fix_tests.jac`. MockLLM execution scenarios go in `src/compiler/mechanical/scenarios/` and run in CI's new "mechanical-lowering scenarios" step. `KeyedMock` lives there too (`scenarios/keyed_mock.jac`).
3. **Daemon/serve tests fail if the suites run with `SIGIL_NO_DAEMON`/`SIGIL_NO_SERVE`.** `ensure_daemon` returns `reason: "SIGIL_NO_DAEMON"` before the reasons those tests assert (`src/sigil_daemon.jac:402`). CI sets them only for the chat smoke step; so does our baseline.
4. **`claude-cc` ignores `max_tokens` and the response format,** and every call carries a fixed cached overhead inside `prompt_tokens`.
   - **Size:** measured by `--calibrate` on 2026-12-01 at **679 prompt tokens: 677 cached + 2 uncached**. "Adjusted" figures subtract 679 per call. (Earlier versions of these notes and the report said 677, the cached part only; corrected in the 6b audit.) An earlier note here said ~16k, wrongly: the provider replaces Claude Code's default system prompt with a one-turn `sigil-slot` agent persona (`--agents … --agent sigil-slot --max-turns 1`), so the ~9–16k of a default `claude -p` call never applies.
   - **Consequences:** live numbers on the Max route are reported raw and preamble-adjusted. Budget scaling and truncation can't be measured on this route. The result schema reaches the model only through the prompt.
5. **Byproducts of a live run.**
   - byLLM retries a failed call, so live attempts can exceed the planned count. The offline wiring check, with the claude binary unreachable, recorded 15 attempts for 5 items.
   - The sibling walker turns a worker exception into a `"spawn worker error: …"` result without failing the run, so `run_one` counts these as `worker_errors`.
6. **csv-clean's `PARALLEL` (`spawn_verifications`) has no reads, writes or `concurrency`.** It resolves to `[self.task]`, one wasted worker call, and is a negative case. The committed `examples/csv-clean/csv-clean.jac` is stale (its worker has no `max_tokens`), so the flag-off reference is always today's transpile of the `.agir`.
7. **The cookbook has no `PARALLEL` at all** (`results/extract_concurrency.txt`). `extract_concurrency`'s `dlp` key never reports a list carry feeding a `PARALLEL` slot: both positive fixtures show `dlp: []`, while csv-clean gets 7 code-node hits. That is the gap Step 1 fills.
8. **FIXED in Step 6 (confirmed live in 6b: 115 → 0 wrong batched answers, 108 → 0 `no_answer`). Batched calls sometimes put a description of the work in `result`, and validation can't see it** (live sweep, Step 5b).
   - **Examples:** "Classified sentiment; output returned inline." for all 50 items of a K = all chunk (run 4) and "Classified sentiment; no output file written." for all 50 in run 1; "Extracted customer email; returned inline in schema_object_wrapper." and three other wordings across a 5-item chunk.
   - **Why validation passes it:** the results are non-empty strings with the right ids.
   - **Likely cause:** `BATCH_SEM_RULES` keeps the per-item worker's "give a short result of what you did and where any output landed". The per-item worker carries the same sentence and never did this (0 of 750 items), but at K > 1 the model often wraps answers in a description (28–65% `wordy`) and sometimes leaves only the description in `result`.
   - **Where the answers went (6b, from the run logs):** in these replies the model put the correct answer under a key of its own (`label`, `sentiment`, `email`) and the report in `result`: `{"id": 0, "label": "positive", "result": "Classified sentiment; no output file written."}`. Conversion keeps `result` and drops the unknown key. Of the 108 `no_answer` items, 22 are inside the 600-character log window: 21 carry the correct answer that way, 1 is cut off. So Findings 8, 9 and 11 are one habit: the model names the answer field itself.
   - **Size:** 108 of the 115 wrong items in the sweep (100 of them in the two blank K = all chunks), and the reason accuracy "falls" at K = all for review_sentiment.
   - **Fix (Step 6):** both follow-ups from REPORT §8, (a) and (b). See "Step 6 as built" and REPORT §10.
   - **Live result (6b):** 0 `no_answer`, 0 `wordy` and 0 wrong batched answers in 3,000 batched items. One final item was wrong: its chunk was rejected under Finding 11 (correct answers under `label`) and the per-item re-run answered "negative" for a review K = 1 labels "neutral" in all 10 runs. The identical-answer check never fired on the original data. The fix moved part of the problem into cost: Finding 11.
9. **Most fallbacks are whole chunks of empty results** (`ill_typed`: 145 of 151 ids).
   - **Outcome:** every re-run succeeded.
   - **Cause: VERIFIED in 6b.** Raw replies are recorded after all: `sigil_observe` keeps the first 600 characters of each reply in the run's `obs.jsonl`, in the local run cache (`~/.cache/sigil-batching/runs/`). `tools/raw_replies_py.py` reads them. Every whole-chunk `ill_typed` event in Step 5b (25) and Step 6 (93) is a reply whose items have no `result` key: the answer is under `label`, `sentiment` or `email` (`{"id": 0, "label": "positive"}`). Conversion fills the default `result: ""` and validation catches it, as designed.
10. **Batched calls produce many more completion tokens than their visible answers explain.**
   - **Size:** about 330 per batched call plus 52.6 per item (least squares over the 230 field_extract batched calls at 50 items), against 14–19 per per-item call.
   - **Cause: not verified.** A likely one is reasoning tokens counted as output.
   - **New evidence (6b, `raw_replies.md` §3):** replies average 0.53–0.88 characters per completion token across the three live sweeps, where typical tokenizers give roughly 3–4 on English and JSON text. Most counted output is not in the reply text. `reasoning_tokens` is reported as 0, so claude-cc does not split it out.
   - **Effect:** with the 679-token overhead subtracted, batching only breaks even on total tokens around K = 8.
11. **After Step 6, more batched replies use a key of their own instead of `result`, and each such chunk is re-run per item** (live, 6b).
   - **Size:** batched replies with no `result` rose from 25 of 720 (Step 5b) to 93 of 720 (Step 6) on the original data, and were 89 of 360 on the sorted data. Items re-run went from 150 to 692. At review_sentiment K = all and 50 items, 4 of 5 runs took 51 calls (one more than K = 1) and one took 1. At K = all, 12 of its 15 batched replies over the three sizes had no `result`.
   - **Likely why** (inferred from the two samples): in Step 5b, 131 replies carried `result` plus keys of their own; in 82 the answer was under `label`/`sentiment`/`email` and a report in `result`, which passed validation and was scored `wordy` or wrong (Finding 8). With no report asked for, the same habit gives `{"id", "label"}`, which fails validation.
   - **Effect:** mostly cost, worst for review_sentiment at large K. All 692 re-runs ran without error and 691 gave the gold answer; the other turned a correct batched answer (under `label`) into a wrong per-item one (Finding 8, live result).
   - **Also:** 9 chunks (28 items) failed to parse: 8 (24 items) were correct JSON wrapped in ```` ```json ```` fences, and 1 used the wrapper key `results`, which byLLM does not unwrap.
   - **Fixes (REPORT §10.7, Step 7 on `larscheck`):** (a) `BATCH_SEM_RULES` now explicitly requires the exact `'id'` and `'result'` keys and plain JSON with no markdown code fences; (b) `_batch_recover_rows` deterministically strips markdown fences and unwraps bare arrays or single-list wrappers (such as `results`) on `OutputConversionError` before falling back, passing recovered items through normal `_batch_validate`. (b) is covered by mock scenarios in `batch_fallback.jac`. (c), accepting an answer under another key, is not done.
   - **Status: FIXED on the development fixtures (Step 7b live re-run, 2026-12-14).** All 720 batched replies used `{"id", "result"}` (Step 6b: 93 did not), no chunk failed, and nothing was re-run (Step 6b: 692). Parse recovery fired once (one fenced chunk). Caveat: the two runs are 12 days apart through the `haiku` alias, so model or CLI drift cannot be ruled out. Model drift is out of scope, so no same-day control was run (REPORT §11.4).

## Design decisions (approved plan, condensed)

- **`batch:` field on the `PARALLEL` instruction.**
  - Eligible: `{eligible: true, k: 4, list_carry, worker, batch_worker, item_type: str, element_type, result_type: str, join: text|list|raw|none, source: analysis|author}`.
  - Rejected: `{eligible: false, reason: "<code>: <detail>"}`.
  - Written by `annotate_batch(ir)` in `concurrency.jac`, a pre-pass in `_transpile` that runs only when `SIGIL_BATCH=1`. The lowering only reads it. Hand-authored `eligible: false` is kept; a hand-authored `eligible: true` is re-validated.
- **Flags:**
  - `SIGIL_BATCH=1` (compile time) emits the batched path.
  - `SIGIL_BATCH_K=<n>|all`, `SIGIL_BATCH_LOG=<path>` and `SIGIL_BATCH_MAX_TOKENS=<n>` are read at run time.
  - Documented in `docs/reference/skill-compilation.md`; `configuration.md` covers only graph keys.
- **Batched slot:** `def <id>_batch_worker(items: list[<Arch>BatchItem]) -> list[<Arch>BatchResult] by llm(max_tokens=_batch_budget_<id>(), max_output_retries=0)`.
  - The item and result objects have `id: int = -1` and `item`/`result: str = ""`, so a bad field can't fail the whole chunk.
  - The `sem` is the node `doc` plus batch rules: one result per id, same ids, no merging, reordering or invention, and no cross-item influence. The "ONE parallel worker" sentence is dropped because it contradicts K items.
- **Budget:** `min(K × (P + 24) + 64, SIGIL_BATCH_MAX_TOKENS or 16384)`, where P = `_slot_budget("str")`.
  - It depends on K only, never on chunk length: `llm(...)` writes call params onto the shared `llm` object.
  - `SIGIL_SLOT_BUDGET=0` means no cap.
- **Validation:**
  - Per-item reasons: `missing` / `duplicate` / `unknown_id` / `ill_typed` (an empty or non-string result).
  - Whole-chunk reasons: `call_error` / `parse_error`. Truncation can't be told apart inside the walker and is logged as `parse_error`.
  - Failed items re-run concurrently through the existing per-item sibling walker, strictly after the batch phase.
- **Fallback log:** JSONL at `SIGIL_BATCH_LOG`, one `fallback` record per (chunk, reason) and one `summary` record per node execution, plus a `_BATCH_STATS` module glob.
- **Eligibility:**
  - the fan-out resolves, by the lowering's own rule, to a list read carry;
  - the worker has no real autonomy tools;
  - no G6_PAR issue names the node;
  - the join is text, list, `any` or none;
  - no name collision;
  - no author opt-out.

## Step 1 as built (batch detection)

- **Where.** `src/compiler/mechanical/concurrency.jac` gained `batch_candidates(ir)` (pure), `annotate_batch(ir)` (writes `batch:`), `batch_report(decisions)` and `batch_names(nid)`.
  - `extract_concurrency` returns a new `batch` key (one line per `PARALLEL`); the four existing keys are unchanged.
  - The false-parallelism check moved into `_false_parallel(ir)`, which returns `[node, issue]` pairs. The `issues` text is byte-for-byte the same, and a test pins it.
- **Hook.** `compiler.jac` runs `annotate_batch(ir)` in `_transpile`, right after `_widen_repair_reads`, only when `_batch_enabled()` (`SIGIL_BATCH` = 1/true/yes/on). No emitter reads `batch:` yet.
- **Surfacing.**
  - `gate_concurrency`'s error fallback has `"batch": []`.
  - `lift.jac` appends the batch lines to `par_report`. They are advisory and never findings, so a batching decision cannot fail a compile.
- **Names live in the field.** `worker`, `batch_worker`, `item_obj` and `result_obj` are computed with the compiler's own `_safe`/`_camel`. That uses a function-local import, because `compiler.jac` imports `concurrency.jac`. Steps 2–3 must emit exactly these names.
  - *Beyond the plan:* `item_obj`/`result_obj` were added to the field, so the generated type names have one source.
- **Join kinds are conservative.**
  - `str`/`path`/`enum{…}` → `text`; any type starting with `list` → `list`; `any` → `raw`; no write carry (or an undeclared one) → `none`.
  - Everything else is `unsupported_join`: dict, numbers, declared types, unions, undeclared names. The lowering's join for those is not reproduced exactly, so they are never batched.
- **Name collisions** are checked against every node's slot and archetype names (`X`, `XNd`, `XItem`, `XOut`), every `PARALLEL` worker, tools and their `_` wrappers, carries, declared types, and the other candidates' batch names.
- **Author semantics.**
  - `eligible: false` is kept (`source: author`; the reason is kept or defaults to `author_opt_out`).
  - A `k` hint (int ≥ 1) is applied only to a node the analysis accepts.
  - `eligible: true` on a rejected node becomes `author_rejected: <analysis reason>`.
  - Re-annotating an annotated IR keeps the decision (eligibility and k); its `source` becomes `author`.
- **Verified:**
  - An annotated IR passes `compile_gate` (with `jac check`), G4 and G6_PAR (scenario `batch_field_gate.jac`), and passes `./sigil gate`.
  - With batching off, a `batch:` field changes nothing in the lowering.
  - `SIGIL_BATCH=1` changes nothing yet; the Step 1-only test is replaced in Step 2.
- **Docs:** `SIGIL_BATCH` is documented in `docs/reference/skill-compilation.md` ("Batching list-driven PARALLEL fan-outs (in progress)").

## Step 2 as built (batched slot)

- **Where.** `src/compiler/mechanical/batching.jac` (new) holds:
  - `batch_active(n, carries)`, which returns the `batch:` field only if it is eligible and its `list_carry` is the carry the lowering resolves;
  - `emit_batch_slot(n, b, per_item)`;
  - `batch_state_src()` (`glob _BATCH_K: dict[str, int] = {}`);
  - `BATCH_SEM_RULES`.
- **Compiler side.** `compiler.jac` has, next to `_slot_budget`:
  - `BATCH_ITEM_OVERHEAD = 24`, `BATCH_LIST_OVERHEAD = 64` and `BATCH_MAX_TOKENS = 16384`;
  - `_batch_budget(k, per_item, cap)`;
  - `_batch_budget_src()`, which emits the same formula as a runtime `_batch_budget(k, per_item)` that reads `SIGIL_BATCH_MAX_TOKENS`.
- **Hook.** One flag-gated hook in the `PARALLEL` branch of `_emit_slots`, after the per-item worker: it emits the runtime once, then the slot. Everything emitted sits between `# ----- … (SIGIL_BATCH) -----` / `# ----- end … -----` markers. A test strips them and gets the flag-off module back byte-for-byte.
- **Emitted, per eligible node `x`:**
  - `obj XBatchItem {has id: int = -1; has item: str = "";}` and `obj XBatchResult {has id: int = -1; has result: str = "";}`, with field `sem`s;
  - `def x_batch_worker(items: list[XBatchItem]) -> list[XBatchResult] by llm(max_tokens=_batch_budget(_BATCH_K.get("x", k), per_item), max_output_retries=0);`
  - `sem` = node `doc` + `BATCH_SEM_RULES`.
  - The per-item `x_worker` stays.
- **Why K lives in a dict.** K is only known at run time (`SIGIL_BATCH_K` / "all"), and byLLM evaluates the `by llm(...)` expression on every call (twice, so it must be pure). The fan-out (Step 3) sets `_BATCH_K[x]` once before the batch phase, which mutates a dict instead of rebinding a global. It never depends on chunk length, because `llm(...)` replaces call params on the shared `llm` object.
- **byLLM facts checked:**
  - `BaseLLM.__call__` replaces `call_params` wholesale, so `max_output_retries=0` cannot leak into later per-item calls.
  - `_resolve_output_attempts` reads the per-call snapshot and returns `1 + max_output_retries`. The scenario measures 1 attempt for an unparseable batched reply.
- **Items stay typed objects; JSON string rejected (plan decision 2c).** Measured on review_sentiment (gpt-4o-mini tokenizer):
  - per-item call: 134 message tokens, no schema;
  - batched call of 4: 339 message tokens + 177 `response_format` schema tokens = 516, vs 536 for 4 separate calls;
  - the object repr costs about 10 tokens per item over the raw text, and a JSON string would save only a couple.
  - **The savings come from not repeating the ~120-token instruction per item, against a fixed ~177-token schema per batched call. So they grow with K, and K = 4 saves little.** Expect this in the sweep.
- **Accuracy note for the sweep.** The node `doc` is reused verbatim ("Classify the sentiment of this one customer review…"), so the batched prompt says "this one" while giving K items. That is deliberate (the task must not change) and is a factor to watch in the sweep.

## Step 3 as built (chunked lowering + unpacking)

- **The fan-out.** For an eligible node with `SIGIL_BATCH=1`, `emit_batch_fanout` replaces the per-item launch-and-join. In order, it:
  1. computes `_bk = _batch_k(k, len(_tasks))` (`SIGIL_BATCH_K` = a count or `all`, else the IR's `k`);
  2. if `_bk <= 1`, runs the **original per-item launch**;
  3. otherwise sets `_BATCH_K[node] = _bk` once (for the budget) and builds chunks of `[id, item]` pairs with explicit loops;
  4. launches one chunk walker per chunk through the function `_fork_batch_<node>(payload, c)` and `wait`s on all of them;
  5. calls `_batch_unpack_strict(node, n, sibs)`, which raises on a failed chunk or on result ids that are not exactly the chunk's item ids;
  6. writes the carry with the **same join** as the per-item path.
  - The join is the extracted `compiler._parallel_join(agg, str_list, raw_list, …)`. The per-item path calls it with the old expressions (goldens byte-identical); the batched path calls it over `_results`.
- **The chunk walker** (`emit_batch_sib`) is `<W><Node>BatchSib` with `has payload: str`. It rebuilds its typed items with `_batch_payload_rows`, calls the batched slot once, and records `ok`/`error` instead of raising. The per-item sibling and its launcher stay.
- **Why chunks cross `flow` as JSON strings.** jac 0.40's ownership check (E1308, `ownership_check_pass.impl/sendability.impl.jac`) lets only deep-immutable scalars (`int`/`float`/`bool`/`str`/`bytes`) or `imm`/moved values into a `flow`. A `list` of objects fails `jac check`. A JSON string of `[id, item]` pairs passes, and the walker rebuilds the items.
- **jac 0.40 also rejects a bare `list` annotation** (E1036), so every local is typed (`list[str]`, `list[list[any]]`).
- **Verified (`scenarios/batch_fanout.jac`):**
  - 33 batched runs equal the unbatched program's output in order: list join N ∈ {0, 3, 10, 64}, text join N ∈ {0, 5, 10}, K ∈ {1, 2, 3, 4, 10, 64, all};
  - batched calls equal ceil(N/K), and K = 1 makes N per-item calls;
  - 64 items at K = 2 is 32 chunks, more than the pool;
  - strict unpacking fails loudly on a dropped, duplicate or unknown id and on an unparseable chunk (which reports "1 attempt(s) (0 retries)").
- **Dry-run trade-off at K = 4** (estimates: gpt-4o-mini tokenizer over the messages **plus** the `response_format` schema). The runner now counts the schema; without it the batched prompt estimate was flattering. These are the Step 3 numbers: `results/dryrun-batch-k4/` was regenerated in Step 7b, and the longer batch prompt of Steps 6 and 7 raises its batched prompt estimates (review_sentiment at 50 items: 7,620; field_extract: 8,267).

  | fixture | N | calls 1→4 | prompt tok | completion tok |
  |---|---|---|---|---|
  | review_sentiment | 5 | 5→2 | 662→935 | 5→64 |
  | review_sentiment | 20 | 20→5 | 2580→2505 | 20→250 |
  | review_sentiment | 50 | 50→13 | 6393→6375 | 50→626 |
  | field_extract | 5 | 5→2 | 786→996 | 39→98 |
  | field_extract | 20 | 20→5 | 3107→2793 | 154→384 |
  | field_extract | 50 | 50→13 | 7622→7016 | 390→966 |

  **At K = 4, batching cuts calls about 4× but barely moves prompt tokens.** The ~177-token result schema per call roughly cancels the ~120-token instructions it saves per extra item, and a small N pays for a partial chunk. **Completion tokens rise**, because each answer gets an `{"id", "result"}` wrapper. The mock's one-word per-item replies overstate that rise; a real model writes a short sentence per item. Expect token savings only at larger K. That is a Step 5 question.

## Step 4 as built (validation and per-item fallback)

- **Runtime** (emitted once, in the marked batching block). `_batch_unpack_strict` is replaced by:
  - **`_batch_validate(nid, k, sibs)`** validates every chunk. An item is valid only if exactly one result carries its id and that result is a non-empty string. Failures:
    - per item: `missing`, `duplicate` (every copy dropped), `ill_typed` (empty or blank);
    - `unknown_id`: a result id that is not one of the chunk's items. It is logged; nothing is re-run, because the chunk's own items are judged on their own ids;
    - whole chunk: the walker's classified `reason`, which is `call_error`, `truncated` or `parse_error`.
    - It returns the valid results and the sorted failed ids, and logs one `fallback` record per (chunk, reason).
  - **`_batch_merge(...)`** puts the valid batched results and the re-run siblings' results back in item order. It updates `_BATCH_STATS` (`batched_calls`, `batched_items`, `fallback_calls`, `items_rerun`, `fallback_failed`, `by_reason`) and logs one `summary` record.
  - `_batch_error_reason(e)` classifies a chunk's exception; `_batch_fail` and `_batch_log` record events (`SIGIL_BATCH_LOG`, JSON lines).
- **The fan-out** now runs, strictly in sequence:
  1. wait for every chunk;
  2. `_bv = _batch_validate(...)`;
  3. `_ffuts = [_fork_sib_<node>(_tasks[_fi], _fi) for _fi in list(_bv["failed"])]`, i.e. **only the failed items**, concurrently, through the existing per-item launcher (the Step 0c binding fix applies);
  4. wait for them;
  5. `_batch_merge(...)`.
  - The phases never overlap, because `llm(...)` writes its params onto the shared `llm`.
  - A failed re-run keeps the per-item path's `"spawn worker error: …"` text, which is what an unbatched run would have produced. It is counted as `fallback_failed`.
- **`truncated` is reported after all; the plan's departure is resolved.** byLLM raises `OutputTruncatedError` when the budget ran out before any text (`_raise_if_empty_truncation`). It raises `OutputConversionError` with `raw_output` attached when a reply does not convert. `_batch_error_reason` maps:
  - `OutputTruncatedError` → `truncated`;
  - an `OutputConversionError` whose raw reply opens a JSON value and never closes it (cut off mid-answer) → `truncated`;
  - any other `OutputConversionError` → `parse_error`;
  - anything else → `call_error`.
  - So all six of the prompt's categories exist, plus `parse_error` for an unparseable reply that was not cut off.
  - The heuristic for partial truncation is the one judgment here. It only affects the log label, never what is re-run.
- **Verified (`scenarios/batch_fallback.jac`, CI).** Ten failure modes at N = 10, K = 4 (the chunk structure 4+4+2 exercises a short last chunk):

  | mode | reason(s) | fallback calls |
  |---|---|---|
  | valid | — | 0 |
  | missing | missing | 3 |
  | duplicate | duplicate | 3 |
  | unknown_extra | unknown_id | 0 |
  | unknown_swap | unknown_id + missing | 3 |
  | ill_typed | ill_typed | 3 |
  | call_error | call_error | 10 |
  | parse_error | parse_error | 10 |
  | truncated_empty | truncated | 10 |
  | truncated_partial | truncated | 10 |

  - In every mode:
    - the final output equals the per-item outputs, in order;
    - the per-item calls equal the number of failed items, and the batched calls equal the chunks;
    - the log has exactly the expected `fallback` records and one `summary`;
    - `_BATCH_STATS` moves by the same amounts.
  - One more case: the re-run itself fails for one item, which keeps "spawn worker error" and gives `fallback_failed = 1`.
- **Eval runner.** `run_eval` gives each run its own `SIGIL_BATCH_LOG`. `run_one` reports `batch: {stats, fallback_events, items_rerun, fallback_rate}`, where `fallback_rate = items_rerun / batched_items`. The K = 4 dry runs show a fallback rate of 0 (KeyedMock answers validly).
- `batch_fanout.jac`'s strict-failure section was removed: those cases now fall back, and `batch_fallback.jac` covers them.

## Step 5 as built (K end to end, sweep, report)

- **K end to end:**
  - the IR default: `batch.k`, 4 from the analysis, or an author's `batch: {k: N}`;
  - the run-time override: `SIGIL_BATCH_K` = N or `all`, and 1 = the per-item path of the same artifact;
  - the runner: `run_eval --k N|all` sets `SIGIL_BATCH=1`/`SIGIL_BATCH_K`, and `calls_per_run`/`child_env`/`run_child` take an explicit `k`.
- **`tools/sweep.jac`:**
  - **Programs:** any files or directories of `.agir`. It keeps those with a batchable `PARALLEL` and a `<stem>.json` data file, and lists the rest as skipped with the reason.
  - **Cells:** one process per (program, size, K, run), compiled batched. K = 1 is the per-item baseline and runs first in each (program, size, run). One `sweep.csv` row per run, appended immediately, so the sweep is resumable.
  - **Live safety:** live sweeps refuse unless `--max-calls` covers the printed estimate; `--calibrate` measures the claude-cc preamble.
  - **Accuracy:** from gold where the data has it; otherwise against the K = 1 output of the same run, under the matching rule `norm` (lowercase, trim whitespace and quotes, collapse inner whitespace, drop trailing punctuation).
- **`tools/summarize.jac`:** per-(program, size, K) means. **Where accuracy starts to fall:** the first K whose *mean* pass rate over runs is below the *lowest* K = 1 run, so baseline run-to-run variation is not reported as a batching effect. It writes `summary.md`/`summary.json`.
- **`tools/plots_py.py`:** `tokens_vs_accuracy.png` and `latency_vs_accuracy.png`.
  - **Runtime:** it runs under the system `python3`, which has matplotlib 3.10.7. jac's bundled runtime has no matplotlib, and adding it to `jac.toml` would make it a Sigil dependency.
  - **Encoding:** K is ordinal, so it is drawn with one blue ramp (the reference palette's steps 250 → 700, the documented ordinal floor on a light surface), with direct "K=…" labels (merged when dots coincide) and one legend.
  - **Not validated:** the dataviz validator (`validate_palette.js`) could not be run, because there is no Node/bun on the machine. The ramp is the reference instance's documented ordinal ramp.
- **Dry sweep** (`results/sweep-dry/`): 150 cells, 0 errors, **1470 model calls, exactly the predicted count**. Accuracy and fallback are trivially 1.0 / 0 (mock). Token estimates (messages + schema) at 50 items, prompt tokens relative to K = 1, as of Step 5 (the committed `results/sweep-dry/` was regenerated in Step 7b with the longer batch prompt: +108% / +85% at K = 2, +19% / +9% at K = 4, −25% / −30% at K = 8, −70% / −69% at K = all, so break-even moved to between K = 4 and K = 8):

  | K | review_sentiment | field_extract |
  |---|---|---|
  | 2 | +70% | +54% |
  | 4 | ≈0% | −8% |
  | 8 | −36% | −39% |
  | all | −72% | −70% |

  **K = 2 costs more prompt tokens than per-item**, even though it halves the calls. Each batched call carries the longer batch `sem` plus the ~177-token result schema, which two items cannot amortize. Break-even is around K = 4. Completion tokens rise at every K > 1 (the `{id, result}` wrapper). These are estimates; the live sweep measures real ones.
- **`REPORT.md`:** a skeleton with the sections the PDF asks for (method, setup, metrics, sweep results, fallback rate, where accuracy falls, threats, reproduction). Live-sweep numbers are placeholders.
- **Live sweep:** planned here and run in Step 5b (below): `jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls 1471 --out bench/batching/results/sweep-live` (with `--out`, an interrupted sweep resumes; without it each live call writes a new timestamped directory).
  - It makes 1470 calls plus 1 calibration call on claude-cc/haiku, plus retries and fallbacks.
  - Per program: K = 1: 375, K = 2: 190, K = 4: 100, K = 8: 55, all: 15.

## Step 5b as built (live sweep)

- **Approved by the user** ("PR 9 is merged do the full sweep") on 2026-12-01. Branch `chris-step-5b-live-sweep`. The run is logged in `SPENDING.md`.
- **The run:**
  - **Two parts, one results directory** (`results/sweep-live/`). First 2 cells plus calibration in the foreground (16 s) to check the live path; then the other 148 cells, resumed in the background (27 min 18 s).
  - **Environment:** Claude Code's session variables (`CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`, `CLAUDE_EFFORT`) and `ANTHROPIC_API_KEY` were unset, so the `claude -p` subprocesses ran as plain CLI calls on the Max login.
- **Totals:**
  - 150 runs; 1,620 calls (750 per-item, 720 batched, 150 fallback) plus 2 calibration calls;
  - 0 call errors and 0 worker errors;
  - 1.61M prompt tokens (88% cache read) and 0.35M completion tokens. API-equivalent ≈ $0.22.
- **Results:** `REPORT.md` §1–§8, `results/sweep-live/analysis.md`, `summary.md` and the two figures. In short:
  - **Calls** fall to 0.29 per item.
  - **Prompt tokens, adjusted** (overhead subtracted): break-even at K = 2, −65% to −68% at K = all.
  - **Completion tokens** rise 3–12×.
  - **Latency:** no gain, because per-item calls already run 16 at a time.
  - **Accuracy** falls at K = 2 for field_extract (3 items in 250) and at K = all for review_sentiment (2 blank 50-item chunks). See Findings 8–10.
- **New tool:** `tools/live_analysis_py.py` writes `analysis.md`.
  - It classifies every item by what the verifier saw. Its answer extraction mirrors `run_one.jac` `extract_answer`, and it reports any item where the two disagree (0 in this sweep).
  - It reads the per-run JSONs in `results/sweep-live/runs/`. They stay local and gitignored, as for the dry sweep (772 KB); each run's outputs are also in its workdir in the local run cache (`outputs.json`), and `obs.jsonl` there keeps the first 600 characters of every reply.
- **Plot fix:** `plots_py.py` now alternates label sides in left-to-right order, not K order. Two live panels had overlapping labels. The dry figures were re-rendered with the fix.

## Step 6 as built (answers, not reports of the work)

- **Why this step** (approved by the user on 2026-12-02: "do fixes 1 and 2 as step 6"):
  - Finding 8 is the one accuracy problem the Step 5b sweep found that the design does not already repair. The per-item checks (`missing` / `duplicate` / `ill_typed`, whole-chunk errors) catch replies that are absent or malformed. They pass a reply that has the right ids and non-empty text but no answer. Every such item stays wrong.
  - It caused 108 of the 115 wrong items, so it, not the batch size as such, set where accuracy "falls" in REPORT §7.
  - It cannot be fixed by a stronger output schema on the Max route: claude-cc drops `response_format` (Finding 4), so the prompt is the only lever, and a prompt alone guarantees nothing. Hence two fixes: one that removes the likely cause, and a check that catches the worst form of the symptom if it remains.
- **Fix 1: the batch `sem` asks for the answer** (`batching.jac` `BATCH_SEM_RULES`).
  - Removed: "give a short result of what you did and where any output landed", copied in Step 2 from the per-item worker so batched and per-item results would have the same shape.
  - Added: "Each item's result is the answer its sub-task asks for, in exactly the form the sub-task asks for: give the answer itself, never a description of what you did, how you did it or where an output went."
  - The result field's `sem` now reads "The answer for that item alone, in the form its sub-task asks for; never a description of the work." (was "The result for that item alone.").
  - **Why it is safe to depart from the per-item wording:** that sentence exists for tool-using workers that write files. A batched worker never has tools (the analysis rejects `has_tools`), so for it the answer is the only output.
  - **The per-item worker's `sem` is unchanged,** so K = 1, the per-item fallback and the batching-off module (byte-identical, `golden.jac` 13/13) are untouched.
- **Fix 2: the identical-answer check** (emitted `_batch_norm`, `_batch_uniform_min`, `_batch_check`; suspects listed by `_batch_validate`).
  - **When:** a chunk whose valid answers are all the same after normalising case, spacing and edge punctuation, with at least `SIGIL_BATCH_UNIFORM_MIN` of them (default 3; `0`/`off` disables; a set value below 2 counts as 2).
  - **What:** its first valid item is re-run through the per-item launcher, all such checks concurrently, after the batch phase and before the fallback phase.
    - The per-item answer agrees: the chunk's answers stand. Log reason `uniform_checked`, naming the one checked item (one extra call).
    - It disagrees, or the re-run failed: every valid item of the chunk is re-run. Log reason `uniform`, naming all of them (the checked one already ran; the rest join the fallback phase).
  - **Accounting:** checked items count as re-runs (`fallback_calls`, `items_rerun`, `by_reason`), so "every re-run item is named by exactly one fallback record" still holds, and the scenario asserts it.
  - **Why the minimum is 3, and why the check re-runs one item first:** identical answers are often correct (a run of positive reviews). Re-running every such chunk would cost K calls per chunk; the check costs one call per chunk when the answers are right, and K when they are not. At 2, every pair of equal labels would pay that one call (about a third of K = 2 chunks on 3 balanced labels, more on skewed data). In the Step 5b sweep the all-identical replies came in 50-item chunks (a 5-item chunk of reports had varied wording, which this check does not catch).
  - **What it does not catch:** varied reports ("Extracted the customer's email from the record. Output returned inline." with a different wording per item), and chunks below the minimum. Fix 1 is the answer to those.
- **New test data:** `fixtures/data-runs/review_sentiment.json`, the same 50 reviews sorted by label. The original data never puts the same label in a chunk of 3 or more (it was ordered to keep every prefix balanced), so it cannot show what the check costs when identical answers are correct. Sorted, 15 of 20 K = 4 chunks and 7 of 11 K = 8 chunks (summed over the three sizes), and the 5-item K = all chunk, are genuinely uniform.
- **Tests:**
  - `src/batching_tests.jac`: the batch `sem` carries the answer instruction and not the report sentence, while the per-item `sem` still does; the fan-out runs validate → check → fallback → merge in that order; the runtime helpers are emitted. 25 passed.
  - `scenarios/batch_fallback.jac`: five new cases (canned replies at the default minimum, at 2, with the check off; canned replies with a missing result; correct identical answers), each checking the outputs, calls per slot, log records and `_BATCH_STATS`.
  - Dry sweep on the sorted data (`results/sweep-dry-runs/`): pass rate 1.0 everywhere; the checks add exactly the expected calls (K = 4: 13 → 23 at 50 items; K = 8: 7 → 11; K = all at 5 items: 1 → 2).
- **Not done here:** the live re-run. It needs approval (see the PR); REPORT §10 says what it should show.

## Step 6b as built (live re-run)

- **Approved by the user** ("merged run it") on 2026-12-02. Branch `chris-step-6b-live-rerun`. Logged in `SPENDING.md`.
- **The run, three parts:**
  - a 6-cell check in the foreground (both programs, 5 items, K = 1/4/all, 1 run; 25 calls, 16 of them planned and 9 fallbacks, + 1 calibration, 55 s), into `results/sweep-live-step6/`;
  - the other 144 cells of the original data, resumed into the same directory (23 min 14 s);
  - review_sentiment on the sorted data into `results/sweep-live-runs/` (75 cells, 14 min 4 s).
  - Same environment as Step 5b: Claude Code's session variables and `ANTHROPIC_API_KEY` unset.
- **Totals:** 3,462 calls (2,162 + 1,297 in runs, 3 calibration), 0 errors. Above the ~2,500 estimate because of Finding 11's fallbacks: 692 items re-run on the original data (664 `ill_typed`, 28 `parse_error`), and 488 re-runs (476 + 12) plus 74 identical-answer checks on the sorted data. The sweep's `--max-calls` guard counts planned calls only, not fallbacks.
- **Results:** REPORT §10.5–§10.7. Fix 1 removed the reports (115 → 0 wrong batched answers; 1 wrong item through a per-item re-run); Fix 2 never fired on the original data and cost 74 agreeing checks on the sorted data (of 115 uniform chunks; 41 failed validation first or were not uniform); more replies now drop `result` (Finding 11).
- **New tool:** `tools/raw_replies_py.py <sweep_dir>` writes `raw_replies.md`: the shape of each batched reply per program and K, the shape behind each whole-chunk `ill_typed` event, and reply characters against completion tokens. It reads the run logs from the local cache, which is not committed; for Step 5b they were still there. A reply in a ```` ```json ```` fence is read inside the fence, so its count of batched replies matches `_BATCH_STATS` in every run of these sweeps.
- **Audit:** at the user's request, two independent reviews recomputed every figure in REPORT §1–§10, NOTES Findings 8–11 and SPENDING from the raw files. Corrections folded in: the overhead is 679 tokens, not 677; a few counts, ranges and over-strong statements in REPORT §1–§8; the Step 5b `no_answer` items did carry their answers (Finding 8); the one Step 6 wrong item came from a per-item re-run; 8 of the 9 Step 6 parse errors were fences, not 9; the 6-cell check made 25 calls, not 16.
- **Plot fix:** `plots_py.py` places each label on whichever side (above/below) is free of other labels, between two layout passes so the panels make room for labels near their right edge. The position-alternating rule from 5b collided when a dot at another height sat between two neighbours (a sorted-data panel), and an intermediate version that moved edge labels left of their dot collided too. All ten figures were re-rendered and checked by eye.

## Step 7 as built (Finding 11: explicit keys + parse-error recovery)

- **Option A (`055d0b2`): explicit keys and plain JSON in `BATCH_SEM_RULES`** (`src/compiler/mechanical/batching.jac`).
  - Added to `BATCH_SEM_RULES`: *"Put each item's answer in the exact field named 'result' alongside its integer 'id', and use no other keys (never rename 'result' to 'label', 'sentiment', 'email', etc.). Return plain JSON with no markdown code fences."*
  - Added regression phrase assertions in `src/batching_tests.jac`.
  - Per-item worker `sem` and batching-off output are untouched.
- **Option B (`643b758`): deterministic parse-error recovery** (`src/compiler/mechanical/batching.jac`: `_batch_recover_rows`, hooked into `emit_batch_sib`).
  - On `OutputConversionError`, reads `e.raw_output`, strips leading/trailing markdown code fences (```` ```json ... ``` ````), parses JSON, and unwraps bare JSON arrays, `schema_object_wrapper`, or any single list-valued wrapper key (such as `results`).
  - Reconstructs `list[<X>BatchResult]` (defaulting non-int `id` to `-1` and non-str `result` to `""`) and leaves `self.ok = True`, so recovered chunks still pass through full `_batch_validate` and `_batch_check`.
  - Genuinely unparseable prose, truncated JSON, and non-conversion errors return `None` and fall through to the existing `parse_error` / `truncated` / `call_error` fallback path unchanged.
  - Added 3 mock recovery modes in `src/compiler/mechanical/scenarios/batch_fallback.jac` (`fenced_json`, `wrapper_results`, `fenced_missing`) and emission assertions in `src/batching_tests.jac`.
- **Not done yet:** a live re-run to measure how much Option A reduces the 93 `no-result` fallbacks on real model replies. Done in Step 7b (below).

## Step 7b as built (follow-up to PR #13, live re-run)

- **Requested by the user** after PR #13 merged ("fix these yourself and then do a live run"), 2026-12-14. Branch `chris-step-7b-finding11-live`. The review points it addresses:
  1. **Recovery was silent.** The chunk walker now keeps how it was recovered (`has recovered: str`: `fence`, `wrapper:<key>`, `bare_list`, joined by `+`, or `retyped` for well-formed JSON that did not convert). `_batch_validate` logs `{"event": "recovered", node, chunk, k, chunk_size, ids, how}`. `_batch_merge` adds `recovered_chunks`/`recovered_items` to `_BATCH_STATS` and `recovered_chunks` to the summary record. `run_one` keeps `recovered_events`, and `live_analysis_py.py` §4 has a "chunks recovered" column (0 for runs from before Step 7b).
  2. **The key rule named the fixtures' keys** (`'label'`, `'sentiment'`, `'email'`). It now reads "never rename 'result' or put the answer under a key of your own", and a test asserts that none of those words is in `BATCH_SEM_RULES`.
  3. **Stale committed outputs**, regenerated: `results/review_sentiment.batched-vs-unbatched.diff` (from Step 3) and `results/dryrun-batch-k4/` (from Step 4), and `results/sweep-dry/` and `results/sweep-dry-runs/` (from Step 6b), whose batched prompt-token estimates depend on the batch prompt. In all 225 dry cells the calls, accuracy and fallbacks are unchanged and the K = 1 prompt estimates are identical; the batched prompt-token estimates moved (the new rule's length per batched call), and latency moved in every row, as it does on any re-run.
  4. **Recovery edge cases.** The JSON is read between the first fence and the next one, after any language tag, so prose around the fence and a one-line fence are handled. An id given as a digit string or a whole float is read as that int, matching byLLM's lax pydantic conversion.
- **Tests (no model calls):** `batch_fallback.jac` has 4 new modes (`fenced_prose`, `fenced_inline`, `fenced_str_ids`, `fenced_renamed`; 17 in all, 22 after the pre-submission audit), and every mode now checks the recovered records, both counters and the summary field. `fenced_renamed` (the Step 6b reply shape: fenced, answer under `label`) is recovered and then fails validation as `ill_typed` for every item, as it should. `src/batching_tests.jac` 25 passed, lowering and report suites 63 passed, bench tool tests 13 passed, 5 scenarios ok, golden byte-identical for 13 programs.
- **Replay check before the run:** the recovery logic, run over 15 live replies kept in the run cache from 2026-12-02 (13 fenced, 1 under a `results` wrapper, and 1 bare list that byLLM had already converted), recovers all of them. The 9 from the main Step 6b sweep (28 items) all become valid rows. 2 from the sorted-data sweep use `sentiment` and still fall back, correctly.
- **The live run** (approved by the user in the same message; `SPENDING.md`):
  - **Scope:** batched cells only (K = 2, 4, 8, all) of the Step 6b main sweep, `results/sweep-live-step7/`. The 30 K = 1 rows and their run JSONs were copied from `results/sweep-live-step6/`: Steps 7/7b do not change the per-item path, and the sweep skips cells already in its CSV.
  - **Two parts, one directory:** an 8-cell check at 5 items (`--sizes 5 --runs 1 --max-calls 15`, 14 calls + 1 calibration, 2 min 50 s including compile), then the other 112 cells (`--max-calls 707`, 706 calls + 1 calibration, 12 min 38 s).
  - **Totals:** 722 calls, 0 errors, 0 fallbacks: exactly the planned count.
- **Results:** REPORT §11. 720/720 replies in the declared shape, 0 `parse_error`, 1 recovered chunk, 0 items re-run, accuracy 1.0 in all 120 batched runs, calls per run exactly ⌈N/K⌉. review_sentiment at K = all went from 41.0 calls per run at 50 items to 1.
- **Not done:** the sorted-data sweep. A same-day control with the Step 6 prompt, which would separate the prompt's effect from model drift, is out of scope.

## Pre-submission audit (Step 7b)

Before submission, four independent reviews re-checked the project, and the full offline suite was re-run:
- every Step 5b number, recomputed from the raw run files;
- every Step 6–7b number, and the PR description;
- the code against its documentation;
- the paper's Implementation Details section, the demo script and the figures.

No headline result changed. What they found and what was done:

- **Runtime fixes.** No recorded run took any of these paths: no live run logged `truncated` or set K ≤ 0, and no reply in the run cache holds a ``` inside an answer.
  1. **A tool named like a runtime helper broke the batched build.** A tool `batch_merge` lowers to a wrapper `_batch_merge`, which the batched module also defines.
     - `name_collision` now covers every name the batching runtime defines (`batch_runtime_names()`, read from the emitted runtime itself), plus each node's chunk launcher.
     - Test: `src/batching_tests.jac`.
  2. **`truncated` vs `parse_error`.** The old rule was: the raw reply starts with `{`/`[` and does not end with `}`/`]`.
     - It logged a complete JSON reply followed by prose as `truncated`, and a cut-off fenced reply as `parse_error`.
     - A reply is now `truncated` when its JSON, read from its first `{` or `[`, runs out of input before it closes.
     - Only the logged reason changes: those items fell back either way.
     - Scenario modes: `truncated_brace`, `truncated_fenced`, `json_then_prose`.
  3. **`SIGIL_BATCH_K=0` or a negative value was ignored.** The IR's k applied, although the comment said "1 or less runs the per-item path".
     - It now runs per-item, and the eval runner's call estimate agrees.
     - `batch_fanout.jac` checks 0, −2 and +5, plus three values that are not whole numbers.
  4. **A superscript digit crashed the run.** `"²".isdigit()` is true, but `int("²")` fails. The K parser, the identical-answer minimum, the budget cap and recovery now use `isdecimal()`.
  5. **Recovery and triple backticks.** A ``` inside an answer ended the fence early, or was taken for a fence in an unfenced reply.
     - Recovery now reads a reply that parses whole as it is; otherwise it tries each closing fence in turn.
     - Scenario modes: `fenced_backticks`, `wrapper_backticks`.

  The fallback scenario now has 22 modes, including 9 parse recoveries. Against the old runtime, it fails at `truncated_brace`, and `batch_fanout.jac` fails at K = 0.
- **Bench tool fixes:**
  - **`sweep.jac` scored a failed cell as accuracy 1.0.** A cell whose child process failed was recorded that way; no committed sweep has such a row, since every row is scored against gold.
    - Such a cell is now not recorded, so the next run retries it, and the sweep exits 1.
    - A sweep also refuses to resume a CSV of the other mode (dry or live).
  - **`raw_replies_py.py` found no runs for `sweep-live-step7`.** Its run-cache workdirs name the temporary worktree the sweep ran in.
    - Workdirs are now also matched by the trailing `results/<sweep>/runs` path.
    - A fence after prose is read the way the runtime reads it.
    - All four `raw_replies.md` files regenerate byte-identically.
  - **`run_one.jac` lost the `SIGIL_BATCH` flag.** It wrote the key `batch` twice; the flag is now `batch_flag`.
- **Regenerated:**
  - `analysis.md` for `sweep-live`, `sweep-live-step6` and `sweep-live-runs`: this adds the "chunks recovered" column (all 0); no number changes.
  - `results/dryrun/` and `results/dryrun-batch-k4/`: they gain the `batch_flag` key (and `results/dryrun/` the Step 7b `recovered_events` field), and the batched module hash changes. Calls, outputs and token estimates are identical.
  - The batched-vs-unbatched diff, which now shows the new runtime.
  - Not regenerated: `sweep-dry/` and `sweep-dry-runs/`. Re-run just before these fixes, they changed only in their latency column. The fixes do not touch the batched prompt: the K = 4 dry run's token estimates are identical. `extract_concurrency.txt` regenerates unchanged.
- **Corrected text:**
  - The Step 7b API-equivalent cost is ≈ $0.15 ($0.1546), not $0.16.
  - REPORT §9 now lists the commands that produced each committed directory, and says how to re-run one: a complete directory resumes to nothing.
  - Stale or wrong statements were corrected in REPORT §1, §4, §5, §10 and §11, in NOTES, in README and in `skill-compilation.md`. The PR lists them.
- **Offline suite at the audit commit**, run under CI's env with a temporary `SIGIL_HOME`:
  - CI line: 504 passed;
  - AI compiler: 236 passed;
  - the 7 AI scenarios and the 5 batching scenarios: all ok;
  - mechanical annexes: 36 passed, plus the 2 known errors (Finding 2);
  - bench tools: 13 passed;
  - golden: 13/13 byte-identical;
  - chat smoke: ok.

  Two sweep probes also behaved as intended:
  - with a child that always fails, no cell is recorded and the sweep exits 1;
  - `--live` onto the dry `sweep-dry/` CSV is refused.

## Bench layout

See `README.md`. `fixtures/` holds the dev programs and their data, `golden/flag_off.json` the flag-off hashes, `tools/` the report, golden, mock and runner tools, and `results/` the committed outputs.

## Open questions

1. ~~Fix the fan-out bug first?~~ Done in Step 0c. The upstream issue is drafted (`upstream-issue-fanout-binding.md` in the PR); no reply is expected, so the project does not wait on it.
2. ~~Where do the tests go?~~ `src/batching_tests.jac` plus `src/compiler/mechanical/scenarios/`, both in CI. `golden.test.jac` stays out of CI on purpose: its hashes are tied to the recording toolchain (jac/Python/PyYAML), and CI's Python may differ.
3. ~~Departures~~: `truncated` is reported after all (Step 4); the batch `sem` without the "ONE parallel worker" sentence stands (Step 2).
4. Which group is the parallelization group, and on which branch? They lower the same `PARALLEL` and are affected by Finding 1.
5. Where is the course staff's frozen program set (needed in Step 5)? Still unknown: the live sweep covers the two development fixtures only.
6. ~~Fix the descriptive-answer failure mode (Finding 8)?~~ Yes: (a) and (b) in Step 6. Fix 1 is confirmed live in 6b. Fix 2's cost was measured live; its catching of canned chunks is shown only by the mock scenarios, since no canned chunk occurred live. (c), program-supplied answer checks, is not planned: it needs a new IR field.
7. ~~Step 7 for Finding 11?~~ Done: (a) and (b) in PR #13, the follow-up and live re-run in Step 7b (REPORT §11). A same-day control of the Step 6 prompt, to rule out model drift, is out of scope.
