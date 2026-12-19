---
name: silver-quality-gates
description: Build CivicGuard AI notebooks 04_silver_validation.sql and 06_gold_publish.sql - parse work-order JSON against the expected schema, validate extracted invoices (completeness, strict total format, work-order match, contractor/currency, over-limit, freshness from event vs arrival time, duplicates), assign exactly one disposition per receipt, publish to gold.trusted_invoices, hold exceptions in quarantine and reconcile received = published + held + duplicate + retry_pending. Use for any validation, rule, dedupe, Gold, quarantine, data_quality_logs or reconciliation work.
---

# Silver validation (04) and Gold publish (06)

Order: 04 deterministic rules → 05 anomaly score (`invoice-anomaly-scoring`) → 06 final disposition, Gold, quarantine, reconciliation.

## 04a: Work orders against the expected schema

Rebuilt from Bronze each run (deterministic, cheap, idempotent):

```sql
CREATE OR REPLACE TABLE krishna_bhandari.silver.work_orders AS
WITH p AS (
  SELECT source_id, batch_id, payload_hash, event_time, arrival_time, ingested_at, raw_json,
         from_json(raw_json, 'MAP<STRING,STRING>') AS m
  FROM krishna_bhandari.bronze.raw_work_orders
), c AS (
  SELECT *, upper(trim(m['work_order_id'])) AS work_order_id,
         array_except(array('work_order_id','department','site','contractor','approved_amount','currency','status'),
                      map_keys(m)) AS missing_keys,
         array_except(map_keys(m), array('source_id','batch_id','event_time','arrival_time','work_order_id',
                      'department','site','contractor','approved_amount','currency','status')) AS unexpected_keys
  FROM p
)
SELECT source_id AS work_order_source_id, payload_hash AS work_order_payload_hash, batch_id, work_order_id,
       m['department'] AS department, m['site'] AS site, trim(m['contractor']) AS contractor,
       upper(m['currency']) AS currency, m['status'] AS status,
       try_cast(m['approved_amount'] AS DECIMAL(18,2)) AS approved_amount,   -- NULL if renamed; never coalesce
       missing_keys, unexpected_keys,
       CASE WHEN size(missing_keys) = 0 AND size(unexpected_keys) = 0
             AND try_cast(m['approved_amount'] AS DECIMAL(18,2)) > 0 AND m['status'] = 'APPROVED'
            THEN 'CONFORMING' ELSE 'SCHEMA_EXCEPTION' END AS schema_status
FROM c
QUALIFY row_number() OVER (PARTITION BY work_order_id ORDER BY arrival_time DESC, ingested_at DESC) = 1;
```

Expected after fault: 599 `CONFORMING`, 1 `SCHEMA_EXCEPTION` (WO-108: missing `approved_amount`, unexpected `sanctioned_amount`). Log it to `monitoring.data_quality_logs` with `rule_code='SCHEMA_DRIFT'` and the affected source ID. The renamed field is **not** silently mapped.

## 04b: Invoice rules

```sql
CREATE TABLE IF NOT EXISTS krishna_bhandari.silver.validated_invoices (
  source_id STRING, payload_hash STRING, batch_id STRING, invoice_id STRING, work_order_id STRING,
  contractor STRING, currency STRING, invoice_date_text STRING, total_text STRING, invoice_amount DECIMAL(18,2),
  event_time TIMESTAMP, arrival_time TIMESTAMP,
  work_order_source_id STRING, work_order_payload_hash STRING, wo_contractor STRING, approved_amount DECIMAL(18,2),
  is_matched BOOLEAN,                 -- order found, conforming, contractor + currency equal
  dup_key STRING, duplicate_of STRING,
  rule_codes ARRAY<STRING>,           -- deterministic rules (04)
  final_rule_codes ARRAY<STRING>, disposition STRING,   -- set in 06
  run_id STRING, validated_at TIMESTAMP);
```

Rule logic (build in a CTE over the invoice receipts in Bronze joined by `payload_hash` to the **latest** extraction attempt for the current `extraction_version` (`QUALIFY row_number() OVER (PARTITION BY payload_hash ORDER BY attempt DESC) = 1`), using Bronze for event/arrival time and `LEFT JOIN` to `silver.work_orders` so unmatched invoices are kept):

