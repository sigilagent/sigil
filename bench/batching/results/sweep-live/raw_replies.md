# Raw batched replies: sweep-live

From each run's `obs.jsonl` (first 600 characters of every reply) in the local cache `~/.cache/sigil-batching/runs`. 150 runs found. Batched calls whose count differs from the run's own `_BATCH_STATS`: 0.

## 1. The shape of each batched reply's first item

- **declared:** `id` + `result` only, the shape the batched slot asks for.
- **`result` + extra keys:** the reply added fields of its own. Usually either the answer is under `result` and a report of the work in the extra field (`note`, `output`, `landed`, ...), or the answer is in the extra field (`label`, `sentiment`, `email`) and `result` holds the report.
- **no `result`:** the answer went under another key only. Conversion fills the default `""`, and the validator rejects every item of the chunk as ill_typed.

| program | K | batched replies | declared | `result` + extra keys | no `result` | extra keys seen |
|---|---|---|---|---|---|---|
| field_extract | 2 | 190 | 174 | 16 | 0 | `summary` 4, `email` 3, `output` 3, `action` 2, `output_location` 2, `output_landed` 1, `landed_in` 1 |
| field_extract | 4 | 100 | 91 | 7 | 2 | `email` 5, `output` 3, `summary` 2, `note` 1 |
| field_extract | 8 | 55 | 49 | 5 | 1 | `email` 4, `summary` 1, `output` 1, `output_location` 1 |
| field_extract | all | 15 | 14 | 1 | 0 | `email` 1 |
| review_sentiment | 2 | 190 | 145 | 39 | 6 | `sentiment` 18, `label` 15, `output` 9, `note` 3, `details` 1, `landed` 1 |
| review_sentiment | 4 | 100 | 57 | 35 | 8 | `sentiment` 16, `output` 15, `label` 13, `note` 2 |
| review_sentiment | 8 | 55 | 28 | 22 | 5 | `sentiment` 17, `label` 6, `output` 3, `output_location` 1 |
| review_sentiment | all | 15 | 6 | 6 | 3 | `sentiment` 5, `label` 4 |

One example per shape (first 200 characters):

