---
name: ai-document-extraction
description: Build CivicGuard AI notebook 03_ai_extraction.sql - extract invoice ID, work order ID, contractor, date, currency and the VERBATIM total from free-text invoices with Databricks ai_extract (ai_query fallback), once per distinct payload hash and extraction version (598 calls for 600 receipts), with verbatim-evidence checks, retryable technical failures and a simulated DOC-042 timeout. Use when writing or debugging AI extraction, caching, retries, or AI cost control.
---

# AI extraction (notebook 03)

Bronze `raw_documents` → `silver.extracted_invoices`. Text only; `ai_parse_document` / PDFs are a stretch goal. Only `document_text` is ever sent to AI; receipt metadata never is.

## Table: one row per (payload, version, attempt)

```sql
CREATE TABLE IF NOT EXISTS krishna_bhandari.silver.extracted_invoices (
  payload_hash STRING, extraction_version STRING, attempt INT,
  first_source_id STRING,                              -- receipt that triggered the call (evidence only)
  invoice_id STRING, work_order_id STRING, contractor STRING, invoice_date_text STRING,
  currency STRING, total_text STRING,                  -- verbatim, never normalised here
  total_in_document BOOLEAN,                           -- evidence check
  extraction_status STRING,                            -- OK / FAILED
  error_category STRING, error_message STRING,         -- TECHNICAL for AI/service errors
  ai_function STRING, run_id STRING, extracted_at TIMESTAMP);
```

Cache key: (`payload_hash`, `extraction_version`). Identical texts share one extraction: DOC-049/DOC-050 reuse DOC-039/DOC-040, so the full dataset costs **598** calls. Receipts join to their extraction by `payload_hash` (latest attempt). Bump `extraction_version` (`ext-v1` → `ext-v2`) only when labels or prompt change.

## Step 1: smoke test (3 calls, per README)

```sql
SELECT source_id, document_text,
       ai_extract(document_text,
         array('invoice_number','work_order_number','contractor_name','invoice_date','currency','total_amount_due')) AS f
FROM krishna_bhandari.bronze.raw_documents
WHERE feed = 'invoice' AND source_id IN ('DOC-031', 'DOC-041', 'DOC-043');
```

DOC-041 and DOC-043 are in the fault file. Run this trial right after loading the initial files using DOC-031 only, or paste their text from `dataset/inputs/invoices_fault.txt` as literals. Pass criteria: DOC-031 → INV-431, WO-031, total 8,000; DOC-041 → total `INR 90,000` (**not** a line item 30,000 / 60,000); DOC-043 → total NULL (not invented). Check AI spend after the trial and after the 200-row history batch before continuing. If the [ai_extract docs](https://docs.databricks.com/aws/en/sql/language-manual/functions/ai_extract) show version 2.1 with citations/confidence on this workspace, enable it and keep the source span for the total; check the exact signature there rather than guessing.

## Step 2: incremental extraction for the batch

```sql
DECLARE OR REPLACE VARIABLE v_run_id STRING DEFAULT uuid();
DECLARE OR REPLACE VARIABLE v_extraction_version STRING DEFAULT 'ext-v1';
DECLARE OR REPLACE VARIABLE v_simulate_failure STRING DEFAULT '';   -- 'DOC-042' for the retry demo, else ''

INSERT INTO krishna_bhandari.silver.extracted_invoices
WITH payloads AS (                     -- distinct texts in this batch
  SELECT payload_hash, min(source_id) AS first_source_id, any_value(document_text) AS document_text
  FROM krishna_bhandari.bronze.raw_documents
  WHERE feed = 'invoice' AND batch_id = :batch_id
  GROUP BY payload_hash
), todo AS (                           -- not yet OK for this version; next attempt number
  SELECT p.payload_hash, p.first_source_id, p.document_text, coalesce(max(e.attempt), 0) + 1 AS attempt
  FROM payloads p
  LEFT JOIN krishna_bhandari.silver.extracted_invoices e
    ON e.payload_hash = p.payload_hash AND e.extraction_version = v_extraction_version
  GROUP BY p.payload_hash, p.first_source_id, p.document_text
  HAVING count_if(e.extraction_status = 'OK') = 0
), x AS (
  SELECT *, CASE WHEN first_source_id = v_simulate_failure THEN NULL      -- simulated outage: no AI call
                 ELSE ai_extract(document_text, array('invoice_number','work_order_number','contractor_name',
                                                      'invoice_date','currency','total_amount_due')) END AS f
  FROM todo
)
SELECT payload_hash, v_extraction_version, attempt, first_source_id,
       upper(trim(f.invoice_number)), upper(trim(f.work_order_number)), trim(f.contractor_name),
       f.invoice_date, upper(trim(f.currency)), nullif(trim(f.total_amount_due), ''),
       nullif(trim(f.total_amount_due), '') IS NOT NULL AND instr(document_text, trim(f.total_amount_due)) > 0,
       CASE WHEN f IS NULL THEN 'FAILED' ELSE 'OK' END,
       CASE WHEN f IS NULL THEN 'TECHNICAL' END,
       CASE WHEN first_source_id = v_simulate_failure THEN 'SIMULATED_AI_TIMEOUT'
            WHEN f IS NULL THEN 'AI returned no result' END,
       'ai_extract', v_run_id, current_timestamp()
FROM x;
```

Notes:
- The anti-join (`HAVING ... = 0`) means **retries redo only pending payloads** and a replay of a finished batch makes **zero AI calls**. Payloads already extracted in an earlier batch are also skipped (DOC-049 in fault reuses DOC-039 from clean).
- A **missing field is not a failure**: status `OK` with `total_text` NULL → `MISSING_TOTAL` in validation (source data). Only AI/service errors are `FAILED`/`TECHNICAL` → disposition `RETRY_PENDING`.
- `total_in_document` = the verbatim total really appears in the text. An unverifiable total becomes `INVALID_TOTAL`; never trust a number the AI rewrote (`INR 9O,OOO` must stay as written).
- If `ai_extract` fails the whole statement, nothing is inserted: log the stage `FAILED`, `error_category='TECHNICAL'`, then rerun. The anti-join resumes where it stopped.
- Use `LIMIT 3` on `todo` while developing.

## Fallback: ai_query (only if ai_extract picks line items or cannot return verbatim text)

```sql
ai_query('system.ai.claude-haiku-5-5',
  concat('Extract fields from this municipal invoice. Copy total_amount_due EXACTLY as written ',
         '(the final total, not a line item). Use null for anything absent; never infer. Text: ', document_text),
  responseFormat => 'STRUCT<invoice_number:STRING, work_order_number:STRING, contractor_name:STRING, invoice_date:STRING, currency:STRING, total_amount_due:STRING>',
  failOnError => false)        -- STRUCT<result, errorMessage>: errorMessage → FAILED/TECHNICAL per row
```

Verify the `responseFormat` syntax on one row first. Record `ai_function = 'ai_query'` and bump `extraction_version`.

## Logging and evidence

- Stage `extraction` row in `monitoring.pipeline_runs`: `rows_in` = AI calls made this run, `affected_ids` = failed source IDs.
- Retry demo (PLAN.md): run fault with `v_simulate_failure = 'DOC-042'` → 1 `FAILED` row, receipt `RETRY_PENDING`; reset to `''`, rerun → only DOC-042 extracted (attempt 2), then HELD for `AMOUNT_ANOMALY`.
- 09 compares extracted `invoice_id` and `total_text` with the answer key (separate accuracy metric).