```sql
-- amount: validate format FIRST, then TRY_CAST. 'INR 9O,OOO' → NULL → INVALID_TOTAL
num_text   = regexp_replace(upper(trim(total_text)), '^(INR|RS\\.?|₹)\\s*', ''),
amount     = CASE WHEN num_text RLIKE '^[0-9]{1,3}(,[0-9]{2,3})*(\\.[0-9]{1,2})?$|^[0-9]+(\\.[0-9]{1,2})?$'
                  THEN try_cast(replace(num_text, ',', '') AS DECIMAL(18,2)) END,
norm(x)    = upper(regexp_replace(x, '[^A-Za-z0-9]', '')),
dup_key    = concat(norm(contractor), '|', upper(invoice_id)),
is_matched = w.schema_status = 'CONFORMING' AND norm(contractor) = norm(w.contractor) AND currency = w.currency

rule_codes = filter(array(
  CASE WHEN extraction_status = 'FAILED'                               THEN 'AI_EXTRACTION_FAILED' END,
  CASE WHEN extraction_status = 'OK' AND nullif(total_text,'') IS NULL THEN 'MISSING_TOTAL' END,
  CASE WHEN nullif(total_text,'') IS NOT NULL
        AND (amount IS NULL OR amount <= 0 OR NOT total_in_document)   THEN 'INVALID_TOTAL' END,
  CASE WHEN w.work_order_id IS NULL                                    THEN 'WORK_ORDER_NOT_FOUND' END,
  CASE WHEN w.schema_status = 'SCHEMA_EXCEPTION'                       THEN 'SCHEMA_DRIFT' END,
  CASE WHEN w.schema_status = 'CONFORMING' AND norm(contractor) <> norm(w.contractor) THEN 'CONTRACTOR_MISMATCH' END,
  CASE WHEN w.schema_status = 'CONFORMING' AND currency <> w.currency  THEN 'CURRENCY_MISMATCH' END,
  CASE WHEN is_matched AND amount > w.approved_amount                  THEN 'OVER_LIMIT' END,
  CASE WHEN arrival_time > event_time + INTERVAL 24 HOURS              THEN 'LATE_ARRIVAL' END,
  CASE WHEN duplicate_of IS NOT NULL                                   THEN 'DUPLICATE_INVOICE' END
), r -> r IS NOT NULL)
```

**Duplicates**: `duplicate_of` = the `invoice_source_id` in `gold.trusted_invoices` with the same `dup_key` and a different `source_id`, or else the earliest receipt with that key in the current batch (`row_number() OVER (PARTITION BY dup_key ORDER BY arrival_time, source_id) > 1`). A technical replay (same `source_id` + `payload_hash`) never reaches here; Bronze already skipped it.

Write with `MERGE ... ON source_id AND payload_hash` (`WHEN MATCHED THEN UPDATE` so a retried extraction re-evaluates; `WHEN NOT MATCHED THEN INSERT`). Log one `data_quality_logs` row per rule: `run_id, batch_id, stage, rule_code, failed_count, checked_count, affected_ids`.

## 06: Final disposition, Gold, quarantine

```sql
final_rule_codes = array_union(rule_codes, CASE WHEN s.is_anomaly THEN array('AMOUNT_ANOMALY') ELSE array() END)
disposition = CASE WHEN array_contains(final_rule_codes,'AI_EXTRACTION_FAILED') THEN 'RETRY_PENDING'
                   WHEN array_contains(final_rule_codes,'DUPLICATE_INVOICE')    THEN 'DUPLICATE'
                   WHEN size(final_rule_codes) > 0                              THEN 'HELD'
                   ELSE 'PUBLISHED' END
```
(`s` = `monitoring.invoice_risk_scores` on `source_id`, `payload_hash`.) Update `validated_invoices` via MERGE.

**Gold** (`gold.trusted_invoices`): `MERGE ... ON t.dup_key = s.dup_key WHEN NOT MATCHED THEN INSERT` for `disposition = 'PUBLISHED'`. Columns: `invoice_id, contractor, department, site, work_order_id, invoice_date, currency, invoice_amount, approved_amount, dup_key, invoice_source_id, invoice_payload_hash, work_order_source_id, work_order_payload_hash, published_run_id, published_at`. The two source/hash pairs link each Gold row to **both** Bronze receipts. Searchable by invoice ID, contractor, department, work order (`CLUSTER BY (contractor, work_order_id)` optional).

**Quarantine** (`silver.quarantine_records`): `MERGE ON source_id, payload_hash` for `disposition = 'HELD'`, with `source_id`, `payload_hash`, `batch_id`, `invoice_id`, `contractor`, `work_order_id`, `run_id`, `final_rule_codes`, `total_text`, `invoice_amount`, `approved_amount`, `excess_amount = CASE WHEN is_matched AND invoice_amount IS NOT NULL THEN greatest(invoice_amount - approved_amount, 0) END`, `review_status = 'OPEN'`. Never delete quarantine rows.

## Reconciliation (end of 06, logged to data_quality_logs)

```sql
WITH r AS (SELECT DISTINCT source_id, payload_hash FROM krishna_bhandari.bronze.raw_documents WHERE feed = 'invoice'),
     v AS (SELECT source_id, payload_hash, disposition FROM krishna_bhandari.silver.validated_invoices)
SELECT count(*)                                  AS received,
       count_if(v.disposition = 'PUBLISHED')     AS published,
       count_if(v.disposition = 'HELD')          AS held,
       count_if(v.disposition = 'DUPLICATE')     AS duplicate,
       count_if(v.disposition = 'RETRY_PENDING') AS retry_pending,
       count_if(v.disposition IS NULL)           AS unaccounted          -- must be 0
FROM r LEFT JOIN v USING (source_id, payload_hash);
```

Targets (cumulative): history 200/200/0/0, clean 300/300/0/0, fault 600 = 590 published + 8 held + 2 duplicate, excess under review INR 80,000; replay identical. Work orders reconcile separately: 600 received = 599 conforming + 1 exception.

If `unaccounted > 0` or `retry_pending > 0` at the end, the stage status is `FAILED`/`INCOMPLETE`, never `SUCCEEDED`.
