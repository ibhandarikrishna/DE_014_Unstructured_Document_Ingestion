---
name: bronze-ingestion
description: Build CivicGuard AI notebook 02_bronze_ingestion.sql - incremental, replay-safe landing of one batch of invoice text (pipe-delimited) and work-order JSON lines, read with read_files from the bronze landing volume, into append-only Bronze Delta tables using MERGE on feed + source ID + payload hash, with run IDs, new-vs-replayed tracking and monitoring.pipeline_runs logging. Use when writing Bronze tables, run/batch parameters, payload hashing, replay or versioning logic, or the run log.
---

# Bronze ingestion (notebook 02)

Bronze answers "what exactly did we receive, from where, and when?" It keeps **every** payload, including invalid ones, and is never updated or deleted.

## Tables

```sql
CREATE TABLE IF NOT EXISTS krishna_bhandari.bronze.raw_documents (
  feed STRING, source_id STRING, batch_id STRING, payload_hash STRING,
  document_text STRING, event_time TIMESTAMP, arrival_time TIMESTAMP,
  first_run_id STRING, ingested_at TIMESTAMP);

CREATE TABLE IF NOT EXISTS krishna_bhandari.bronze.raw_work_orders (
  feed STRING, source_id STRING, batch_id STRING, payload_hash STRING,
  raw_json STRING, event_time TIMESTAMP, arrival_time TIMESTAMP,
  first_run_id STRING, ingested_at TIMESTAMP);

CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.pipeline_runs (
  run_id STRING, batch_id STRING, stage STRING, status STRING,      -- RUNNING / SUCCEEDED / FAILED / SKIPPED
  started_at TIMESTAMP, ended_at TIMESTAMP,
  rows_in BIGINT, rows_new BIGINT, rows_replayed BIGINT, rows_out BIGINT,
  affected_ids ARRAY<STRING>, error_category STRING,                -- SOURCE_DATA / DEPENDENCY / TECHNICAL
  error_message STRING, retry_of_run_id STRING);
```

## Parameters and run ID

```sql
-- :batch_id is a notebook parameter (history / clean / fault)
DECLARE OR REPLACE VARIABLE v_run_id STRING DEFAULT uuid();
INSERT INTO krishna_bhandari.monitoring.pipeline_runs (run_id, batch_id, stage, status, started_at)
VALUES (v_run_id, :batch_id, 'bronze', 'RUNNING', current_timestamp());
```

A new `v_run_id` per attempt (prefixed so it never collides with a `run_id` column). Pass it to later notebooks (or look up the latest `bronze` run for the batch).

## Source: files uploaded to the volume (README "Sample dataset")

Upload the four `dataset/` input files (never `expected_results.csv`) to the managed volume `/Volumes/krishna_bhandari/bronze/landing/`: the initial pair first, the fault pair after the clean run. Read them through two temp views so the MERGE below doesn't care where the data came from:

```sql
CREATE VOLUME IF NOT EXISTS krishna_bhandari.bronze.landing;

CREATE OR REPLACE TEMP VIEW src_invoices AS
SELECT source_id, batch_id,
       CAST(event_time AS TIMESTAMP) AS event_time, CAST(arrival_time AS TIMESTAMP) AS arrival_time,
       document_text, _metadata.file_path AS source_file
FROM read_files('/Volumes/krishna_bhandari/bronze/landing/invoices_*.txt',
                format => 'csv', header => true, sep => '|',
                schema => 'source_id STRING, batch_id STRING, event_time STRING, arrival_time STRING, document_text STRING')
WHERE batch_id = :batch_id;

CREATE OR REPLACE TEMP VIEW src_work_orders AS
SELECT get_json_object(value, '$.source_id') AS source_id, get_json_object(value, '$.batch_id') AS batch_id,
       CAST(get_json_object(value, '$.event_time') AS TIMESTAMP)   AS event_time,
       CAST(get_json_object(value, '$.arrival_time') AS TIMESTAMP) AS arrival_time,
       value AS raw_json, _metadata.file_path AS source_file          -- raw line kept; parsed only in Silver
FROM read_files('/Volumes/krishna_bhandari/bronze/landing/work_orders_*.jsonl', format => 'text')
WHERE get_json_object(value, '$.batch_id') = :batch_id;
```

Only `document_text` ever goes to AI; the other invoice columns are receipt metadata. If you use the `01_generate_dataset.sql` landing tables instead, redefine only these two views. Optionally add `source_file` to both Bronze tables for file-level lineage.

## Replay-safe MERGE

```sql
MERGE INTO krishna_bhandari.bronze.raw_documents t
USING (
  SELECT 'invoice' AS feed, source_id, batch_id, sha2(document_text, 256) AS payload_hash,
         document_text, event_time, arrival_time
  FROM src_invoices
) s
ON t.feed = s.feed AND t.source_id = s.source_id AND t.payload_hash = s.payload_hash
WHEN NOT MATCHED THEN INSERT (feed, source_id, batch_id, payload_hash, document_text, event_time,
                              arrival_time, first_run_id, ingested_at)
VALUES (s.feed, s.source_id, s.batch_id, s.payload_hash, s.document_text, s.event_time,
        s.arrival_time, v_run_id, current_timestamp());
```

Work orders: identical, `feed = 'work_order'`, `payload_hash = sha2(raw_json, 256)`, and **no JSON parsing here**.

Semantics:
- Unchanged replay → matched → nothing inserted.
- Same `source_id`, **changed** payload → new row (a new raw version for review); downstream flags it.
- `first_run_id` shows which run first received the receipt.

## Track new vs replayed, then close the run

```sql
WITH incoming AS (SELECT source_id, sha2(document_text,256) h FROM src_invoices)
SELECT count(*) AS rows_in,
       count_if(r.first_run_id = v_run_id) AS rows_new,
       count_if(r.first_run_id <> v_run_id) AS rows_replayed
FROM incoming i JOIN krishna_bhandari.bronze.raw_documents r
  ON r.feed='invoice' AND r.source_id = i.source_id AND r.payload_hash = i.h;
```

Insert a `SUCCEEDED` row with those counts (or `FAILED` with `error_category='TECHNICAL'`). Do the same for work orders.

**Resume rule:** later stages select work with anti-joins on their own output tables, not on "rows new in this run". A receipt that already exists in Bronze but never finished extraction or validation still gets processed.

## Checks

- [ ] Re-run the same batch: `rows_new = 0`, Bronze counts unchanged, one extra run row.
- [ ] Bronze has invoice 30/40/50 cumulative after history/clean/fault, same for work orders.
- [ ] Invalid inputs (missing total, `9O,OOO`, `sanctioned_amount`) are present in Bronze unchanged.
