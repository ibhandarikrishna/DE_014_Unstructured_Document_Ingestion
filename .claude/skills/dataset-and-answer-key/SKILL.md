---
name: dataset-and-answer-key
description: The single fixed CivicGuard AI dataset in dataset/ (600 free-text invoices, 600 JSON work orders, 600-row answer key) - file formats, batches, the 10 injected exceptions with their source IDs, how to upload to the bronze landing volume, and how to keep expected_results.csv test-only. Use whenever reading, uploading, querying or reasoning about the sample data, batch counts, demo IDs or expected outcomes. Data is never generated or modified.
---

# Dataset and answer key

There is **one fixed dataset**. It is not generated, regenerated or edited by any notebook or script. Every run, test and demo uses these exact files.

## Files

Inputs live in `dataset/inputs/` (the only folder the bundle syncs); the answer key lives in `dataset/answer_key/` and is never synced or staged.

| File | Format | Rows | Batches |
|---|---|---:|---|
| `inputs/invoices_initial.txt` | pipe-delimited with header `source_id\|batch_id\|event_time\|arrival_time\|document_text` (CRLF) | 300 | history 200, clean 100 |
| `inputs/work_orders_initial.jsonl` | one JSON object per line: `source_id, batch_id, event_time, arrival_time, work_order_id, department, site, contractor, approved_amount, currency, status` | 300 | history 200, clean 100 |
| `inputs/invoices_fault.txt` | as above | 300 | fault 300 |
| `inputs/work_orders_fault.jsonl` | as above | 300 | fault 300 |
| `answer_key/expected_results.csv` | answer key, one row per invoice receipt | 600 | all |

Times are ISO 8601 with `+05:30`. IDs: invoices `DOC-nnn`, orders `ORD-nnn`. 598 distinct invoice texts: DOC-049 and DOC-050 repeat the exact text of DOC-039 and DOC-040.

## Expected outcomes

| Batch | Receipts | Published | Held | Duplicate |
|---|---:|---:|---:|---:|
| history | 200 | 200 | 0 | 0 |
| clean | 100 | 100 | 0 | 0 |
| fault | 300 | 290 | 8 | 2 |
| **Total** | **600** | **590** | **8** | **2** |

Excess under review: **INR 80,000** (INV-501 only). Work orders: 600 received = 599 conforming + 1 schema exception (WO-108). History baseline: median 9,000, MAD 500.

## Demo and exception IDs

| Source | Invoice | Order | Expected | Rule codes |
|---|---|---|---|---|
| DOC-031 | INV-431 | WO-031 | PUBLISHED (valid demo, clean batch) | - |
| DOC-041 | INV-501 | WO-101 | HELD, excess 80,000 | `OVER_LIMIT`, `AMOUNT_ANOMALY` |
| DOC-042 | INV-502 | WO-102 | HELD (15,000 vs 20,000) | `AMOUNT_ANOMALY` |
| DOC-043 | INV-503 | WO-103 | HELD | `MISSING_TOTAL` |
| DOC-044 | INV-504 | WO-104 | HELD (`INR 9O,OOO`) | `INVALID_TOTAL` |
| DOC-045 | INV-505 | WO-105 | HELD (> 24 h late) | `LATE_ARRIVAL` |
| DOC-046 | INV-506 | WO-999 | HELD | `WORK_ORDER_NOT_FOUND` |
| DOC-047 | INV-507 | WO-107 | HELD | `CONTRACTOR_MISMATCH` |
| DOC-048 | INV-508 | WO-108 | HELD (`sanctioned_amount`) | `SCHEMA_DRIFT` |
| DOC-049 | INV-439 | WO-039 | DUPLICATE of DOC-039 | `DUPLICATE_INVOICE` |
| DOC-050 | INV-440 | WO-040 | DUPLICATE of DOC-040 | `DUPLICATE_INVOICE` |

Retry demo: simulate a timeout on the first extraction of DOC-042 (INV-502); after retry it must be HELD for `AMOUNT_ANOMALY`, not the timeout.

## Stage to the landing volume (01)

Run `civicguard_setup` once. The `civicguard_bronze` job creates `bronze.landing` if missing, stages the selected pair from the bundle's `files/dataset/inputs` folder and runs 02.

1. Run the Bronze job for `history` to stage `invoices_initial.txt` and `work_orders_initial.jsonl`, then run 03 to 06.
2. Repeat for `clean` using the same pair.
3. Repeat for `fault` to stage `invoices_fault.txt` and `work_orders_fault.jsonl`.
4. Replay = rerun with the files unchanged. Never edit or re-save a file (a changed byte = a new payload version).

Answer key: before running 09, create the managed volume `test_only` under `krishna_bhandari.monitoring` and upload `dataset/answer_key/expected_results.csv` **only** there (`/Volumes/krishna_bhandari/monitoring/test_only/`). Only `09_test_evidence.sql` loads it (into `monitoring.test_answer_key`). It never enters the landing volume, prompts, validation, scoring or publishing.

## Answer-key semantics

Columns: `source_id, batch_id, invoice_id, work_order_id, contractor, invoice_date, currency, total_text, invoice_amount, approved_amount, excess_amount, disposition, rule_codes, anomaly_label, duplicate_of`.

- `rule_codes` are `|`-separated; blank = none.
- Blank amounts mean unavailable or not applicable, **not zero**.
- `anomaly_label`: blank for history and the 8 non-amount exceptions (excluded from evaluation); `false` for 100 clean + 290 normal fault; `true` for DOC-041, DOC-042 → **392 labelled cases**.

Load in 09 with `read_files('/Volumes/krishna_bhandari/monitoring/test_only/expected_results.csv', format => 'csv', header => true)` and cast explicitly (`nullif(x, '')` before `try_cast`, `split(rule_codes, '\\|')`).
