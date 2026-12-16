# GPT-6.2 Sol and the two Luna models at medium effort · 15 December 2026

## Results for the paper

GPT-6.2 Sol answered all 3,000 items correctly across the 60 runs, including both unbatched baselines. It required no parser recovery or fallback. All three models reached 100% observed accuracy on both tasks at K ≥ 4, including any retries. The same 100 distinct inputs were used throughout.

The lowest mean latency for Sol occurred at K=4, as it did for GPT-5.6 Luna. GPT-6 Luna was fastest at K=8. For Sol, K=4 reduced mean latency by 33.1% for sentiment and 20.2% for extraction, but increased estimated cost by 16.7% and 10.1%. For sentiment, K=4 saved 1,277 input tokens per run while adding 503.2 output tokens. At five times the input price, those additional output tokens cost more than the input savings.

K=8 was the only tested batch size that reduced both mean latency and mean cost relative to K=1 in all six model-task combinations. The Sol extraction latency difference was small (8.19 ± 4.61 s versus 8.43 ± 2.37 s unbatched). The descriptive means do not establish a reliable speedup in that case.

All three models had the lowest mean estimated cost at K=50. For Sol this reduced cost by 36.9% for sentiment and 33.2% for extraction. It also raised mean latency to 14.20 and 21.99 seconds, respectively, over twice the unbatched mean for each task.

![Accuracy, time and relative cost by model and batch size](comparison.png)

[Comparison PDF](comparison.pdf) · [Three-model data](comparison.csv) · [Errors by model](errors.csv) · [Sol token breakdown](tokens_and_cost.pdf)

The cost panel divides each mean and sample SD by that model's mean K=1 cost for the same task. The CSV also includes absolute estimated costs. The matched sweeps used [GPT-5.6 Luna](https://developers.openai.com/api/docs/models/gpt-5.6-luna) and [GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna) standard rates for those models. Their full-grid cost estimates before calibration were $0.1576554 and $0.0679123 respectively, compared with $1.058260 for Sol.

## Sol results per 50 items

Reasoning tokens are a subset of output tokens. Time is reported as mean ± sample SD. Cost is in thousandths of a US dollar.

| Task | K | Accuracy | Input | Output | Reasoning | Seconds ± SD | Cost (USD × 10⁻³) | Cost change |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Sentiment | 1 | 100.0% | 6,066 | 275.4 | 23.8 | 6.74 ± 0.33 | 14.886 | Baseline |
| Sentiment | 2 | 100.0% | 7,909 | 795.4 | 0.0 | 6.00 ± 0.66 | 23.772 | +59.69% |
| Sentiment | 4 | 100.0% | 4,789 | 778.6 | 0.0 | 4.51 ± 0.54 | 17.364 | +16.65% |
| Sentiment | 8 | 100.0% | 3,229 | 714.6 | 0.0 | 5.15 ± 1.05 | 13.604 | -8.61% |
| Sentiment | 16 | 100.0% | 2,449 | 644.0 | 0.0 | 6.26 ± 0.14 | 11.338 | -23.83% |
| Sentiment | 50 | 100.0% | 1,669 | 605.0 | 0.0 | 14.20 ± 1.83 | 9.388 | -36.93% |
| Extraction | 1 | 100.0% | 7,296 | 590.0 | 0.0 | 8.43 ± 2.37 | 20.492 | Baseline |
| Extraction | 2 | 100.0% | 8,740 | 1,279.0 | 0.0 | 8.82 ± 3.78 | 30.270 | +47.72% |
| Extraction | 4 | 100.0% | 5,427 | 1,170.2 | 0.0 | 6.73 ± 3.16 | 22.556 | +10.07% |
| Extraction | 8 | 100.0% | 3,771 | 1,078.6 | 0.0 | 8.19 ± 4.61 | 18.328 | -10.56% |
| Extraction | 16 | 100.0% | 2,943 | 1,008.8 | 0.0 | 8.68 ± 0.38 | 15.974 | -22.05% |
| Extraction | 50 | 100.0% | 2,115 | 945.0 | 0.0 | 21.99 ± 2.33 | 13.680 | -33.24% |

Sol used 282,015 input tokens and 49,423 output tokens in 1,000 benchmark calls. The observer reported 119 reasoning tokens, all in the unbatched sentiment runs. Because missing details default to zero, the logs cannot establish that the other requests used no reasoning. There were no recorded cache reads, cache writes, provider errors or worker errors. The observer truncated 34 response previews. The complete 3,000 final predictions were archived and re-scored.

