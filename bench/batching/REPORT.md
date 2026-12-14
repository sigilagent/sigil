# Batching LLM calls in AG-IR loops: report

> **Status: live sweep done (2026-12-01).**
> - **Sources:** the numbers below come from `results/sweep-live/`:
>   - `summary.md`: means per cell;
>   - `analysis.md`: relative costs, item kinds, fallbacks, every wrong output;
>   - the two figures.
> - **Still open:** the course's frozen program set (§3); only the two development fixtures were swept.
> - **Step 6 (2026-12-02):** the main failure this sweep found (§8, §10.1) is addressed by a reworded batch prompt and an identical-answer check (§10). Sections 1–9 describe the Step 5b code and stay as the "before" numbers.
> - **Step 6 live re-run (2026-12-02, §10.5–§10.7):** wrong batched answers fell from 115 to 0 in 3,000, and the descriptive answers are gone; 1 item ended wrong, through a per-item re-run. But more batched replies now put the answer under a key of their own (`label`, `sentiment`, `email`) instead of `result`. Validation catches those and re-runs them per item, so accuracy holds while the calls saved shrink: at review_sentiment K = all, 4 of 5 runs at 50 items and all 5 at 20 items used more calls than K = 1. Results: `results/sweep-live-step6/` (original data) and `results/sweep-live-runs/` (sorted data).
> - **Step 7 and 7b live re-run (2026-12-14, §11):** with the batch prompt naming the `result` field and parse recovery in place, every one of 720 batched replies used the declared shape (Step 6: 93 did not), no chunk failed, and no item was re-run (Step 6: 692). Accuracy was 1.0 in every run (Step 6b: one run at 0.98). Only the batched cells were re-run; K = 1 is reused from Step 6b. Results: `results/sweep-live-step7/`.
> - **Audit (2026-12-02):** every figure in this report was recomputed from the raw run files by two independent reviews; the corrections are folded in (the per-call overhead is 679 tokens, not 677; the Step 5b "no answer" items whose replies the logs hold carried their answers, under a key of the model's own, §10.6).

## 1. Summary
The pass packs the independent per-item LLM calls of a list-driven `PARALLEL` into batched calls of K items. It validates every batched answer and re-runs only the failed items through the original per-item worker.

On two synthetic fixtures, at 5/20/50 items with 5 runs per cell on claude-cc/haiku (1,620 live calls):
- **Calls:** at 50 items, batching cut the mean calls per run from 50 to 25–27 at K = 2, 15–18 at K = 4, 9–15 at K = 8 and 1 at K = all, fallbacks included.
- **Prompt tokens:** at 50 items, with the fixed per-call overhead subtracted, prompt tokens changed by +1% to +11% at K = 2 and fell 21–29% at K = 4, 34–45% at K = 8 and 65–68% at K = all.
- **Completion tokens:** they grew 3–12× at 50 items (up to 17× at 5 items). Output costs 5× input on Haiku, so in dollars no batched setting broke even: at 50 items, on overhead-adjusted tokens at list prices, every K cost more than K = 1 (+25% / +42% at K = all, up to +333% at K = 2).
- **Latency:** wall-clock latency did not improve (−2% to +50% at 50 items), because the per-item calls already run 16 at a time.

Validation caught 150 bad items, almost all empty results, and re-ran all 150 with no failures (one more stray result id was logged, not re-run). Accuracy held at 1.0 at K = 1 (750 items) and at K = 2–8 for sentiment. Field extraction lost up to 4 items in a few 50-item runs, plus one 5-item chunk that came back without answers.

The main accuracy risk is a failure mode validation cannot see. A batched call sometimes returns a description of the work for every item ("Classified sentiment; output returned inline.") as the items' results. (The run logs later showed that the answers were usually in those replies, under a field the model named itself, `label`, `sentiment` or `email`, which conversion drops; §10.6.) This is why accuracy falls at **K = all for review_sentiment** (2 of 5 runs scored 0 at 50 items). Under the summary rule, **field_extract falls at K = 2**, on 3 wrong items in 250.

## 2. Method
A compiler pass in SIGIL's mechanical back-end (LOWER) that batches the independent per-item LLM calls of a list-driven `PARALLEL`.

1. **Detection** (`src/compiler/mechanical/concurrency.jac`: `batch_candidates`, `annotate_batch`). A `PARALLEL` is a candidate when:
   - its fan-out source is a list-typed read carry, resolved by the lowering's own rule;
   - its worker has no autonomy tools;
   - G6_PAR reports no false parallelism on it;
   - its write carry has an exact batched join (text, list, `any` or none);
   - its generated names don't collide.

   The decision is recorded on the instruction as `batch:` (AIS §12.2: other implementations ignore it). It is reported as an advisory `G6_PAR-BATCH` line and never as a finding.
2. **Batched slot** (`batching.jac`: `emit_batch_slot`). `<node>_batch_worker(items: list[<X>BatchItem]) -> list[<X>BatchResult]`, where each item and result carries an integer `id`.
   - Its `sem` is the node's `doc` plus the batching rules.
   - Its output budget is `min(K × (per_item + 24) + 64, cap)`, evaluated per call.
   - It gets one attempt (`max_output_retries=0`).
3. **Lowering** (`emit_batch_fanout`, `emit_batch_sib`). The list is split into chunks of K, and the batched slot is called once per chunk, concurrently (`flow`/`wait` through a launcher function; chunks cross `flow` as JSON strings). The results are put back in item order by id, and the carry is written with the same join as the per-item path. K = 1 runs the original per-item path.
4. **Validation and fallback** (`_batch_validate`, `_batch_merge`). An item is valid only if exactly one result carries its id and that result is non-empty.
   - Per-item failures are `missing`, `duplicate` and `ill_typed`; `unknown_id` is logged only.
   - Whole-chunk failures are `call_error`, `truncated` and `parse_error`.
   - Only the failed items are re-run through the original per-item worker, after the batch phase. Every fallback is logged (`SIGIL_BATCH_LOG`).
5. **Switches.** `SIGIL_BATCH=1` (compile time). `SIGIL_BATCH_K=<n>|all`, `SIGIL_BATCH_LOG` and `SIGIL_BATCH_MAX_TOKENS` (run time). With `SIGIL_BATCH` unset, the lowering is byte-identical to the unbatched compiler (`bench/batching/golden/`).

Also found and fixed on the way (Step 0c): the existing `PARALLEL` fan-out handed most siblings the **last** item once the list was longer than the thread pool (50 items → 17 distinct worker inputs). Without the fix, the K = 1 baseline at 20/50 items would have been wrong.

## 3. Setup
- **Programs.**
  - Development fixtures: `review_sentiment` (label sentiment), `field_extract` (extract the customer's email; 19 of 50 records also contain a company address as a distractor).
  - Course programs with a list-driven `PARALLEL`: **not swept**. The frozen set's path is still unknown; the sweep takes any directory (`sweep.jac -- --programs <dir> --data-dir <dir>`).
- **Data.** 50 hand-written synthetic items per fixture, with gold answers. Sizes 5/20/50 are prefixes.
- **Model.** `claude-cc/haiku` on Claude Max (20x plan, extra usage off) through Claude Code 2.1.333.
  - **How a call is made:** `claude -p --model haiku` with a one-turn `sigil-slot` agent persona that replaces Claude Code's default system prompt. The resolved model id is not recorded.
  - **Fixed per-call overhead:** 679 prompt tokens, 677 of them served from cache and 2 uncached (measured with `--calibrate`). "Adjusted" numbers subtract 679 per call.
  - **Ignored settings:** the route ignores `max_tokens` and `response_format`, so the result schema reaches the model only through the prompt.
- **Grid.** K ∈ {1 (baseline), 2, 4, 8, all} × sizes {5, 20, 50} × 5 runs per cell: 150 runs.
  - At 5 items, K = 8 and K = all are the same configuration (one chunk of 5).
- **Concurrency.** Per-item siblings and batched chunks both run on jac's thread pool of 16 (12 CPUs).
- **Machine and date.** 12 CPUs; jac 0.40.2; Python 3.14; plots with the system python3 and matplotlib 3.10.7. Run on 2026-12-01, 22:51–23:19 EST.
- **Command.** `jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls 1471 --out bench/batching/results/sweep-live`. The first 2 cells ran first as a check, and the sweep resumed from them; see `SPENDING.md`.

## 4. Metrics
| metric | definition |
|---|---|
| model calls | calls recorded per run (live: `sigil_observe`, one record per attempt; dry: mock count) |
| latency | wall clock of the program's `run()` |
| prompt / completion tokens | sums over the run's calls (live: provider-reported; dry: estimates over the messages **and** the `response_format` schema) |
| prompt tokens, adjusted | prompt tokens − calls × the calibrated per-call overhead (claude-cc only; 679 tokens in this sweep) |
| accuracy (pass rate) | share of items whose output matches gold under the fixture's verifier. Sentiment: the first label word in the output. Email: the first email address in the output, lowercased. Programs without gold are scored against the K = 1 output of the same run (normalized equality, `sweep.jac` `norm`) |
| fallback rate | items re-run per-item ÷ items batched |
| items re-run | items that failed validation and went through the per-item worker; from Step 6 on, also the one item re-run to check a chunk of identical answers (`uniform_checked`), even when the chunk then stood |
| item kind (`analysis.md`) | `bare` (exactly the answer), `wordy` (answer inside other text), `answer_not_first` (the answer is there but another candidate comes first), `no_answer` (no candidate at all), `wrong_answer` |

## 5. Sweep results
The full per-cell tables are in `results/sweep-live/summary.md` (raw) and `analysis.md` §2 (relative to K = 1, preamble-adjusted). Figures:
- `results/sweep-live/tokens_vs_accuracy.png`: raw prompt + completion tokens per run;
- `results/sweep-live/latency_vs_accuracy.png`.

At 50 items (means over 5 runs; Δ against K = 1). Where two figures are given as "a / b", they are field_extract / review_sentiment:

| program | K | calls | Δ prompt, raw | Δ prompt, adjusted | × completion | Δ total tokens, raw | Δ total, adjusted | Δ latency | pass rate |
|---|---|---|---|---|---|---|---|---|---|
| field_extract | 1 | 50 | — | — | 1.0 | — | — | — | 1.000 |
| | 2 | 25.0 | −39% | +1% | 11.2 | −16% | +91% | +32% | 0.988 |
| | 4 | 14.6 | −61% | −29% | 7.5 | −46% | +31% | +6% | 0.984 |
| | 8 | 8.6 | −74% | −45% | 5.4 | −63% | −2% | −2% | 0.988 |
| | all | 1.0 | −91% | −65% | 3.1 | −84% | −41% | +12% | 1.000 |
| review_sentiment | 1 | 50 | — | — | 1.0 | — | — | — | 1.000 |
| | 2 | 27.0 | −35% | +11% | 11.5 | −18% | +94% | +50% | 1.000 |
| | 4 | 17.8 | −56% | −21% | 7.0 | −46% | +28% | +40% | 1.000 |
| | 8 | 15.0 | −63% | −34% | 5.2 | −55% | +3% | +30% | 1.000 |
| | all | 1.0 | −92% | −68% | 4.0 | −86% | −39% | +11% | 0.600 |

"Raw" includes the 679-token per-call overhead, which is what this route actually consumes. "Adjusted" removes it, which is closer to what the program itself sends.

### 5.1 Calls
- **Without fallbacks**, calls follow ceil(N/K) exactly, as in the dry sweep. Fallbacks add one call per re-run item: at 50 items, field_extract K = 8 averaged 8.6 calls against 7 planned, and review_sentiment K = 8 averaged 15.0 against 7.
- **Over the whole sweep**, the four batched settings handled 3,000 items with 870 calls: 720 batched plus 150 fallback, or 0.29 calls per item, against 1.0 at K = 1.

### 5.2 Tokens
- **Prompt.**
  - **Raw:** each saved call saves its 679-token overhead, so raw prompt tokens fall at every K > 1 and every size. At 50 items: −35% to −39% at K = 2, −91% / −92% at K = all.
  - **Adjusted:** without that overhead, K = 2 is break-even or slightly worse (+1% / +11%). Each batched call repeats the node's `doc` plus the longer batching rules, and two items can't amortize them. At 20 and 50 items, savings start at K = 4. At 50 items they reach −65% / −68% at K = all; at 20 items K = all saves −60% / −23%, because 2 of review_sentiment's five 20-item runs at K = all re-ran all 20 items per item (40 re-runs) (at 5 items, review_sentiment's K = 4 is still +7%).
  - **Against the Step 5 dry estimates** (+54% to +70% at K = 2; `results/sweep-dry/` was regenerated in Step 7b, whose longer batch prompt raises them to +85% / +108%): the dry sweep counted the ~177-token `response_format` schema on every batched call. claude-cc does not send that schema, so the live batched calls are cheaper. On an API that enforces structured output, the dry estimates are the better guide.
- **Completion** grows at every K > 1: at 50 items, ×11–12 at K = 2, falling to ×3–4 at K = all.
  - A per-item call writes about 14–19 tokens. A batched call at K = 2 writes about 310–425 tokens for two items (review_sentiment / field_extract), far more than two `{id, result}` entries of a few dozen tokens each.
  - Assuming a fixed cost per batched call plus a cost per item, the 50-item field_extract calls give roughly **330 tokens per batched call plus 50 per item** (least squares over its 230 batched calls: 331 + 52.6 per item). The 50 per item fits the wrapper plus the longer "wordy" answers (§5.4).
  - Where the fixed ~330 comes from is **not verified**. The run logs keep the first 600 characters of each reply (found after this section was written; §10.6): batched replies average 0.77 characters per completion token, where JSON text is usually 3–4, so most counted output is not in the reply text. A likely source is the model's own reasoning, which the provider counts as output.
- **Net, adjusted:** total tokens break even around K = 8 (−2% / +3%), and batching clearly saves only at K = all (−41% / −39%). Below that, the extra completion tokens outweigh the prompt savings. Output is priced 5× input on Haiku, so in dollars no tested K breaks even: at list prices on adjusted tokens, every batched setting at 50 items costs more than K = 1, from +25% / +42% at K = all to +333% / +325% at K = 2.

### 5.3 Latency
Batching does not make these programs faster.
- **Why K = 1 is already fast:** the per-item calls run in parallel 16 at a time, each about 2–2.7 s. So K = 1 takes about 2–3 s at 5 items and 9 s at 50 items.
- **Why batched calls are slow:** they take longer each, because they generate many more output tokens.
- **At 5 items,** batching is 2–3× slower: +102% to +192%.
- **At 50 items,** it ranges from −2% to +50%. K = all comes close to K = 1 (+12% / +11%), because one long call replaces about four waves of short ones.
- **Where batching could help:** with less parallelism (a rate-limited API, a smaller pool) or with more items than the pool can absorb in a few waves. Neither was measured.

### 5.4 Accuracy
- **Baseline:** K = 1 scored 1.0 on all 750 items.
- **Batched, strict (as scored):**
  - field_extract: 0.992 at K = 2, 0.989 at K = 4, 0.979 at K = 8, 1.0 at K = all;
  - review_sentiment: 1.0 at K = 2–8, 0.733 at K = all.

Item kinds (`analysis.md` §3) separate the causes:
- **`no_answer`: the item's `result` holds a description of the work instead of the answer.** 108 of the 115 wrong items are this kind. (Where the reply is visible in the run logs, the answer was there under a key of the model's own, which conversion drops; §10.6.)
  - In 3 chunks every item came back this way: two review_sentiment K = all chunks of 50, each with one shared string ("Classified sentiment; no output file written.", "Classified sentiment; output returned inline."), and one field_extract chunk of 5 with four different wordings (for example "Extracted customer email; returned inline in schema_object_wrapper.").
  - The 3 field_extract `wrong_answer` items are the same failure. Each names only the company address it says it ignored, never the customer's address.
