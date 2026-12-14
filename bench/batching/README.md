# bench/batching

Fixtures, tools and results for the `PARALLEL` batching project. `NOTES.md` has the status, findings and design decisions; `SPENDING.md` logs every live model call.

All commands run from the repo root with the jac version pinned in `jac.toml`. Every `jac run` needs `--no-serve`; inside this project a plain `jac run` starts the dev server instead.

## Fixtures (`fixtures/`)

| Program | Kind | `PARALLEL` | Fan-out source | Data |
|---|---|---|---|---|
| `review_sentiment.agir` | positive | `label_reviews` | `reviews: list[str]` | `data/review_sentiment.json`: 50 reviews, gold labels |
| `field_extract.agir` | positive | `extract_emails` | `records: list[str]` | `data/field_extract.json`: 50 records, gold emails; 19 carry a company-address distractor |
| `neg_fixed_branch.agir` | negative | `gather_views` | literal `concurrency.spawn` list | none |
| `neg_tools.agir` | negative | `define_terms` | `terms: list[str]`, but the worker has an autonomy tool | none |

- **Inputs:** positive fixtures take their list through `run(task, model, "", params={"<input>": [...]})` and write their per-item outputs to `outputs.json` in the working directory.
- **Sizes:** list sizes 5/20/50 are the first N items of each data file.
- **`data-runs/review_sentiment.json`** (Step 6): the same 50 reviews and labels sorted by label, so most batched chunks are genuinely all one label. It measures what the identical-answer check costs when identical answers are correct. Use it with `sweep.jac -- --programs bench/batching/fixtures/review_sentiment.agir --data-dir bench/batching/fixtures/data-runs --out <dir>`.
- **Tags:** items carry unique `[r07]`/`[c07]` tags, which KeyedMock uses to answer each call.
- **Gate:** every fixture passes `./sigil gate <file>`.

## Tools (`tools/`)

```bash
# extract_concurrency over the cookbook, the examples and the fixtures (PDF Week 1)
jac run --no-serve bench/batching/tools/concurrency_report.jac > bench/batching/results/extract_concurrency.txt

# flag-off guard: batching OFF must lower every program byte-identically to chris
jac run --no-serve bench/batching/tools/golden.jac           # check (exit 1 on any mismatch)
jac test bench/batching/tools/golden.test.jac                # the same check as a test
jac run --no-serve bench/batching/tools/golden.jac -- --write   # re-record: ONLY on a chris checkout
jac run --no-serve bench/batching/tools/golden.jac -- --dump D   # write every lowered module to D/ (diff a lowering change)

# eval runner: dry run (KeyedMock, no model reachable) at 5/20/50 items
jac run --no-serve bench/batching/tools/run_eval.jac -- --sizes 5,20,50

# eval runner: LIVE (real calls on claude-cc/haiku). Refuses unless --max-calls covers
# the expected count it prints first. Log every live run in SPENDING.md.
jac run --no-serve bench/batching/tools/run_eval.jac -- --sizes 5 --live --calibrate --max-calls 11

# one batched configuration: --k N|all (1 = the same artifact's per-item path)
jac run --no-serve bench/batching/tools/run_eval.jac -- --sizes 5,20,50 --k 4 --out bench/batching/results/dryrun-batch-k4

# the batch-size sweep: programs x sizes x K x runs, one CSV row per run, resumable
jac run --no-serve bench/batching/tools/sweep.jac                        # dry: 2 fixtures x 5/20/50 x K 1,2,4,8,all x 5 runs
jac run --no-serve bench/batching/tools/sweep.jac -- --programs <dir> --data-dir <dir>   # any directory of programs
jac run --no-serve bench/batching/tools/summarize.jac -- bench/batching/results/sweep-dry/sweep.csv
python3 bench/batching/tools/plots_py.py bench/batching/results/sweep-dry/sweep.csv   # system python3 (matplotlib)
python3 -I bench/batching/tools/live_analysis_py.py bench/batching/results/sweep-live  # needs the local runs/ JSONs
```

- **`programs.jac`:** the shared program list (cookbook via `cookbook_files()`, `examples/*/*.agir`, fixtures).
- **`KeyedMock`** (`src/compiler/mechanical/scenarios/keyed_mock.jac`, shared with the src scenarios): a MockLLM whose reply is a function of the slot name and its real arguments. Under a `flow` fan-out, MockLLM's FIFO queue hands answers to whichever sibling asks first. It also logs every call's arguments (`calls.arg_log`).
- **`run_one.jac`:** one program at one size in one process (fresh working directory under `~/.cache/sigil-batching/runs`; lowered module under `~/.cache/sigil-batching/mods`, keyed by its hash).
- **`run_eval.jac`:** plans the runs, prints the expected call count and enforces `--max-calls` for live runs. It writes `<fixture>_n<N>_r<run>.json` per run plus `summary.json`.
- **`sweep.jac`:** the batch-size sweep.
  - **Programs:** it takes any files or directories of `.agir` programs and keeps those with a batchable `PARALLEL` and a `<stem>.json` data file. Data needs `input`, `items` and `task`; `gold` and `verify` are optional, and without gold a program is scored against its K = 1 output (`norm`, normalized equality).
  - **Running:** every cell is one process, compiled batched and run at its K. K = 1, the per-item path of the same artifact, is the baseline and runs first. It appends one row per run to `sweep.csv` in its `--out` directory and resumes from it (a live sweep without `--out` writes a new timestamped directory, so pass `--out` to resume one). It resumes only a CSV of its own mode (dry or live), and a cell whose child process fails is not recorded, so the next run retries it.
  - **Live:** live sweeps refuse unless `--max-calls` covers the printed estimate. The estimate counts the planned calls of the first batchable `PARALLEL` (exact for the fixtures); per-item fallbacks, retries and any other model calls of a program come on top.
