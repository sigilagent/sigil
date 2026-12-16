# GPT-6 Luna with medium reasoning effort · 15 December 2026

The fastest setting on both tasks was **K=8**. The lowest mean API-equivalent cost occurred at **K=50**. All 2,500 batched predictions were correct after validation and fallbacks. Unbatched sentiment scored 245/250 and unbatched extraction 250/250.

## Results for the paper

Across five repetitions per setting, batching eight items at a time reduced mean latency from 8.88 to 4.94 seconds for sentiment classification (44.4%) and from 9.38 to 6.98 seconds for email extraction (25.6%). At this batch size, estimated token costs fell by 38.7% and 35.1%, respectively. Increasing K to 50 reduced mean costs further, by 70.7% and 45.9% relative to unbatched execution, but increased mean latency by 8.2% and 62.1%. The smallest batch size above baseline, K=2, increased mean cost on both tasks.

For email extraction, all 106 fallback calls followed ten parsing failures across nine runs. One K=50 run accounted for 50 of these calls. The other four K=50 runs each completed in one call. Consequently, the K=50 cost estimate for extraction is sensitive to the frequency of failures. Sentiment required no fallback calls in these five repetitions. The separate pilot did observe a full-batch sentiment failure.

![Token counts and API-equivalent costs](tokens_and_cost.png)

[Vector PDF for the paper](tokens_and_cost.pdf)

### Means per 50 items

Time is reported in seconds with sample SD. Estimated cost is expressed in thousandths of a US dollar. The last column counts runs with at least one fallback out of five.

| Task | K | Accuracy | Input | Output | Time ± SD | Cost (USD × 10⁻³) | Cost change | Runs with fallback |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Sentiment | 1 | 98% | 6,066.0 | 1,381.4 | 8.88 ± 0.79 | 1.297 | Baseline | 0/5 |
| Sentiment | 2 | 100% | 7,909.0 | 2,034.2 | 8.53 ± 1.87 | 1.808 | +39.4% | 0/5 |
| Sentiment | 4 | 100% | 4,789.0 | 1,133.8 | 5.74 ± 0.96 | 1.046 | -19.4% | 0/5 |
| Sentiment | 8 | 100% | 3,229.0 | 944.2 | 4.94 ± 0.66 | 0.795 | -38.7% | 0/5 |
| Sentiment | 16 | 100% | 2,449.0 | 678.8 | 5.49 ± 0.40 | 0.584 | -55.0% | 0/5 |
| Sentiment | 50 | 100% | 1,669.0 | 427.4 | 9.61 ± 0.57 | 0.381 | -70.7% | 0/5 |
| Extraction | 1 | 100% | 7,296.0 | 1,651.6 | 9.38 ± 1.11 | 1.555 | Baseline | 0/5 |
| Extraction | 2 | 100% | 8,975.2 | 2,102.6 | 9.91 ± 1.30 | 1.949 | +25.3% | 3/5 |
| Extraction | 4 | 100% | 5,658.2 | 1,654.6 | 8.20 ± 1.60 | 1.393 | -10.4% | 2/5 |
| Extraction | 8 | 100% | 4,013.2 | 1,214.8 | 6.98 ± 0.59 | 1.009 | -35.1% | 1/5 |
| Extraction | 16 | 100% | 3,895.8 | 1,070.2 | 8.86 ± 2.27 | 0.925 | -40.5% | 2/5 |
| Extraction | 50 | 100% | 3,574.2 | 966.6 | 15.21 ± 2.54 | 0.841 | -46.0% | 1/5 |

The 1,106 benchmark calls used 297,618 input and 76,301 output tokens, including 37,504 reported reasoning tokens. The uncached API-equivalent total was $0.0679123 excluding calibration. No cache reads, cache writes, provider errors or worker errors were recorded. The parser recovered 75 chunks without a fallback. The observer truncated 24 raw response previews. All 3,000 item predictions were retained and verified.

## Design and interpretation