- **`answer_not_first`: the answer is present, but the verifier reads a different email first** ("…ignoring refunds@shopwell.com: emma.johansson@spray.se"). There are 4 such items, all field_extract at K = 2 and K = 8. Counting them as correct raises field_extract to 0.995 at K = 2 and 0.987 at K = 8.
- **`wordy`: correct, but wrapped in a description.** None at K = 1; 28%–65% of items at K > 1. This is the same tendency as `no_answer`, at a stage where the answer survives.

## 6. Fallback rate
From `analysis.md` §4, over all sizes and runs (375 items per program and K):

| program | K | fallback events | ids by reason | items re-run | re-runs failed | fallback ÷ batched calls |
|---|---|---|---|---|---|---|
| field_extract | 2 | 0 | — | 0 | 0 | 0% |
| | 4 | 3 | `ill_typed` 8, `parse_error` 4 (one chunk) | 12 | 0 | 12% |
| | 8 | 1 | `ill_typed` 8 | 8 | 0 | 15% |
| | all | 0 | — | 0 | 0 | 0% |
| review_sentiment | 2 | 6 | `ill_typed` 12 | 12 | 0 | 6% |
| | 4 | 10 | `ill_typed` 32, `missing` 1, `unknown_id` 1 (logged only) | 33 | 0 | 33% |
| | 8 | 5 | `ill_typed` 40 | 40 | 0 | 73% |
| | all | 3 | `ill_typed` 45 | 45 | 0 | 300% |