- `id+email+summary` (field_extract_n20_k4_r1.json): `{"schema_object_wrapper":[{"id":8,"email":"kim.minji@naver.com","summary":"Extracted the customer's email from the subscription record and returned it inline."},{"id":9,"email":"rafael.souza@uol.com.b`
- `id+label` (review_sentiment_n20_kall_r0.json): `{"schema_object_wrapper": [{"id": 0, "label": "positive"}, {"id": 1, "label": "negative"}, {"id": 2, "label": "neutral"}, {"id": 3, "label": "negative"}, {"id": 4, "label": "positive"}, {"id": 5, "lab`
- `id+label+output` (review_sentiment_n20_k4_r3.json): `{"schema_object_wrapper":[{"id":12,"label":"negative","output":"returned inline"},{"id":13,"label":"positive","output":"returned inline"},{"id":14,"label":"neutral","output":"returned inline"},{"id":1`
- `id+note+sentiment` (review_sentiment_n50_k2_r1.json): `{"schema_object_wrapper":[{"id":44,"sentiment":"positive","note":"Classified review as positive; output returned inline in this response."},{"id":45,"sentiment":"neutral","note":"Classified review as `
- `id+output+sentiment` (review_sentiment_n50_k2_r1.json): `{"schema_object_wrapper":[{"id":26,"sentiment":"negative","output":"returned inline"},{"id":27,"sentiment":"positive","output":"returned inline"}]}`
- `id+result+action` (field_extract_n20_k2_r0.json): `{"schema_object_wrapper":[{"id":12,"result":"ewa.nowak@wp.pl","action":"Extracted the customer's email from the feedback form record; returned inline."},{"id":13,"result":"ahmed.saleh@hotmail.com","ac`
- `id+result+details` (review_sentiment_n50_k2_r0.json): `{"schema_object_wrapper": [{"id": 46, "result": "negative", "details": "Classified sentiment as negative; output returned inline in this response."}, {"id": 47, "result": "positive", "details": "Class`
- `id+result+email` (field_extract_n20_k2_r2.json): `{"schema_object_wrapper":[{"id":0,"email":"dana.whitfield@northwind.io","result":"Extracted the customer's email dana.whitfield@northwind.io and returned it inline; no file written. Ignored support@sh`
- `id+result+label` (review_sentiment_n20_k2_r0.json): `{"schema_object_wrapper": [{"id": 18, "label": "negative", "result": "Classified as negative. The review is sarcastic: the 'waterproof' watch fogged up in the shower, and the closing praise is ironic.`
- `id+result+landed` (review_sentiment_n50_k2_r4.json): `{"schema_object_wrapper":[{"id":0,"result":"positive","landed":"inline in this response"},{"id":1,"result":"negative","landed":"inline in this response"}]}`
- `id+result+landed_in` (field_extract_n50_k2_r3.json): `{"schema_object_wrapper":[{"id":30,"result":"zara.khan@btinternet.com","landed_in":"inline response"},{"id":31,"result":"lucia.fdez@telefonica.net","landed_in":"inline response"}]}`
- `id+result+note` (field_extract_n50_k4_r1.json): `{"schema_object_wrapper":[{"id":24,"result":"omar.haddad@inbox.lv","note":"Extracted customer email; ignored finance@payflow.com. Output returned in schema_object_wrapper."},{"id":25,"result":"mei.lin`
- `id+result+output` (field_extract_n20_k4_r3.json): `{"schema_object_wrapper":[{"id":0,"result":"dana.whitfield@northwind.io","output":"returned inline"},{"id":1,"result":"marcus.ito88@mailbox.org","output":"returned inline"},{"id":2,"result":"priya.ram`
- `id+result+output_landed` (field_extract_n50_k2_r2.json): `{"schema_object_wrapper":[{"id":36,"result":"kwame.mensah@ghana.com","output_landed":"inline in this response"},{"id":37,"result":"sara.lindqvist@bredband.net","output_landed":"inline in this response`
- `id+result+output_location` (field_extract_n20_k2_r3.json): `{"schema_object_wrapper": [{"id": 10, "result": "grace.okafor@yahoo.co.uk", "output_location": "inline in this response"}, {"id": 11, "result": "hiro.tanaka@docomo.ne.jp", "output_location": "inline i`
- `id+result+sentiment` (review_sentiment_n20_k2_r1.json): `{"schema_object_wrapper": [{"id": 8, "sentiment": "neutral", "result": "Classified review r09 as neutral. Output returned in this response only; nothing written to disk."}, {"id": 9, "sentiment": "neg`
- `id+result+summary` (field_extract_n20_k2_r0.json): `{"schema_object_wrapper":[{"id":14,"result":"clara.moreau@orange.fr","summary":"Extracted the customer's email from the record and ignored no other addresses. Output returned inline in this response."`
- `id+sentiment` (review_sentiment_n20_kall_r2.json): `{"schema_object_wrapper": [{"id": 0, "sentiment": "positive"}, {"id": 1, "sentiment": "negative"}, {"id": 2, "sentiment": "neutral"}, {"id": 3, "sentiment": "negative"}, {"id": 4, "sentiment": "positi`

## 2. Whole-chunk ill_typed events, by the shape of their reply

| program | K | events | shapes |
|---|---|---|---|
| field_extract | 4 | 2 | `id+email+summary` 2 |
| field_extract | 8 | 1 | `id+email+summary` 1 |
| review_sentiment | 2 | 6 | `id+sentiment` 3, `id+output+sentiment` 1, `id+note+sentiment` 1, `id+label` 1 |
| review_sentiment | 4 | 8 | `id+sentiment` 3, `id+label+output` 2, `id+label` 2, `id+output+sentiment` 1 |
| review_sentiment | 8 | 5 | `id+sentiment` 3, `id+label` 2 |
| review_sentiment | all | 3 | `id+sentiment` 2, `id+label` 1 |

## 3. Reply size against completion tokens

| calls | count | reply characters | completion tokens | characters per completion token |
|---|---|---|---|---|
| per-item | 900 | 12341 | 14004 | 0.88 |
| batched | 720 | 260129 | 337558 | 0.77 |