## Design and interpretation

The two tasks each used the same 50 hand-written inputs in their original order, repeated five times for each K. This yields 250 decisions per setting from 50 distinct examples. The pilot runs are excluded. We ran sentiment first, then extraction. Within each repetition the harness ran K = 1, 2, 4, 8, 16, 50 in order. Fixed order can confound latency with changes in service conditions. The standard deviations describe run-to-run variation on these examples. They do not quantify generalization to other inputs.

GPT-6.2 Sol was requested through Sigil's ChatGPT plan provider with medium reasoning effort. The slug identifies the requested model. A dated backend snapshot was unavailable. All three sweeps used the same runtime, fixtures, order, provider and requested effort. The sweeps ran separately in the order GPT-6 Luna, GPT-5.6 Luna, GPT-6.2 Sol on the same day. Service conditions can affect latency. The models can use different numbers of reasoning tokens even at the same effort.

Costs use [GPT-6.2 Sol standard API prices](https://developers.openai.com/api/docs/models/gpt-6.2-sol) as a comparison metric. USD per run equals (2.00 × uncached input + 0.10 × cached input + 10.00 × output) / 1,000,000. Reasoning tokens are part of output and count once. The provider forwards output token details when available. Missing reasoning details count as zero in the observer. Subscription usage cannot be inferred from this estimate.

Each run includes all fallback calls, and latency covers program execution including retries. The separate calibration used a short test prompt. Its token count was neither treated as fixed overhead nor included in the reported means. Changes are ratios of means against K=1 within each task. Error bars show one sample standard deviation across the five runs.

## Files and verification

- [summary.csv](summary.csv) contains the means, sample standard deviations and relative changes. [metrics.csv](metrics.csv) contains individual run costs, timing, token details and one-based indices of incorrect answers.
- [sweep.csv](sweep.csv) is the original harness output. [measurements.json](measurements.json) consolidates the ignored per-run results including predictions, gold labels, code hashes and fallback details. [calls.jsonl](calls.jsonl) contains observer records labeled by run, plus calibration. The observer keeps at most 600 characters of each raw reply.
- [provenance.txt](provenance.txt) identifies the base commit, source and fixture hashes, and local versions. [calibration.json](calibration.json) records the separate connectivity check.
- Run `python3 bench/batching/results/sweep-gpt-6.2-sol-medium-n50/analyze.py` with NumPy and Matplotlib to verify the archived records and rebuild the summaries and figure offline. The script checks coverage, token sums, model and error fields, and re-scores outputs using the repository's fixture rules.

## Repeating the live evaluation

Use Jac 0.40.2, install project dependencies and sign in to Sigil. From the repository root in Bash, run the following with a new output directory. This uses plan allowance. The harness checks the 1,000 planned calls before starting. Fallback calls and retries can exceed that number.

```bash
ulimit -s 65536
export SIGIL_CHATGPT_EFFORT=medium
out=$(mktemp -d "$PWD/bench/batching/results/sweep-sol-medium-XXXXXXXX")
mkdir -p "$HOME/.cache/sigil-batching/runs"
wd=$(mktemp -d "$HOME/.cache/sigil-batching/runs/calibrate-XXXXXXXX")
printf '{"mode":"calibrate","model":"chatgpt-plan/gpt-6.2-sol","workdir":"%s","out":"%s/calibration.json"}\n' "$wd" "$out" > "$wd/spec.json"
jac run --no-serve bench/batching/tools/run_one.jac -- "$wd/spec.json"
cat "$out/calibration.json"
# After confirming one successful calibration call
jac run --no-serve bench/batching/tools/sweep.jac -- --live \
  --model chatgpt-plan/gpt-6.2-sol --sizes 50 --ks 1,2,4,8,16,all \
  --runs 5 --max-calls 1000 --out "$out"
```

To archive a new sweep, key each JSON object in `$out/runs` by its filename stem in measurements.json. Match its path to the out field of each spec.json in ~/.cache/sigil-batching/runs/* and collect the adjacent obs.jsonl records into calls.jsonl. Add the filename stem as the cell field, using calibration for the connectivity check. Use analyze.py beside those new results under bench/batching/results. It requires the shared tools and both Luna archives for comparison.