- **Rates:** the fallback rate is 0–3% of items for field_extract and 3–12% for review_sentiment.
- **Reasons:** 145 of the 151 ids named in fallback events are `ill_typed`, all of them in whole chunks whose results came back empty. (The 151 include one `unknown_id`, which is logged and re-runs nothing; 150 items were re-run.) No `call_error`, `duplicate` or `truncated` occurred (claude-cc doesn't enforce `max_tokens`, so truncation can't occur on this route).
- **Every re-run produced a correct answer.** 22 of the 23 runs with fallbacks scored 1.0; the other (field_extract, 50 items, K = 4, run 4: 0.92) lost 4 items in a different chunk, which validation did not flag.
- **Summed per program and K, fallbacks give back part of the call savings, never all of it.** The worst case, review_sentiment at K = all, spent 45 fallback calls on top of 15 batched calls: 60 calls for 375 items, against 375 at K = 1. Single small runs can lose all of it: 5 review_sentiment runs at 5 or 20 items used as many calls as K = 1 or more (for example 21 calls for 20 items at K = all).
- **Cause of the empty results: verified later from the run logs** (§10.6, NOTES Finding 9). All 25 whole-chunk `ill_typed` events were replies that put the answer under a key of their own (`sentiment`, `label`, `email`) with no `result` field. claude-cc ignores `response_format`, so nothing enforces the field name; conversion fills the default `result: ""`, the defaults-on-every-field rule doing its job: one bad field fails the item, not the chunk.