- **`summarize.jac`:** per-(program, size, K) means, and **where accuracy starts to fall**: the first K whose mean pass rate is below the lowest K = 1 run. It writes `summary.md` and `summary.json`.
- **`plots_py.py`:** `tokens_vs_accuracy.png` and `latency_vs_accuracy.png`, one panel per (program, size) and one dot per K. It runs under the system `python3` (matplotlib), not jac.
- **`raw_replies_py.py`:** `raw_replies.md` for a live sweep: the shape (keys) of every batched reply per program and K, the shape behind each whole-chunk `ill_typed` event, and reply characters against completion tokens. It reads each run's `obs.jsonl` (first 600 characters of every reply) from the local run cache `~/.cache/sigil-batching/runs/`, which is not committed. A reply with a ```` ```json ```` fence (with or without prose before it) is read inside the fence. A run's workdir is matched by the sweep directory its `spec.json` names, or by the same trailing `results/<sweep>/runs` path when the sweep ran in another checkout. Run it with `python3 -I bench/batching/tools/raw_replies_py.py <sweep_dir>`.
- **`live_analysis_py.py`:** `analysis.md` for a sweep: token totals (cache read/write split), cost per (program, size, K) relative to K = 1 with preamble-adjusted prompt tokens, every item classified by what the verifier saw (`bare`, `wordy`, `answer_not_first`, `no_answer`, `wrong_answer`), fallbacks by reason (with the chunks parse recovery unpacked, from Step 7b on), and every wrong output. Its answer extraction mirrors `run_one.jac` `extract_answer` and it reports any item where the two disagree. It reads the per-run JSONs in `runs/`, which are kept locally and not committed, and the gold data in `fixtures/data/` (so it covers the fixtures only).

**Metrics per run:**
- calls: total; in dry runs also by slot, with distinct inputs per slot (live runs record total calls and errors);
- tokens: estimated in dry runs, recorded by `sigil_observe` in live runs; prompt tokens adjusted for the preamble with `--calibrate`;
- latency of `run()`, CPU count, `worker_errors`;
- per-item outputs, gold answers and correctness, and the nodes visited.

## Results (`results/`)

- `extract_concurrency.txt`: the report above.
- `sweep-live/`: the **live** sweep on claude-cc/haiku (Claude Max), 2026-12-01: 150 runs, 1,620 calls. `sweep.csv`, `summary.md`/`.json`, `analysis.md`, `raw_replies.md` (added in Step 6b from the run logs), `calibration.json` and the two plots. `REPORT.md` is the write-up; `SPENDING.md` has the cost.
- `sweep-live-step6/` (Step 6b): the **live** re-run of the full sweep with the Step 6 code, 2026-12-02: 150 runs. `sweep.csv`, `summary.md`/`.json`, `analysis.md`, `raw_replies.md`, `calibration.json` and the two plots. `REPORT.md` §10.5–§10.7 is the write-up.
- `sweep-live-step7/` (Step 7b): the **live** re-run of the batched cells (K = 2, 4, 8, all) with the Step 7/7b code, 2026-12-14: 120 runs, 722 calls; its 30 K = 1 rows and run JSONs are copied from `sweep-live-step6/` (the per-item path did not change). Same files. `REPORT.md` §11 is the write-up.
- `sweep-live-runs/` (Step 6b): the **live** sweep of `review_sentiment` over `fixtures/data-runs/` (75 runs): what the identical-answer check costs when identical answers are correct. Same files.
- `sweep-dry-runs/` (Step 6): the dry sweep of `review_sentiment` over `fixtures/data-runs/`, showing the extra calls of the identical-answer check (`REPORT.md` §10.4).
- `sweep-dry/`: the full dry sweep (2 fixtures × 5/20/50 × K 1,2,4,8,all × 5 runs): `sweep.csv`, `summary.md`/`.json`, the two plots. Per-cell JSON (`runs/`) is not committed.
- `dryrun-batch-k4/`: dry runs batched at K = 4.
- `dryrun/`: dry runs of both positive fixtures at 5/20/50 items. Dry accuracy is 1.0 by construction, and every worker receives its own item (distinct inputs = N). Before the Step 0c fix, the 20/50 runs showed only 17 distinct inputs (`NOTES.md` Finding 1).
