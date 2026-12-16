# LLM spending log

Every live model call made for this project, one row per approved run. Dry runs (KeyedMock) and tests (MockLLM) make no model calls and are not listed.

Live runs use `claude-cc/<alias>` on the Claude Max subscription unless a row says otherwise. Extra usage is off on the account, so a run past the plan's limits fails instead of costing extra. Tokens are as recorded by `sigil_observe`; on claude-cc they include a fixed per-call overhead, measured at 679 tokens, 677 of them cached (see NOTES Finding 4). "API-equivalent" is what the same tokens would cost on the Claude API at list prices. It is a size proxy only: Max usage is not billed per token.

| Date | Model | Command | Calls | Prompt tok | Completion tok | Cost |
|---|---|---|---|---|---|---|
| 2026-12-01 | claude-cc/haiku (Max 20x) | Live sweep, in two parts on one results directory: `sweep.jac -- --live --calibrate --sizes 5 --runs 1 --ks 1 --max-calls 11 --out bench/batching/results/sweep-live` (first 2 cells, to check the live path), then `sweep.jac -- --live --calibrate --max-calls 1471 --out bench/batching/results/sweep-live` (resumed the other 148 cells). Each part made 1 calibration call. | 1,622 (1,620 in runs + 2 calibration); 0 errors | 1,616,045 (1,413,955 cache read, 198,846 cache write, 3,244 uncached) | 351,570 | $0 billed (Max, extra usage off). API-equivalent ≈ $0.22 (see below) |
| 2026-12-02 | claude-cc/haiku (Max 20x) | Step 6 live re-run, in three parts: `sweep.jac -- --live --calibrate --sizes 5 --runs 1 --ks 1,4,all --max-calls 17 --out bench/batching/results/sweep-live-step6` (6-cell check), then `sweep.jac -- --live --calibrate --max-calls 1471 --out bench/batching/results/sweep-live-step6` (resumed the other 144 cells), then `sweep.jac -- --live --calibrate --programs bench/batching/fixtures/review_sentiment.agir --data-dir bench/batching/fixtures/data-runs --max-calls 736 --out bench/batching/results/sweep-live-runs`. Each part made 1 calibration call. | 3,462 (2,162 + 1,297 in runs + 3 calibration); 0 errors | 3,310,183 (3,044,673 cache read, 258,586 cache write, 6,924 uncached) | 388,452 | $0 billed (Max, extra usage off). API-equivalent ≈ $0.26 (see below) |
| 2026-12-14 | claude-cc/haiku (Max 20x) | Step 7b live re-run of the batched cells, in two parts on one results directory seeded with Step 6b's K = 1 rows: `sweep.jac -- --live --calibrate --sizes 5 --runs 1 --max-calls 15 --out bench/batching/results/sweep-live-step7` (8-cell check), then `sweep.jac -- --live --calibrate --max-calls 707 --out bench/batching/results/sweep-live-step7` (the other 112 cells). Each part made 1 calibration call. | 722 (720 in runs + 2 calibration); 0 errors | 925,333 (800,152 cache read, 123,737 cache write, 1,444 uncached) | 261,909 | $0 billed (Max, extra usage off). API-equivalent ≈ $0.15 (see below) |
| 2026-12-15 | chatgpt-plan/gpt-6-luna (low effort) | Integration pilot, 1 calibration + 22 planned + 4 fallback calls | 27 | 6,270 | 682 | ChatGPT subscription, no separate charge reported |
| 2026-12-15 | chatgpt-plan/gpt-6-luna (medium effort) | 50-item pilot, 1 calibration + 200 planned + 54 fallback calls | 255 | 62,981 | 16,190 | ChatGPT subscription, $0.0143931 API equivalent |
| 2026-12-15 | chatgpt-plan/gpt-6-luna (medium effort) | [Full evaluation](results/sweep-gpt-6-luna-medium-n50/README.md), 1 calibration + 1,000 planned + 106 fallback calls | 1,107 | 297,631 | 76,306 | ChatGPT subscription, $0.0679161 API equivalent |
| 2026-12-15 | chatgpt-plan/gpt-5.6-luna (medium effort) | [Full evaluation and comparison](results/sweep-gpt-5.6-luna-medium-n50/README.md), 1 calibration + 1,000 planned, no fallbacks | 1,001 | 282,028 | 84,670 | ChatGPT subscription, $0.157664 API equivalent |
| 2026-12-15 | chatgpt-plan/gpt-6.2-sol (medium effort) | [Full evaluation and comparison](results/sweep-gpt-6.2-sol-medium-n50/README.md), 1 calibration + 1,000 planned, no fallbacks | 1,001 | 282,028 | 49,428 | ChatGPT subscription, $1.058336 API equivalent |

