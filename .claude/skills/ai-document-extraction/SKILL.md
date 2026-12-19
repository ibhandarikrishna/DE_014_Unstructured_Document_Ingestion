---
name: ai-document-extraction
description: Build CivicGuard AI notebook 03_ai_extraction.sql - extract invoice ID, work order ID, contractor, date, currency and the VERBATIM total from free-text invoices with Databricks ai_extract (ai_query fallback), once per payload hash and extraction version, with verbatim-evidence checks, retryable technical failures and a simulated transient failure. Use when writing or debugging AI extraction, caching, retries, or AI cost control.
---

# AI extraction (notebook 03)

Bronze `raw_documents` → `silver.extracted_invoices`. Text documents only. `ai_parse_document` / PDFs are a stretch goal.

## Table

```sql
CREATE TABLE IF NOT EXISTS krishna_bhandari.silver.extracted_invoices (
  source_id STRING, batch_id STRING, payload_hash STRING, extraction_version STRING, attempt INT,
  invoice_id STRING, work_order_id STRING, contractor STRING, invoice_date_text STRING,
  currency STRING, total_text STRING,                 -- verbatim, never normalised here
  total_in_document BOOLEAN,                          -- evidence check
  extraction_status STRING,                           -- OK / FAILED
  error_category STRING, error_message STRING,        -- TECHNICAL for AI/service errors
  ai_function STRING, run_id STRING, extracted_at TIMESTAMP);
```

Cache key: (`payload_hash`, `extraction_version`). Bump `extraction_version` (for example `ext-v1` → `ext-v2`) only when labels or prompt change; that is the only thing that triggers re-extraction.

## Step 1: smoke test ONE document (costs about 1 call)

```sql
SELECT source_id, document_text,
       ai_extract(document_text,
         array('invoice_number','work_order_number','contractor_name','invoice_date','currency','total_amount_due')) AS f
FROM krishna_bhandari.bronze.raw_documents
WHERE feed = 'invoice' AND source_id = 'DOC-041';
```

Pass criteria: total = `INR 90,000` (or `90,000`), **not** a line item (30,000 / 60,000); invoice `INV-501`; work order `WO-101`. Then try `DOC-043` (missing total → must be NULL, not invented). If the [ai_extract docs](https://docs.databricks.com/aws/en/sql/language-manual/functions/ai_extract) on this workspace show version 2.1 with citations/confidence, enable it and store the source span for the total; check the docs for the exact signature rather than guessing.

## Step 2: incremental extraction for the batch

```sql
DECLARE OR REPLACE VARIABLE v_run_id STRING DEFAULT uuid();
DECLARE OR REPLACE VARIABLE v_extraction_version STRING DEFAULT 'ext-v1';
DECLARE OR REPLACE VARIABLE v_simulate_failure STRING DEFAULT '';   -- set to a source_id to demo a transient failure

INSERT INTO krishna_bhandari.silver.extracted_invoices
WITH todo AS (                         -- only receipts without a successful extraction for this version
  SELECT d.source_id, d.batch_id, d.payload_hash, d.document_text,
         coalesce(max(e.attempt), 0) + 1 AS attempt
  FROM krishna_bhandari.bronze.raw_documents d
  LEFT JOIN krishna_bhandari.silver.extracted_invoices e
    ON e.source_id = d.source_id AND e.payload_hash = d.payload_hash
   AND e.extraction_version = v_extraction_version
  WHERE d.feed = 'invoice' AND d.batch_id = :batch_id
  GROUP BY ALL
  HAVING count_if(e.extraction_status = 'OK') = 0
), x AS (
  SELECT *, CASE WHEN source_id = v_simulate_failure THEN NULL      -- simulated outage: no AI call made
                 ELSE ai_extract(document_text, array('invoice_number','work_order_number','contractor_name',
                                                      'invoice_date','currency','total_amount_due')) END AS f
  FROM todo
)
SELECT source_id, batch_id, payload_hash, v_extraction_version, attempt,
       upper(trim(f.invoice_number)), upper(trim(f.work_order_number)), trim(f.contractor_name),
       f.invoice_date, upper(trim(f.currency)), trim(f.total_amount_due),
       f.total_amount_due IS NOT NULL AND instr(document_text, trim(f.total_amount_due)) > 0,
       CASE WHEN f IS NULL THEN 'FAILED' ELSE 'OK' END,
       CASE WHEN f IS NULL THEN 'TECHNICAL' END,
       CASE WHEN source_id = v_simulate_failure THEN 'SIMULATED_AI_TIMEOUT'
            WHEN f IS NULL THEN 'AI returned no result' END,
       'ai_extract', v_run_id, current_timestamp()
FROM x;
```

Notes:
- `GROUP BY ALL` + `HAVING` gives "not yet OK" and the next attempt number in one pass: **retries only redo pending work**, and a replay of a finished batch makes **zero AI calls**.
- A **missing field is not a failure**: status `OK` with `total_text` NULL; validation turns it into `MISSING_TOTAL` (source data). Only AI/service errors are `FAILED`/`TECHNICAL` → disposition `RETRY_PENDING`.
- `total_in_document` = the verbatim total really appears in the text. A total that isn't verifiable is treated as `INVALID_TOTAL` in validation; never trust a number the AI rewrote.
- If `ai_extract` errors for the whole statement, the INSERT writes nothing: log the stage `FAILED` with `error_category='TECHNICAL'`, then rerun. The anti-join resumes exactly where it stopped.

## Fallback: ai_query (only if ai_extract picks line items or can't return verbatim text)

```sql
ai_query('system.ai.claude-haiku-5-5',
  concat('Extract fields from this municipal invoice. Copy total_amount_due EXACTLY as written ',
         '(the final total, not a line item). Use null for anything absent; never infer. Text: ', document_text),
  responseFormat => 'STRUCT<invoice_number:STRING, work_order_number:STRING, contractor_name:STRING, invoice_date:STRING, currency:STRING, total_amount_due:STRING>',
  failOnError => false)        -- returns STRUCT<result, errorMessage>: errorMessage → FAILED/TECHNICAL per row
```

Record `ai_function = 'ai_query'` and bump `extraction_version`.

## Logging and evidence

- Stage `extraction` row in `monitoring.pipeline_runs`: `rows_in` = AI calls made this run, `affected_ids` = failed source IDs.
- Demo the retry: set `v_simulate_failure = 'DOC-042'`, run (1 FAILED row, `RETRY_PENDING`), reset to `''`, rerun → only DOC-042 is extracted, attempt 2.
- 09 compares extracted `invoice_id` and total with the answer key (separate accuracy metric).