The two tasks each used the same 50 hand-written inputs in their original order, repeated five times for each K. This yields 250 decisions per setting from 50 distinct examples. The pilot runs are excluded. We ran sentiment first, then extraction. Within each repetition the harness ran K = 1, 2, 4, 8, 16, 50 in order. Fixed order can confound latency with changes in service conditions. The standard deviations describe run-to-run variation on these examples. They do not quantify generalization to other inputs.

GPT-6 Luna was requested through Sigil's ChatGPT plan provider with medium reasoning effort. The slug identifies the requested model. A dated backend snapshot was unavailable. The Claude runs used a different provider and did not record an equivalent reasoning setting. No effort match is assumed.

Costs use [GPT-6 Luna standard API prices](https://developers.openai.com/api/docs/models/gpt-6-luna) as a comparison metric. USD per run equals (0.10 × uncached input + 0.01 × cached input + 0.50 × output) / 1,000,000. Reasoning tokens are part of output and count once. The provider forwards output token details when available. Missing reasoning details count as zero in the observer. Subscription usage cannot be inferred from this estimate.

Each run includes all fallback calls, and latency covers program execution including retries. The separate calibration used a short test prompt. Its token count was neither treated as fixed overhead nor included in the reported means. Changes are ratios of means against K=1 within each task. The figure shows one sample standard deviation for each token total and for total cost.

## Files and verification

- [summary.csv](summary.csv) contains the means, sample standard deviations and relative changes. [metrics.csv](metrics.csv) contains individual run costs, timing, token details and one-based indices of incorrect answers.
- [sweep.csv](sweep.csv) is the original harness output. [measurements.json](measurements.json) consolidates the ignored per-run results including predictions, gold labels, code hashes and fallback details. [calls.jsonl](calls.jsonl) contains observer records labeled by run, plus calibration. The observer keeps at most 600 characters of each raw reply.
- [provenance.txt](provenance.txt) identifies the base commit, source and fixture hashes, and local versions. [calibration.json](calibration.json) records the separate connectivity check.
- Run `python3 bench/batching/results/sweep-gpt-6-luna-medium-n50/analyze.py` with NumPy and Matplotlib to verify the archived records and rebuild the summaries and figure offline. The script checks coverage, token sums, model and error fields, and re-scores outputs using the repository's fixture rules.

## Repeating the live evaluation

Use Jac 0.40.2, install project dependencies and sign in to Sigil. From the repository root in Bash, run the following with a new output directory. This uses plan allowance. The harness checks the 1,000 planned calls before starting. Fallback calls and retries can exceed that number.

```bash
ulimit -s 65536
export SIGIL_CHATGPT_EFFORT=medium
out=$(mktemp -d "$PWD/bench/batching/results/sweep-luna-medium-XXXXXXXX")
mkdir -p "$HOME/.cache/sigil-batching/runs"
wd=$(mktemp -d "$HOME/.cache/sigil-batching/runs/calibrate-XXXXXXXX")
printf '{"mode":"calibrate","model":"chatgpt-plan/gpt-6-luna","workdir":"%s","out":"%s/calibration.json"}\n' "$wd" "$out" > "$wd/spec.json"
jac run --no-serve bench/batching/tools/run_one.jac -- "$wd/spec.json"
cat "$out/calibration.json"
# After confirming one successful calibration call
jac run --no-serve bench/batching/tools/sweep.jac -- --live \
  --model chatgpt-plan/gpt-6-luna --sizes 50 --ks 1,2,4,8,16,all \
  --runs 5 --max-calls 1000 --out "$out"
```

To archive a new sweep, key each JSON object in `$out/runs` by its filename stem in measurements.json. Match its path to the out field of each spec.json in ~/.cache/sigil-batching/runs/* and collect the adjacent obs.jsonl records into calls.jsonl. Add the filename stem as the cell field, using calibration for the connectivity check. Copy analyze.py into the new output directory and run it there.