## 2026-12-01 live sweep: cost notes

- **API-equivalent:** ≈ $0.22: output 351,570 × $0.50/MTok = $0.176; cache write 198,846 × $0.125/MTok (5-minute TTL; $0.040 at the 1-hour rate) = $0.025; cache read 1,413,955 × $0.01/MTok = $0.014; uncached input 3,244 × $0.10/MTok ≈ $0.0003. Prices are Claude Haiku 5.5 list prices (input $0.10, output $0.50 per MTok; cache read 0.1×, cache write 1.25× input). This assumes the `haiku` alias resolved to Claude Haiku 5.5: the provider passes the alias to `claude -p --model haiku` and does not record the model id that served the call.
- **Before the run I estimated 13–24M input tokens.** That assumed Claude Code's default ~9–16k-token preamble per call. The provider replaces it with a one-turn agent persona, and `--calibrate` measured 679 tokens per call (677 cached), so the real volume was ~1.6M, about a tenth of the estimate.
- **Max weekly usage:** not measured. The plan meter (`/usage` in Claude Code) was not read before and after the run.
- **Wall clock:** 16 s for the first part; 27 min 18 s for the second (22:51:56–23:19:14 EST).

## 2026-12-02 Step 6 live re-run: cost notes

- **API-equivalent:** ≈ $0.26: output 388,452 × $0.50/MTok = $0.194; cache write 258,586 × $0.125/MTok = $0.032; cache read 3,044,673 × $0.01/MTok = $0.030; uncached input 6,924 × $0.10/MTok ≈ $0.0007. Same prices and the same `haiku`-alias caveat as the 2026-12-01 row.
- **Above my estimate.** I estimated about 2,500 calls (the sweep's planned 1,471 + 736, plus fallbacks like Step 5b's). The run made 3,462, because far more batched replies put their answer under a key other than `result` (NOTES Finding 11), and each such chunk is re-run per item: 692 re-runs on the original data (664 for answers under another key, 28 for replies that did not parse) and 488 on the sorted data (476 + 12), plus 74 identical-answer checks. The `--max-calls` guard covers planned calls only, so it did not stop this. The tokens stayed small: ~3.3M prompt (92% cache read) and 0.39M output.
- **Max weekly usage:** not measured.
- **Wall clock:** 55 s for the check; 23 min 14 s for the original data (10:58–11:21 EST); 14 min 4 s for the sorted data (11:21–11:35 EST).

## 2026-12-14 Step 7b live re-run: cost notes

- **Approved by the user** in the message asking for the Step 7b follow-up ("then do a live run"). I proposed the batched-only re-run (721 planned calls) or a 145-call smoke run; I ran the batched-only re-run, since only it compares cell for cell with Step 6b.
- **API-equivalent:** ≈ $0.15 ($0.1546): output 261,909 × $0.50/MTok = $0.131; cache write 123,737 × $0.125/MTok = $0.015; cache read 800,152 × $0.01/MTok = $0.008; uncached input 1,444 × $0.10/MTok ≈ $0.0001. Same prices and the same `haiku`-alias caveat as the 2026-12-01 row.
- **On estimate.** Planned 721 calls + 1 calibration for the extra check part (722), and fallbacks could have added up to about 700 at Step 6b's rate. There were none, so the run made exactly 722.
- **Wall clock:** 2 min 50 s for the check (including compile), then 12 min 38 s for the rest (00:17–00:30 EST).