## 7. Where accuracy starts to fall
**Rule** (`summarize.jac`): per (program, size), the first K whose mean pass rate over runs is below the lowest K = 1 run. Every K = 1 run here scored 1.0, so any wrong item at K > 1 counts.

| program | 5 items | 20 items | 50 items | overall |
|---|---|---|---|---|
| field_extract | K = 8 (one blank chunk in 5 runs) | — | K = 2 (3 wrong items in 250) | **K = 2** |
| review_sentiment | — | — | K = all (2 of 5 runs scored 0) | **K = all** |

**How to read it:**
- **The 5-item K = 8 verdict is one run's blank chunk.** At 5 items K = 8 and K = all are the same configuration, and K = all scored 1.0 in all 5 runs, so this is not an effect of K = 8.
- **The field_extract verdict rests on very few items.** At 50 items, K = 2–8 lose 3–4 items in 250 per cell, and 4 of those 10 are `answer_not_first`. That is a few items per cell, against a baseline with no variance at all.
- **review_sentiment is a clear effect:** a whole 50-item chunk without answers, in 2 of 5 runs.
- **Both programs fail the same way:** blank or descriptive answers, not wrong labels or wrong emails. That points at the prompt (§8), not at K as such.

## 8. Discussion and threats to validity
- **Validation is structural.** It checks ids and that each result is non-empty. It cannot tell an answer from a description of the work.
  - The likely cause is the batch `sem` (`BATCH_SEM_RULES`). It keeps the per-item worker's instruction to "give a short result of what you did and where any output landed", and a batched call sometimes takes that literally, for every item in the chunk. The run logs (§10.6) add the other half: such replies put the answer under a key of the model's own and the report in `result`.
  - The per-item worker carries the same sentence and never did this (0 of 750 items). The `wordy` share also rises with K for review_sentiment (28% at K = 2 to 53% at K = all); field_extract stays between 46% and 65% with no trend.
  - **Possible follow-ups** ((a) and (b) are done in Step 6, §10; each needs another live run to measure):
    - **(a)** Reword the batch `sem` to ask for each sub-task's own answer. The batched slot is new code, so this cannot change flag-off output.
    - **(b)** Flag a chunk whose K ≥ 3 results are all one identical string for per-item fallback. This would have caught the two 50-item blank chunks (100 of the 108 `no_answer` items), but not the 5-item one, whose reports were worded differently per item. (An earlier version of this line said "all three"; that was wrong.) It would also re-run a legitimately uniform chunk (eight "positive" reviews), so it needs a guard.
    - **(c)** Let a program give an answer check that the validator runs. The compiler does not know an answer's shape in general.
- **claude-cc is not a plain API.**
  - A fixed 679-token overhead per call makes batching look better in raw tokens; both raw and adjusted numbers are given.
  - `max_tokens` and `response_format` are ignored, so budget scaling, truncation and schema cost are not measured, and the result format depends on the prompt alone.
  - The `haiku` alias's resolved model id is not recorded.
  - Completion counts likely include reasoning tokens; not verified.
- **Latency depends on the pool.** Per-item calls already run 16 at a time. On a rate-limited endpoint or a smaller pool, batching's latency picture would differ.
- **Synthetic data, two fixtures, five runs.** The tasks are short single-answer extractions. Longer outputs per item would raise the batched completion and truncation risk on a real API. The course program set was not available.
- **The node `doc` is reused verbatim** ("this one review" while giving K items), by design, so the task does not change.
- **Accuracy uses first-match verifiers.** These under-count a correct answer that follows a distractor (`answer_not_first`, 4 items). `analysis.md` reports both strict and lenient pass rates.

## 9. Reproduction
A sweep resumes from the `sweep.csv` in its `--out` directory, skipping the cells already there. Every committed directory is complete, so re-running a command below against it does nothing: add `--fresh` (dry) or give a new `--out` (live) to run it again. The live commands are the ones that produced the committed results (`SPENDING.md`); each refuses unless `--max-calls` covers its printed estimate, which counts planned calls only (per-item fallbacks come on top).

