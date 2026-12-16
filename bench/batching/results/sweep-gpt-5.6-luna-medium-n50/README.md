# GPT-5.6 Luna and GPT-6 Luna at medium effort · 15 December 2026

## Results for the paper

For both tasks, the batch size with the lowest mean latency differed by model. GPT-5.6 Luna was fastest at K=4, with mean times of 5.67 s for sentiment and 5.93 s for extraction. GPT-6 Luna was fastest at K=8 (4.94 s and 6.98 s, respectively). The differences between neighboring settings were sometimes small. For example, GPT-5.6 Luna extraction averaged 5.93 ± 0.47 s at K=4 and 6.26 ± 0.37 s at K=8. These are descriptive comparisons from five repetitions.

Both models achieved their lowest mean API-equivalent cost at K=50. Compared with K=1, GPT-5.6 Luna reduced cost by 62.3% for sentiment and 68.5% for extraction, while increasing latency by 49.0% and 52.9%. GPT-6 Luna reduced cost by 70.7% and 45.9%, respectively. K=2 increased cost for both models on both tasks.

On sentiment, GPT-5.6 Luna scored 237/250 unbatched, 244/250 at K=2 and 250/250 at every larger K. GPT-6 Luna scored 245/250 unbatched and 250/250 at every batched setting. All 19 GPT-5.6 Luna errors were neutral reviews classified as positive, confined to four reviews (3, 6, 12 and 15). GPT-6 Luna's five errors were on reviews 3 and 6. Because examples and ordering were fixed, the gains may depend on which reviews appear together.

Both models returned the correct email for all 1,500 extraction decisions each. GPT-5.6 Luna required no parser recovery or fallback on either task. GPT-6 Luna made 106 additional calls on extraction, including a 50-item retry in one K=50 run. The [GPT-6 evaluation](../sweep-gpt-6-luna-medium-n50/README.md) details those events.

![Mean accuracy, latency and cost by task and model](comparison.png)

[Comparison PDF](comparison.pdf) · [Both models in CSV](comparison.csv) · [Individual errors](errors.csv) · [GPT-5.6 token and cost breakdown](tokens_and_cost.pdf)

## GPT-5.6 Luna measurements

Means per 50 items. Time is in seconds with sample SD. Cost is in thousandths of a US dollar. Reasoning tokens are included in output.

| Task | K | Accuracy | Input | Output | Reasoning | Time ± SD | Cost (USD × 10⁻³) | Cost change |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Sentiment | 1 | 94.8% | 6,066 | 1,256.0 | 942.8 | 8.33 ± 0.49 | 2.720 | Baseline |
| Sentiment | 2 | 97.6% | 7,909 | 2,335.0 | 1,611.6 | 8.29 ± 0.59 | 4.384 | +61.1% |
| Sentiment | 4 | 100.0% | 4,789 | 1,455.2 | 892.6 | 5.67 ± 0.65 | 2.704 | -0.6% |
| Sentiment | 8 | 100.0% | 3,229 | 1,091.2 | 600.2 | 6.71 ± 1.09 | 1.955 | -28.1% |
| Sentiment | 16 | 100.0% | 2,449 | 864.0 | 412.8 | 7.21 ± 0.79 | 1.527 | -43.9% |
| Sentiment | 50 | 100.0% | 1,669 | 575.4 | 162.4 | 12.42 ± 2.16 | 1.024 | -62.4% |
| Extraction | 1 | 100.0% | 7,296 | 2,239.0 | 1,549.0 | 11.04 ± 1.84 | 4.146 | Baseline |
| Extraction | 2 | 100.0% | 8,740 | 2,421.4 | 1,366.8 | 8.60 ± 0.47 | 4.654 | +12.2% |
| Extraction | 4 | 100.0% | 5,427 | 1,604.4 | 695.4 | 5.93 ± 0.47 | 3.011 | -27.4% |
| Extraction | 8 | 100.0% | 3,771 | 1,261.6 | 430.6 | 6.26 ± 0.37 | 2.268 | -45.3% |
| Extraction | 16 | 100.0% | 2,943 | 1,034.8 | 242.8 | 8.29 ± 1.14 | 1.830 | -55.9% |
| Extraction | 50 | 100.0% | 2,115 | 795.0 | 42.0 | 16.89 ± 1.03 | 1.308 | -68.5% |

The 1,000 GPT-5.6 Luna benchmark calls used 282,015 input tokens including 1,920 cached tokens, and 84,665 output tokens including 44,745 reported reasoning tokens. The estimated total was $0.1576554 before calibration. There were no provider or worker errors. The observer truncated 25 response previews. All 3,000 scored outputs were saved and checked against the fixture answers.

