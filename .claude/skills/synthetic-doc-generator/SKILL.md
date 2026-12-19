---
name: synthetic-doc-generator
description: Build or change CivicGuard AI's reproducible synthetic dataset - notebook 01_generate_dataset.sql that recreates the free-text invoice feed, the JSON work-order feed (batches history/clean/fault) and the separate answer key from the files in dataset/, with no AI calls. Use when touching dataset/*.txt, *.jsonl, expected_results.csv, landing tables, batch definitions or injected faults.
---

# Synthetic dataset generator (notebook 01)

Two supported routes into Bronze; both use the **same rows** from `dataset/`:

1. **Primary (README "Sample dataset")**: upload the four input files *as supplied* to `/Volumes/krishna_bhandari/bronze/landing/` (initial pair first, fault pair after the clean run) and read them with `read_files` in notebook 02 (see `bronze-ingestion`).
2. **Reproducibility (PLAN.md section 3)**: `01_generate_dataset.sql` recreates the same rows as deterministic SQL so a reviewer needs no upload. Regeneration makes **no AI calls**.

Answer key: upload `expected_results.csv` to a **separate** path, `/Volumes/krishna_bhandari/monitoring/test_only/` (`CREATE VOLUME IF NOT EXISTS krishna_bhandari.monitoring.test_only`), and load it into `monitoring.test_answer_key` only from notebook 09. Never put it in the landing volume. Blank amounts mean unavailable or not applicable (not zero); blank `anomaly_label` means excluded from scoring evaluation.

## Canonical files in `dataset/`

| File | Format | Rows |
|---|---|---|
| `invoices_initial.txt` | pipe-delimited: `source_id\|batch_id\|event_time\|arrival_time\|document_text` | 40 (history 30 + clean 10) |
| `invoices_fault.txt` | same | 10 (fault) |
| `work_orders_initial.jsonl` | one JSON object per line, includes `source_id, batch_id, event_time, arrival_time` + order fields | 40 |
| `work_orders_fault.jsonl` | same | 10 |
| `expected_results.csv` | answer key, one row per invoice receipt | 50 |

Answer-key columns: `source_id, batch_id, invoice_id, work_order_id, contractor, invoice_date, currency, total_text, invoice_amount, approved_amount, excess_amount, disposition, rule_codes ('|'-separated), anomaly_label (true/false/blank), duplicate_of`.

Before generating, validate the CSV has 15 fields on every line (a quoted-comma-aware parser, not `split(',')`). Any line with a different count is a data bug: fix it in the file, don't work around it in SQL.

## Batches and injected faults

| Batch | Invoices | Orders | Purpose |
|---|---:|---:|---|
| `history` | 30 | 30 | Valid baseline: six each at 8,000 / 8,500 / 9,000 / 9,500 / 10,000 (median 9,000, MAD 500) |
| `clean` | 10 | 10 | New valid invoices: incremental publish, false-positive check |
| `fault` | 10 | 10 | Run only after clean |

Fault batch (DOC-041 to DOC-050): INV-501 90,000 vs 10,000 (`OVER_LIMIT|AMOUNT_ANOMALY`); INV-502 15,000 vs 20,000 (`AMOUNT_ANOMALY` only); missing total (`MISSING_TOTAL`); `INR 9O,OOO` (`INVALID_TOTAL`); arrival > 24 h after event (`LATE_ARRIVAL`); WO-999 absent (`WORK_ORDER_NOT_FOUND`); wrong contractor (`CONTRACTOR_MISMATCH`); WO-108 uses `sanctioned_amount` (`SCHEMA_DRIFT`); DOC-049/050 resend INV-439/440 under new source IDs (`DUPLICATE`). Each fault changes **one** thing; other fields stay valid. Expect 49 conforming orders + 1 schema exception, and 3 supplied fault orders with no invoice.

## Target tables

```sql
CREATE TABLE IF NOT EXISTS krishna_bhandari.bronze.landing_invoices (
  source_id STRING, batch_id STRING, event_time TIMESTAMP, arrival_time TIMESTAMP, document_text STRING);
CREATE TABLE IF NOT EXISTS krishna_bhandari.bronze.landing_work_orders (
  source_id STRING, batch_id STRING, event_time TIMESTAMP, arrival_time TIMESTAMP, raw_json STRING);  -- full original line
CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.test_answer_key (
  source_id STRING, batch_id STRING, invoice_id STRING, work_order_id STRING, contractor STRING,
  invoice_date DATE, currency STRING, total_text STRING, invoice_amount DECIMAL(18,2),
  approved_amount DECIMAL(18,2), excess_amount DECIMAL(18,2), disposition STRING,
  rule_codes ARRAY<STRING>, anomaly_label BOOLEAN, duplicate_of STRING);
```

Landing tables simulate the source systems; Bronze is what the pipeline receives. Keep work orders as the **raw JSON string** so schema drift is detected later, not lost at generation.

## Generator pattern (idempotent)

```sql
MERGE INTO krishna_bhandari.bronze.landing_invoices t
USING (SELECT * FROM VALUES
  ('DOC-001','history',TIMESTAMP'2026-11-01T09:10:00+05:30',TIMESTAMP'2026-11-01T09:25:00+05:30',
   'ABC Electricals - Invoice INV-401 dated 1 November 2026. ...'),
  ...
  AS v(source_id, batch_id, event_time, arrival_time, document_text)) s
ON t.source_id = s.source_id
WHEN NOT MATCHED THEN INSERT *;
```

- Produce the VALUES lists from the `dataset/` files with a small local script so the SQL and files can't drift; escape single quotes by doubling them.
- Same for work orders (`raw_json` = the exact line) and the answer key (`split(rule_codes,'\\|')`, empty strings → NULL).
- End the notebook with counts per table and batch: expect 50 / 50 / 50 and 30-10-10 per batch.
- Re-running must leave counts unchanged.

The plan also allows AI-drafted invoice **styles** (itemised bill, email, payment request); those templates are already baked into the text, so regeneration never calls a model.