```bash
# dry (no model): the whole pipeline
jac run --no-serve bench/batching/tools/sweep.jac -- --fresh
jac run --no-serve bench/batching/tools/summarize.jac -- bench/batching/results/sweep-dry/sweep.csv
python3 bench/batching/tools/plots_py.py bench/batching/results/sweep-dry/sweep.csv

# Step 5b live sweep: a 2-cell check, then the rest into the same directory
jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --sizes 5 --runs 1 --ks 1 --max-calls 11 --out bench/batching/results/sweep-live
jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls 1471 --out bench/batching/results/sweep-live
jac run --no-serve bench/batching/tools/summarize.jac -- bench/batching/results/sweep-live/sweep.csv
python3 bench/batching/tools/plots_py.py bench/batching/results/sweep-live/sweep.csv
python3 -I bench/batching/tools/live_analysis_py.py bench/batching/results/sweep-live   # needs the local runs/ JSONs
python3 -I bench/batching/tools/raw_replies_py.py bench/batching/results/sweep-live     # needs the local run cache

# Step 6: the dry sweep over the label-sorted data, where identical answers are often correct
jac run --no-serve bench/batching/tools/sweep.jac -- --fresh --programs bench/batching/fixtures/review_sentiment.agir \
    --data-dir bench/batching/fixtures/data-runs --out bench/batching/results/sweep-dry-runs

# Step 6b: the live re-run (a 6-cell check, the original data, the sorted data), then summarize, plots,
# live_analysis_py.py and raw_replies_py.py for each of the two directories, as for Step 5b
jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --sizes 5 --runs 1 --ks 1,4,all --max-calls 17 --out bench/batching/results/sweep-live-step6
jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls 1471 --out bench/batching/results/sweep-live-step6
jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --programs bench/batching/fixtures/review_sentiment.agir \
    --data-dir bench/batching/fixtures/data-runs --max-calls 736 --out bench/batching/results/sweep-live-runs

# Step 7b: the batched cells only. Seed the sweep with Step 6b's K = 1 rows and run JSONs, so the sweep skips K = 1,
# then run it in two parts: an 8-cell check at 5 items, then the other 112 cells
mkdir -p bench/batching/results/sweep-live-step7/runs
awk -F, 'NR==1 || $3==1' bench/batching/results/sweep-live-step6/sweep.csv > bench/batching/results/sweep-live-step7/sweep.csv
cp bench/batching/results/sweep-live-step6/runs/*_k1_*.json bench/batching/results/sweep-live-step7/runs/
jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --sizes 5 --runs 1 --max-calls 15 --out bench/batching/results/sweep-live-step7
jac run --no-serve bench/batching/tools/sweep.jac -- --live --calibrate --max-calls 707 --out bench/batching/results/sweep-live-step7
jac run --no-serve bench/batching/tools/summarize.jac -- bench/batching/results/sweep-live-step7/sweep.csv
python3 bench/batching/tools/plots_py.py bench/batching/results/sweep-live-step7/sweep.csv
python3 -I bench/batching/tools/live_analysis_py.py bench/batching/results/sweep-live-step7
python3 -I bench/batching/tools/raw_replies_py.py bench/batching/results/sweep-live-step7
```

When the sweep runs from inside a Claude Code session, unset Claude Code's session variables first (`CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`, `CLAUDE_EFFORT`), so that the `claude -p` subprocesses start as plain CLI calls on the logged-in account.

## 10. Step 6: answers, not reports of the work

### 10.1 The issue the Step 5b sweep found
- **What happened.** A batched call sometimes returned a report of the work as the items' results:
  - `"Classified sentiment; output returned inline."` for all 50 reviews of a K = all chunk (review_sentiment, 50 items, run 4), and `"Classified sentiment; no output file written."` for all 50 in run 1;
  - `"Extracted customer email; returned inline in schema_object_wrapper."` and three other wordings across one 5-item chunk (field_extract, 5 items, K = 8);
  - single items such as `"Extracted the customer's email from the record. Output returned inline."` at K = 2 and K = 4.
- **How much.** 115 of the 3,000 batched items were wrong. 108 were `no_answer` (a report, with no answer, in the `result` field); the other 7 were reports that happened to contain an address (3 picked up the company's, 4 the customer's behind a distractor). 100 of the 108 are the two blank 50-item chunks.
- **The milder form is common.** At K > 1, 28–65% of the batched answers (per program and K) wrap the answer in a report (`wordy`: "Extracted … : emma.johansson@spray.se"). They score correct, but they are part of why completion tokens rose 3–12× at 50 items (§5.2). One call per item gave a bare answer 750 times out of 750.
- **Why validation passes it.** The checks are structural (§2, §6): each id once, a non-empty string. A report is a non-empty string with the right id. So the fallback never ran for these items, and every one stayed wrong.
- **Why it matters for the verdicts.** These items, not wrong labels or wrong emails, are what §7's fall points rest on: review_sentiment "falls" at K = all only because of the two blank chunks.
- **Found later (§10.6):** the answers were usually not missing. These replies put the correct answer under a key of the model's own (`label`, `sentiment`, `email`) and the report in the declared `result` field; conversion keeps `result` and drops the unknown key. This section and §10.2 describe the problem as it was understood when Step 6 was planned.

### 10.2 Why Step 6 was taken
- **It is the one accuracy failure the design does not already repair.** Empty, missing, duplicated or unparseable answers all go to the per-item fallback, and all 150 re-runs in the sweep succeeded. A report-instead-of-answer does not.
- **The likely cause is ours.** The batch prompt (`BATCH_SEM_RULES`, Step 2) copied the per-item worker's "give a short result of what you did and where any output landed", to keep batched and per-item results the same shape. Asked about K items at once, the model often follows that sentence instead of the node's "answer with exactly one word". The sentence was written for workers that use tools and write files; a batched worker never has tools (the analysis rejects `has_tools`), so for it the sentence asks for something that does not exist.
- **The prompt is the only lever on this route, and it is not a guarantee.** claude-cc drops `response_format` (§8), so a stricter schema would not reach the model. Hence a second, mechanical safeguard for the worst case.
- **Both fixes are cheap and cannot change batching-off output.** They touch only code emitted under `SIGIL_BATCH=1`.
- **Option (c) was not taken.** A program-supplied answer check needs a new IR field and gate changes, a much larger step.

