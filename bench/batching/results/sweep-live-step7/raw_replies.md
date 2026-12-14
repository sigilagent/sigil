# Raw batched replies: sweep-live-step7

From each run's `obs.jsonl` (first 600 characters of every reply) in the local cache `~/.cache/sigil-batching/runs`. 120 runs found. Batched calls whose count differs from the run's own `_BATCH_STATS`: 0.

## 1. The shape of each batched reply's first item

- **declared:** `id` + `result` only, the shape the batched slot asks for.
- **`result` + extra keys:** the reply added fields of its own. Usually either the answer is under `result` and a report of the work in the extra field (`note`, `output`, `landed`, ...), or the answer is in the extra field (`label`, `sentiment`, `email`) and `result` holds the report.
- **no `result`:** the answer went under another key only. Conversion fills the default `""`, and the validator rejects every item of the chunk as ill_typed.

| program | K | batched replies | declared | `result` + extra keys | no `result` | extra keys seen |
|---|---|---|---|---|---|---|
| field_extract | 2 | 190 | 190 | 0 | 0 | – |
| field_extract | 4 | 100 | 100 | 0 | 0 | – |
| field_extract | 8 | 55 | 55 | 0 | 0 | – |
| field_extract | all | 15 | 15 | 0 | 0 | – |
| review_sentiment | 2 | 190 | 190 | 0 | 0 | – |
| review_sentiment | 4 | 100 | 100 | 0 | 0 | – |
| review_sentiment | 8 | 55 | 55 | 0 | 0 | – |
| review_sentiment | all | 15 | 15 | 0 | 0 | – |

## 2. Whole-chunk ill_typed events, by the shape of their reply

None.

## 3. Reply size against completion tokens

| calls | count | reply characters | completion tokens | characters per completion token |
|---|---|---|---|---|
| per-item | 0 | 0 | 0 | – |
| batched | 720 | 137688 | 261901 | 0.53 |