The comparison uses [GPT-6 Luna standard pricing](https://developers.openai.com/api/docs/models/gpt-6-luna) of $0.10 per million uncached input tokens, $0.01 for cached input and $0.50 for output. Its total was $0.0679123 before calibration. The difference in dollar estimates reflects both token usage and prices.

## Design and interpretation

The two tasks each used the same 50 hand-written inputs in their original order, repeated five times for each K. This yields 250 decisions per setting from 50 distinct examples. The pilot runs are excluded. We ran sentiment first, then extraction. Within each repetition the harness ran K = 1, 2, 4, 8, 16, 50 in order. Fixed order can confound latency with changes in service conditions. The standard deviations describe run-to-run variation on these examples. They do not quantify generalization to other inputs.

GPT-5.6 Luna was requested through Sigil's ChatGPT plan provider with medium reasoning effort. The slug identifies the requested model. A dated backend snapshot was unavailable. Both Luna sweeps used the same runtime, fixtures, order, provider and requested effort. GPT-6 ran first in a separate session on the same day. Service conditions can affect latency. The two models can use different numbers of reasoning tokens even at the same effort.

Costs use [GPT-5.6 Luna standard API prices](https://developers.openai.com/api/docs/models/gpt-5.6-luna) as a comparison metric. USD per run equals (0.20 × uncached input + 0.02 × cached input + 1.20 × output) / 1,000,000. Reasoning tokens are part of output and count once. The provider forwards output token details when available. Missing reasoning details count as zero in the observer. Subscription usage cannot be inferred from this estimate.

Each run includes all fallback calls, and latency covers program execution including retries. The separate calibration used a short test prompt. Its token count was neither treated as fixed overhead nor included in the reported means. Changes are ratios of means against K=1 within each task. Error bars show one sample standard deviation across the five runs.

## Files and verification

- [summary.csv](summary.csv) contains the means, sample standard deviations and relative changes. [metrics.csv](metrics.csv) contains individual run costs, timing, token details and one-based indices of incorrect answers.
- [sweep.csv](sweep.csv) is the original harness output. [measurements.json](measurements.json) consolidates the ignored per-run results including predictions, gold labels, code hashes and fallback details. [calls.jsonl](calls.jsonl) contains observer records labeled by run, plus calibration. The observer keeps at most 600 characters of each raw reply.
- [provenance.txt](provenance.txt) identifies the base commit, source and fixture hashes, and local versions. [calibration.json](calibration.json) records the separate connectivity check.
- Run `python3 bench/batching/results/sweep-gpt-5.6-luna-medium-n50/analyze.py` with NumPy and Matplotlib to verify the archived records and rebuild the summaries and figure offline. The script checks coverage, token sums, model and error fields, and re-scores outputs using the repository's fixture rules.

## Repeating the live evaluation

Use Jac 0.40.2, install project dependencies and sign in to Sigil. From the repository root in Bash, run the following with a new output directory. This uses plan allowance. The harness checks the 1,000 planned calls before starting. Fallback calls and retries can exceed that number.

```bash
ulimit -s 65536
export SIGIL_CHATGPT_EFFORT=medium
out=$(mktemp -d "$PWD/bench/batching/results/sweep-luna-medium-XXXXXXXX")
mkdir -p "$HOME/.cache/sigil-batching/runs"
wd=$(mktemp -d "$HOME/.cache/sigil-batching/runs/calibrate-XXXXXXXX")
printf '{"mode":"calibrate","model":"chatgpt-plan/gpt-5.6-luna","workdir":"%s","out":"%s/calibration.json"}\n' "$wd" "$out" > "$wd/spec.json"
jac run --no-serve bench/batching/tools/run_one.jac -- "$wd/spec.json"
cat "$out/calibration.json"
# After confirming one successful calibration call
jac run --no-serve bench/batching/tools/sweep.jac -- --live \
  --model chatgpt-plan/gpt-5.6-luna --sizes 50 --ks 1,2,4,8,16,all \
  --runs 5 --max-calls 1000 --out "$out"
```

To archive a new sweep, key each JSON object in `$out/runs` by its filename stem in measurements.json. Match its path to the out field of each spec.json in ~/.cache/sigil-batching/runs/* and collect the adjacent obs.jsonl records into calls.jsonl. Add the filename stem as the cell field, using calibration for the connectivity check. Use analyze.py beside those new results under bench/batching/results. It requires the shared tools and the GPT-6 Luna archive for comparison.
