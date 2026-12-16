# Selecting a batch size for 50 items

[Six-page figure set](batching_results.pdf) · [Objective-specific choices](choices.csv) · [Means and sample SDs](means.csv) · [Individual runs](runs.csv)

## Results for the paper

Across three model configurations and two tasks, the lowest mean latency occurred at K=4 or K=8. GPT-6.2 Sol was fastest at K=4 on both tasks. GPT-6 Luna was fastest at K=8 on both tasks. Claude Haiku was fastest at K=8 on sentiment and K=4 on extraction. All settings at K≥2 achieved 250/250 correct predictions per task and model after validation and any fallbacks. The same 50 items per task were evaluated five times.

For the two OpenAI models, K=8 was the only tested batch size that lowered both mean latency and mean token cost against K=1 in all four model–task combinations. Savings ranged from 8.6% to 38.7% in estimated API cost and 2.9% to 44.4% in time. Sol extraction showed only a small mean time difference (8.19 ± 4.61 s versus 8.43 ± 2.37 s). K=50 minimized mean API-equivalent cost on each OpenAI workload, but took longer than K=1 on all four. When minimizing mean cost subject to matching or beating baseline mean time and accuracy, K=16 was selected in three cases and K=8 for Sol extraction.

The relative price of output makes token totals alone misleading. For example, GPT-6.2 Sol sentiment at K=4 saved 1,277 input tokens ($0.002554 per run) and added 503.2 output tokens ($0.005032). Total tokens fell 12.2%, while estimated cost rose 16.65%. At K=8, savings on input exceeded the added output cost.

## Figures

1. [Batch choices](01_choices.pdf) compares minimum time, minimum estimated cost and minimum cost under the original time budget. Each rule requires at least the unbatched mean accuracy for the same model and task. The time budget uses means and does not guarantee a per-request deadline.
2. [Performance](02_performance.pdf) shows latency with one sample standard deviation and accuracy after fallbacks.
3. [Token counts](03_tokens.pdf) compares reported GPT inputs with Claude inputs after removal of the calibrated Claude Code overhead. Output is unadjusted. All counts include retries.
4. [Token charges](04_cost.pdf) splits the estimated cost into input and output. The unit is one thousandth of a US dollar per 50 items. Input includes any cache reads. Reasoning is included in output exactly once.
5. [Relative changes](05_changes.pdf) shows percentage differences from the corresponding K=1 mean, with the reference rates. Positive values are increases. All source values are in the CSVs.
6. [Claude Code overhead](06_overhead.pdf) separates raw input tokens from estimated prompt content. The K=2 comparison uses the adjusted Claude input and the raw GPT input.

## Prices and sensitivity

These runs used subscriptions. The logs cannot establish actual invoices, subscription usage debits or the marginal dollar cost of another request. Prices below are standard short-context API rates in USD per million tokens, used to value the observed usage. The harness combines items in a prompt. It does not use a provider's asynchronous Batch API.

| Reference | Ordinary input | Cache read | Output |
|---|---:|---:|---:|
| [GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna) | 0.10 | 0.01 | 0.50 |
| [GPT-6.2 Sol](https://developers.openai.com/api/docs/models/gpt-6.2-sol) | 2.00 | 0.10 | 10.00 |
| [Haiku 5.5 scenario](https://platform.claude.com/docs/en/about-claude/pricing) | 0.10 | 0.01 | 0.50 |
| [Haiku 4.5 sensitivity](https://platform.claude.com/docs/en/about-claude/pricing) | 1.00 | 0.10 | 5.00 |

Estimated cost = [(input − reads) × input rate + reads × cache rate + output × output rate] / 1,000,000. No cache writes were reported for the OpenAI runs. Haiku's recorded alias does not identify its version. The 5.5 scenario follows the spending log. The 4.5 scenario scales costs by ten at the same cache mix and preserves rankings. The Claude archives report cache reads and writes only in aggregate across other sizes and settings. Allocating those totals uniformly would mask the effect of a repeated preamble.

For Claude only, the reference calculation assumes each call reuses the measured calibration prefix (677 tokens for K=2,4,8,50 and 684 for K=1,16) and prices all other input at the ordinary input rate. It does not assign undetermined cache writes. In this scenario K=50 saves 19.0% on sentiment and 8.9% on extraction, but no batched setting lowers both cost and time. With fully uncached input K=50 saves 75.0% and 66.2%. Pricing every input token as a cache read would instead increase cost by 46.1% and 52.1%. These stress tests in [haiku_sensitivity.csv](haiku_sensitivity.csv) are assumptions, not a confidence interval. Definitive cache-aware costs would require the original per-run cache and write-duration records and a confirmed version.

## Reproduction

Run `python3 bench/batching/results/paper/three_models/build.py` from the repository root with NumPy and Matplotlib installed. No live model calls are made. The ZIP preserves the relative paths to the input CSVs, so the same command works from the extracted directory.

- Each of the two OpenAI sweeps supplies 60 live rows from its metrics.csv. All use medium reasoning effort. Costs are checked against the archived values.
- Haiku uses 40 N=50 rows from sweep-live-step7/sweep.csv (186d085) plus the 20 N=50 rows from haiku_supplement.csv, copied from f850743 on origin/riley at bench/batching/results/sweep-live-step7-k1-k16/sweep.csv. The latter supplies K=1 and K=16 as in the paper figures. Earlier baselines, pilots, dry runs, sorted datasets and other input sizes are excluded. The Claude measurements span revisions and Claude Code versions. The historical reasoning setting is unknown.
- Results include all 180 runs, with 9,000 predictions over 100 distinct examples. K=50 is the harness's “all” setting. Percent changes are ratios of five-run means. SDs summarize repeated runs on fixed examples. Provider overhead, tokenizer differences, ordering and service conditions limit attribution of cross-model differences. These are descriptive optima among six settings.
