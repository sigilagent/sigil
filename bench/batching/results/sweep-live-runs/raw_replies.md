# Raw batched replies: sweep-live-runs

From each run's `obs.jsonl` (first 600 characters of every reply) in the local cache `~/.cache/sigil-batching/runs`. 75 runs found. Batched calls whose count differs from the run's own `_BATCH_STATS`: 0.

## 1. The shape of each batched reply's first item

- **declared:** `id` + `result` only, the shape the batched slot asks for.
- **`result` + extra keys:** the reply added fields of its own. Usually either the answer is under `result` and a report of the work in the extra field (`note`, `output`, `landed`, ...), or the answer is in the extra field (`label`, `sentiment`, `email`) and `result` holds the report.
- **no `result`:** the answer went under another key only. Conversion fills the default `""`, and the validator rejects every item of the chunk as ill_typed.

| program | K | batched replies | declared | `result` + extra keys | no `result` | extra keys seen |
|---|---|---|---|---|---|---|
| review_sentiment | 2 | 190 | 158 | 0 | 32 | `sentiment` 19, `label` 13 |
| review_sentiment | 4 | 100 | 67 | 0 | 33 | `sentiment` 21, `label` 12 |
| review_sentiment | 8 | 55 | 36 | 0 | 19 | `sentiment` 17, `label` 2 |
| review_sentiment | all | 15 | 10 | 0 | 5 | `sentiment` 3, `label` 2 |

One example per shape (first 200 characters):

- `id+label` (review_sentiment_n20_k2_r0.json): `{"schema_object_wrapper": [{"id": 14, "label": "positive"}, {"id": 15, "label": "positive"}]}`
- `id+sentiment` (review_sentiment_n20_k2_r0.json): `{"schema_object_wrapper": [{"id": 12, "sentiment": "positive"}, {"id": 13, "sentiment": "positive"}]}`

## 2. Whole-chunk ill_typed events, by the shape of their reply

| program | K | events | shapes |
|---|---|---|---|
| review_sentiment | 2 | 31 | `id+sentiment` 18, `id+label` 13 |
| review_sentiment | 4 | 32 | `id+sentiment` 20, `id+label` 12 |
| review_sentiment | 8 | 19 | `id+sentiment` 17, `id+label` 2 |
| review_sentiment | all | 5 | `id+sentiment` 3, `id+label` 2 |

## 3. Reply size against completion tokens

| calls | count | reply characters | completion tokens | characters per completion token |
|---|---|---|---|---|
| per-item | 937 | 7323 | 9465 | 0.77 |
| batched | 360 | 58530 | 111025 | 0.53 |