### 10.3 What changed
- **Fix 1: the batch prompt asks for the answer.**
  - Removed: "… and give a short result of what you did and where any output landed."
  - Added: "Each item's result is the answer its sub-task asks for, in exactly the form the sub-task asks for: give the answer itself, never a description of what you did, how you did it or where an output went."
  - The result field's description changed from "The result for that item alone." to "The answer for that item alone, in the form its sub-task asks for; never a description of the work."
  - The per-item worker's prompt is unchanged, so K = 1 and the per-item fallback behave exactly as in §5.
- **Fix 2: the identical-answer check.**
  - **Trigger:** a chunk whose valid answers are all the same, ignoring case, spacing and edge punctuation, with at least 3 of them (`SIGIL_BATCH_UNIFORM_MIN`, `0` = off).
  - **Action:** the first of them is re-run through the per-item worker. If that answer agrees, the chunk stands (log reason `uniform_checked`: one extra call). If not, every item of the chunk is re-run (`uniform`).
  - **Why one item first:** identical answers are often right (a run of positive reviews). Checking one item costs 1 call per such chunk when they are right and K when they are wrong, instead of K every time.
  - **Not caught:** reports worded differently per item, and chunks below the minimum. Fix 1 is meant for those.

### 10.4 Tests (no model calls)
- `src/batching_tests.jac` (25 passed): the batch prompt has the answer instruction and not the report sentence; the per-item prompt still has it; the fan-out runs validate → check → fallback → merge in order.
- `scenarios/batch_fallback.jac`: 5 new cases (canned replies at the default minimum, at 2 and with the check off; canned replies plus a missing result; correct identical answers). Each checks outputs, calls per slot, log records and `_BATCH_STATS`.
- Batching off is still byte-identical (`golden.jac`, 13 programs); the CI suites pass (478 + 236).
- **New test data** `fixtures/data-runs/review_sentiment.json`: the same 50 reviews sorted by label. In the original order no label repeats on neighbouring items, so no chunk of 3 or more items is all one label, and the data cannot show the check's cost on correct identical answers. Dry sweep (`results/sweep-dry-runs/`, KeyedMock, so pass rate is 1.0 by construction), calls per run:

  | items | K = 2 | K = 4 | K = 8 | K = all |
  |---|---|---|---|---|
  | 5 | 3 | 2 + 1 check | 1 + 1 | 1 + 1 |
  | 20 | 10 | 5 + 4 | 3 + 2 | 1 |
  | 50 | 25 | 13 + 10 | 7 + 4 | 1 |

  On this worst-case ordering the check costs up to 10 extra calls at K = 4 and 50 items (23 instead of 13, still under half of K = 1's 50). On the original data it costs nothing in the dry sweep (no chunk is uniform).

### 10.5 Live re-run: results
Run on 2026-12-02 on claude-cc/haiku, the same setup as Step 5b (5 runs per cell): both programs on the original data (`results/sweep-live-step6/`, 150 runs) and review_sentiment on the sorted data (`results/sweep-live-runs/`, 75 runs). 3,462 calls, 0 errors (`SPENDING.md`). Each sweep directory has `summary.md`, `analysis.md`, `raw_replies.md` and the two figures.

**Accuracy (original data, 3,000 batched items per sweep):**

| | Step 5b | Step 6 |
|---|---|---|
| wrong batched answers | 115 (108 `no_answer`, 3 `wrong_answer`, 4 `answer_not_first`) | **0** |
| wrong items in the final output | 115 | **1**, from a per-item re-run (below) |
| answers wrapped in a report (`wordy`, scored correct) | 1,446 (48%) | **0** |
| batched runs below 1.0 | 7 of 120, three of them at 0.0 | 1 of 120 (0.98) |
| where accuracy "falls" (§7 rule) | field_extract K = 2, review_sentiment K = all | field_extract never; review_sentiment K = 2 (that one item) |

- **Every batched answer is now a bare answer, and none was wrong.** Fix 1 did what it was for.
- **The one wrong item** (review_sentiment, 50 items, K = 2, run 1, item 35, gold neutral): the batched reply was `{"id": 34, "label": "negative"}, {"id": 35, "label": "neutral"}`, correct but under `label` (Finding 11). Validation rejected the chunk, and the per-item re-run answered "negative". K = 1 answered "neutral" in all 10 runs of both sweeps, so this is the per-item worker's own variance, reached through a fallback.

**Calls per run at 50 items (mean of 5 runs; K = 1 is 50):**

| program | K = 2 | K = 4 | K = 8 | K = all |
|---|---|---|---|---|
| field_extract, Step 5b → Step 6 | 25.0 → 26.2 | 14.6 → 17.8 | 8.6 → 9.0 | 1.0 → 1.0 |
| review_sentiment, Step 5b → Step 6 | 27.0 → 30.6 | 17.8 → 25.0 | 15.0 → 29.4 | 1.0 → **41.0** |

- The 41.0 is a mean: four runs took 51 calls (the batched call, rejected, then all 50 items again) and one took 1. At 20 items all five K = all runs took 21 calls, against 20 at K = 1. Over all sizes, review_sentiment at K = all used 330 calls for 375 items.
- **Fallbacks:** 692 items were re-run per item (Step 5b: 150), all without error; 691 gave the gold answer, the other is the wrong item above. 664 were `ill_typed` (93 chunks), 28 `parse_error` (9 chunks).
- **Completion tokens** fell 24% in total (351,562 → 267,950) and 27% per batched call (469 → 342), because the reports are gone. Prompt tokens rose 30%, almost all from the 542 extra per-item fallback calls (about 850 prompt tokens each, overhead included).
- **Latency** at 50 items: field_extract now beats K = 1 at every batched K (5.6–9.3 s against 10.4 s); review_sentiment at K = all is slower than K = 1 (15.9 s against 9.9 s), the fallback phase running after the batch phase.

**The identical-answer check (Fix 2):**
- **Original data:** never fired. No chunk came back canned, and no chunk of this data is genuinely uniform, so neither a catch nor a false alarm was possible. Its ability to catch canned chunks is shown only by the mock scenarios (§10.4).
- **Sorted data:** it checked 74 chunks of correct identical answers, one extra call each. Every check agreed, so no chunk was re-run as a whole. The data has 115 genuinely uniform chunks over the 5 runs; the other 41 were not checked because they failed validation first (39 `ill_typed`, 1 `parse_error`) or came back not uniform (1). With Finding 11 fixed, the check would cost close to 115 calls across these 1,500 batched items.
- One item was wrong on this data (K = 4, 5 items: "neutral" for a positive review), from the batched call; its chunk's answers were positive, positive, neutral, positive, not uniform, so the check could not see it.

### 10.6 What the raw replies show (Findings 8, 9 and 11)
`tools/raw_replies_py.py` reads each run's call log (`obs.jsonl` in the local run cache: the first 600 characters of every reply) and classifies each batched reply by the keys of its first item (a reply with a ```` ```json ```` fence, with or without prose before it, is read inside the fence). The Step 5b logs were still in the cache, so this covers both sweeps without new calls. Its count of batched replies matches the runtime's `_BATCH_STATS` in every run of these sweeps.

| shape of a batched reply | Step 5b (720 replies) | Step 6 (720 replies) |
|---|---|---|
| declared: `{"id", "result"}` | 564 | 627 |
| `result` plus keys of its own (`label`, `sentiment`, `email`, `note`, `output`, `landed`, `output_location`, ...) | 131 | **0** |
| no `result`: the answer under another key (`{"id": 0, "label": "positive"}`; in Step 5b, 8 of the 25 also carried a report key) | 25 | **93** |

- **Finding 9 is confirmed.** Every whole-chunk `ill_typed` event in both sweeps (and the 87 on the sorted data) is a reply of the third shape. The answer is there, under `label`, `sentiment` or `email`, and every readable one is correct; conversion fills the missing `result` with its default `""`, and validation rejects the chunk, as designed.
- **The Step 5b `no_answer` items were the second shape** (Finding 8, revised). The two blank 50-item chunks and the blank 5-item chunk were `{"id": 0, "label": "positive", "result": "Classified sentiment; no output file written."}`, the same with `sentiment`, and `{"id": 0, "email": "dana.whitfield@northwind.io", "result": "Extracted customer email; …"}`. Of the 108 `no_answer` items, 22 fall inside the 600-character window: 21 carry the correct answer under the model's own key, and 1 is cut off; the other 86 are beyond the window. 2 of the 3 `wrong_answer` items also had the correct email under `email`. Conversion keeps the declared `result` and drops the unknown key, so the report became the answer.
- **The removed sentence fits the second row.** Of its 131 replies, 82 put the answer under `label`/`sentiment`/`email` and a report in `result`; 42 kept the answer in `result` and added a report under `output`, `note`, `summary`, `action` or `details`; 7 added fields named `landed`, `landed_in`, `output_landed` or `output_location`, with values like "inline in this response", which reads as the model answering "where any output landed". This is inferred from two samples: Fix 1 changed three wordings at once, and they were not tested separately.
- **Finding 11 (new): one habit, two outcomes.** The model often names the answer field itself, and claude-cc does not enforce the schema. In Step 5b, `result` usually got a report, which passed validation and was scored `wordy` or wrong. In Step 6, with no report asked for, such replies dropped `result`, which fails validation and is re-run. That is the likely reason accuracy rose while the calls saved fell. At review_sentiment K = all, 12 of 15 replies had no `result`.
- **Parse errors.** Of the 9 `parse_error` chunks, 8 were correct JSON wrapped in ```` ```json ```` fences, which the converter does not strip (with `max_output_retries=0` there is no second try), and 1 used the wrapper key `results` instead of `schema_object_wrapper`, which byLLM does not unwrap.
- **Completion tokens are not the visible text.** Replies average 0.53–0.88 characters per completion token across the three sweeps, where typical tokenizers give roughly 3–4 on English and JSON text. Most of what claude-cc counts as output is not in the reply text (Finding 10); hidden reasoning is the likely cause, still not verified.

### 10.7 What would fix the remaining cost (Step 7: (a) and (b) implemented; measured in §11)
The remaining failures are known from the logs. They cost calls; accuracy lost one item, through a per-item re-run.
- **(a) Name the field in the prompt** *(implemented in `batching.jac`, `BATCH_SEM_RULES`)*: explicitly instructs the model to put each item's answer in the exact `'result'` field alongside `'id'`, use no other keys, and return plain JSON without markdown fences. Targets the 93 no-`result` replies; measured in §11 (93 → 0).
- **(b) Deterministic parse-error recovery** *(implemented in `batching.jac`, `_batch_recover_rows`)*: on `OutputConversionError`, strips ```` ```json ```` fences, parses valid JSON, and unwraps bare arrays, `schema_object_wrapper`, or a single-list wrapper key (such as `results`) before failing the chunk, passing recovered items through normal `_batch_validate`. Covers all 9 `parse_error` chunks (28 items) from Step 6b.
- **(c) Accept the answer under another key** *(not done)*: a larger change, because a reply that converts (with `result` defaulted) no longer carries its raw text; it needs the batched slot to return the raw reply and the runtime to parse it. It would also have recovered Step 5b's `no_answer` items.
- (b) is covered by offline mock scenarios (`batch_fallback.jac`: `fenced_json`, `wrapper_results`, `fenced_missing`, and since Step 7b `fenced_prose`, `fenced_inline`, `fenced_str_ids`, `fenced_renamed`). Both (a) and (b) were measured live in §11.

## 11. Step 7 and 7b: Finding 11 fixed, live re-run

### 11.1 What changed
- **Step 7 (PR #13, merged):** (a) and (b) of §10.7. The batch prompt now says: "Put each item's answer in the exact field named 'result' alongside its integer 'id', and use no other keys. Return plain JSON with no markdown code fences." When a batched reply fails to convert, `_batch_recover_rows` reads its JSON from inside a code fence or under another wrapper key, and the chunk's items are validated one by one as usual.
- **Step 7b (this follow-up, before the live run):**
  - **The key rule names no key of its own.** Step 7's rule also listed `'label'`, `'sentiment'` and `'email'`. Those are the two development fixtures' own words, and the rule goes into every batched program, so it would have tuned the prompt to the programs it is measured on. The rule now ends: "never rename 'result' or put the answer under a key of your own".
  - **Recovered chunks are counted.** A recovered chunk writes a `recovered` record to the batch log, with how it was recovered (`fence`, `wrapper:<key>`, ...). `_BATCH_STATS` counts `recovered_chunks` and `recovered_items`, and `analysis.md` has a "chunks recovered" column.
  - **Sturdier recovery.** It handles prose before or after the fence and a fence on one line. An id given as a digit string is read as that number, as byLLM's own conversion does. Mock scenarios cover each case, plus a fenced reply with the answer under another key, which is recovered and then fails validation as `ill_typed`, as it should.

### 11.2 The run
Run on 2026-12-14 on claude-cc/haiku, the same setup as Step 6b: both programs, original data, sizes 5/20/50, K = 2, 4, 8 and all, 5 runs per cell (120 runs). K = 1 was not re-run. Steps 7 and 7b do not change the per-item path, so the 30 K = 1 runs of Step 6b (2026-12-02) were copied into the new sweep as its baseline. 722 calls (720 in runs, 2 calibration), 0 errors (`SPENDING.md`).

### 11.3 Results (batched cells, 3,000 items)

| | Step 6b | Step 7b |
|---|---|---|
| batched replies in the declared `{"id", "result"}` shape (raw_replies.md) | 627 of 720 | **720 of 720** |
| replies with no `result` (answer under a key of its own) | 93 | **0** |
| `parse_error` chunks | 9 (8 fenced, 1 `results` wrapper) | **0** |
| chunks recovered by parse recovery | (did not exist) | 1 (fenced, 2 items) |
| items re-run per item (fallback calls) | 692 | **0** |
| calls in the batched cells | 1,412 | **720** (exactly the planned count) |
| wrong items in the final output | 1 (from a per-item re-run) | **0** |
| batched runs below 1.0 | 1 of 120 | **0 of 120** |
| identical-answer check fired | never | never |
| prompt tokens, batched cells | 1,457,481 | 923,975 (−37%) |
| completion tokens, batched cells | 256,406 | 261,901 (+2%) |

**Calls per run at 50 items (mean of 5 runs; K = 1 is 50):**

| program | K = 2 | K = 4 | K = 8 | K = all |
|---|---|---|---|---|
| field_extract, Step 6b → Step 7b | 26.2 → 25.0 | 17.8 → 13.0 | 9.0 → 7.0 | 1.0 → 1.0 |
| review_sentiment, Step 6b → Step 7b | 30.6 → 25.0 | 25.0 → 13.0 | 29.4 → 7.0 | 41.0 → **1.0** |

- **Every batched run now makes exactly ⌈N/K⌉ calls**, the floor the design allows. review_sentiment at K = all, which in Step 6b used more calls than K = 1 in 9 of 10 runs at 20 and 50 items, now takes 1 call.
- **Every item is a bare, correct answer** (`analysis.md` §3: 0 `wordy`, 0 `no_answer`, 0 wrong). Under the §7 rule, accuracy falls at no K for either program.
- **Parse recovery fired once** (field_extract, 50 items, K = 2, run 3: a fenced reply). It saved 2 per-item calls. With fences this rare in this run, (b) is a safety net here more than a saving.
- **Latency at 50 items**, batched cells against the reused K = 1 (10.4 s / 9.9 s): field_extract 6.0 / 3.5 / 3.8 / 7.9 s and review_sentiment 5.3 / 3.3 / 3.1 / 5.8 s at K = 2 / 4 / 8 / all, so every batched K is faster. In Step 6b, review_sentiment at K = all took 15.9 s.
- **Tokens at 50 items**, overhead-adjusted prompt tokens against K = 1: +29% / +42% at K = 2, −17% / −13% at K = 4, −40% / −40% at K = 8, −64% / −67% at K = all (field_extract / review_sentiment). Completion tokens are still 2–10× K = 1's. At list prices (output 5× input, as in §5.2) only review_sentiment at K = all costs less than K = 1 (−9%); field_extract at K = all is +13%, and every smaller K costs more.

### 11.4 Caveats
- **The prompt change is not the only difference.** Step 6b ran on 2026-12-02 and Step 7b on 2026-12-14, through the `haiku` alias and the installed `claude` CLI, either of which may have changed in between, so the drop from 93 to 0 replies without `result` cannot be credited to (a) alone. Separating the two would take a same-day run of the Step 6 prompt. Model drift is out of scope for this project, so that control was not run.
- **The K = 1 baseline is 12 days older** than the batched cells. Its outputs and tokens do not depend on the day, but its latency does, so the latency comparison above is across days.
- **Only the original data was re-run.** The sorted-data sweep (`results/sweep-live-runs/`), which measures what the identical-answer check costs when identical answers are correct, was not repeated. With Finding 11 gone, §10.5 expects that check to cost close to 115 calls there.
- **Two synthetic fixtures**, as before (§3, §8).
