# Optional captions

**Batch size by objective.** Selected batch sizes minimize mean latency, minimize estimated token cost, or minimize estimated cost subject to mean latency no greater than the unbatched baseline. Each setting must match or exceed baseline mean accuracy. Percent changes are relative to K = 1 for the same model and task.

**Latency and accuracy.** Lines show mean end-to-end latency for 50 items over five runs. Error bars show one sample standard deviation. Accuracy is the share of correct final outputs after any retries, with 250 decisions per model, task and batch size on 50 distinct inputs.

**Estimated input and output costs.** Bars show mean API-equivalent cost per 50 items in thousandths of a US dollar, including retries. Error bars show one sample standard deviation of total cost. Each model row uses a different scale. Diamonds show Claude Haiku cost with all input priced as uncached.

## Methods note for the two cost figures

The experiments used subscriptions. All costs are estimates at standard API rates. Claude Code recorded the Haiku alias without the exact version or per-run cache mix. The reference scenario uses Haiku 5.5 prices and assumes 684 cached tokens per call at K = 1 and 16, and 677 at other batch sizes. The GPT models used medium reasoning effort and recorded cache counts.
