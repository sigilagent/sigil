# Raw batched replies: sweep-live-step6

From each run's `obs.jsonl` (first 600 characters of every reply) in the local cache `~/.cache/sigil-batching/runs`. 150 runs found. Batched calls whose count differs from the run's own `_BATCH_STATS`: 0.

## 1. The shape of each batched reply's first item

- **declared:** `id` + `result` only, the shape the batched slot asks for.
- **`result` + extra keys:** the reply added fields of its own. Usually either the answer is under `result` and a report of the work in the extra field (`note`, `output`, `landed`, ...), or the answer is in the extra field (`label`, `sentiment`, `email`) and `result` holds the report.
- **no `result`:** the answer went under another key only. Conversion fills the default `""`, and the validator rejects every item of the chunk as ill_typed.

| program | K | batched replies | declared | `result` + extra keys | no `result` | extra keys seen |
|---|---|---|---|---|---|---|
| field_extract | 2 | 190 | 187 | 0 | 3 | `email` 3 |
| field_extract | 4 | 100 | 94 | 0 | 6 | `email` 6 |
| field_extract | 8 | 55 | 53 | 0 | 2 | `email` 2 |
| field_extract | all | 15 | 15 | 0 | 0 | – |
| review_sentiment | 2 | 190 | 169 | 0 | 21 | `sentiment` 11, `label` 10 |
| review_sentiment | 4 | 100 | 72 | 0 | 28 | `sentiment` 17, `label` 11 |
| review_sentiment | 8 | 55 | 34 | 0 | 21 | `sentiment` 17, `label` 4 |
| review_sentiment | all | 15 | 3 | 0 | 12 | `label` 7, `sentiment` 5 |

One example per shape (first 200 characters):

- `id+email` (field_extract_n50_k2_r1.json): `{"schema_object_wrapper":[{"id":20,"email":"ana.pereira@sapo.pt"},{"id":21,"email":"peter.hansen@mail.dk"}]}`
- `id+label` (review_sentiment_n20_k2_r2.json): `{"schema_object_wrapper":[{"id":0,"label":"positive"},{"id":1,"label":"negative"}]}`
- `id+sentiment` (review_sentiment_n20_k2_r1.json): `{"schema_object_wrapper": [{"id": 0, "sentiment": "positive"}, {"id": 1, "sentiment": "negative"}]}`

## 2. Whole-chunk ill_typed events, by the shape of their reply

| program | K | events | shapes |
|---|---|---|---|
| field_extract | 2 | 3 | `id+email` 3 |
| field_extract | 4 | 6 | `id+email` 6 |
| field_extract | 8 | 2 | `id+email` 2 |
| review_sentiment | 2 | 21 | `id+sentiment` 11, `id+label` 10 |
| review_sentiment | 4 | 28 | `id+sentiment` 17, `id+label` 11 |
| review_sentiment | 8 | 21 | `id+sentiment` 17, `id+label` 4 |
| review_sentiment | all | 12 | `id+label` 7, `id+sentiment` 5 |

## 3. Reply size against completion tokens

| calls | count | reply characters | completion tokens | characters per completion token |
|---|---|---|---|---|
| per-item | 1442 | 16945 | 22064 | 0.77 |
| batched | 720 | 136894 | 245886 | 0.56 |
