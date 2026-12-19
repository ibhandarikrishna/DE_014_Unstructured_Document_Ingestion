-- Databricks notebook source
-- Install once after the first full 03-07 run. The views reflect later batches without refresh jobs.
CREATE OR REPLACE VIEW krishna_bhandari.monitoring.invoice_operations AS
WITH receipts AS (
  SELECT d.batch_id, d.source_id, d.payload_hash, d.arrival_time,
         v.invoice_id, v.work_order_id, v.contractor, v.department, v.currency,
         v.invoice_amount, v.approved_amount, v.dup_key, v.duplicate_of, v.is_matched,
         v.final_rule_codes, s.robust_z, s.score_status, s.not_scored_reason,
         coalesce(s.is_anomaly, false) OR coalesce(array_contains(v.final_rule_codes, 'OVER_LIMIT'), false) AS high_risk,
         q.recommended_action, q.review_status, q.excess_amount,
         CASE
           WHEN v.disposition = 'PUBLISHED' AND g.invoice_source_id IS NOT NULL AND q.source_id IS NULL THEN 'PUBLISHED'
           WHEN v.disposition = 'HELD' AND q.source_id IS NOT NULL AND g.invoice_source_id IS NULL THEN 'HELD'
           WHEN v.disposition IN ('RETRY_PENDING', 'DUPLICATE') AND g.invoice_source_id IS NULL
             AND q.source_id IS NULL THEN v.disposition
           ELSE 'UNACCOUNTED'
         END AS outcome
  FROM krishna_bhandari.bronze.raw_documents d
  LEFT JOIN krishna_bhandari.silver.validated_invoices v USING (source_id, payload_hash)
  LEFT JOIN krishna_bhandari.monitoring.invoice_risk_scores s
    ON s.source_id = d.source_id AND s.payload_hash = d.payload_hash AND s.validation_run_id = v.run_id
  LEFT JOIN krishna_bhandari.gold.trusted_invoices g
    ON g.invoice_source_id = d.source_id AND g.invoice_payload_hash = d.payload_hash
  LEFT JOIN krishna_bhandari.silver.quarantine_records q
    ON q.source_id = d.source_id AND q.payload_hash = d.payload_hash
  WHERE d.feed = 'invoice'
)
SELECT *,
       -- Count the largest open difference once per business key, even across receipt versions.
       CASE WHEN outcome = 'HELD' AND is_matched AND dup_key IS NOT NULL
              AND row_number() OVER (PARTITION BY dup_key, outcome, is_matched
                                     ORDER BY excess_amount DESC NULLS LAST, arrival_time, source_id, payload_hash) = 1
            THEN excess_amount END AS counted_excess
FROM receipts;

-- COMMAND ----------

-- Keep the Gold amounts restricted to published invoices. The additional counts cover all receipts.
ALTER VIEW krishna_bhandari.gold.business_metrics AS
SELECT batch_id, department, currency,
       count_if(outcome = 'PUBLISHED') AS published_invoices,
       sum(invoice_amount) FILTER (WHERE outcome = 'PUBLISHED') AS published_amount,
       sum(approved_amount) FILTER (WHERE outcome = 'PUBLISHED') AS approved_amount,
       count(*) AS received, count_if(outcome = 'HELD') AS held,
       count_if(outcome = 'DUPLICATE') AS duplicates, count_if(outcome = 'RETRY_PENDING') AS retry_pending,
       count_if(outcome = 'UNACCOUNTED') AS unaccounted,
       round(100.0 * count_if(outcome = 'PUBLISHED') / count(*), 2) AS quality_pct,
       count_if(high_risk) AS high_risk, count_if(score_status = 'NOT_SCORED') AS not_scored,
       count_if(array_contains(final_rule_codes, 'LATE_ARRIVAL')) AS late_arrivals,
       count_if(arrays_overlap(final_rule_codes, array('WORK_ORDER_NOT_FOUND','SCHEMA_DRIFT'))) AS dependencies,
       coalesce(sum(counted_excess), 0) AS excess_under_review_inr
FROM krishna_bhandari.monitoring.invoice_operations
GROUP BY batch_id, department, currency;

-- COMMAND ----------

CREATE OR REPLACE VIEW krishna_bhandari.monitoring.feed_counts AS
SELECT batch_id, feed, count(*) AS receipts FROM krishna_bhandari.bronze.raw_documents GROUP BY batch_id, feed
UNION ALL
SELECT batch_id, feed, count(*) AS receipts FROM krishna_bhandari.bronze.raw_work_orders GROUP BY batch_id, feed;

-- COMMAND ----------

SELECT batch_id, sum(received) AS received, sum(published_invoices) AS published,
       sum(held) AS held, sum(duplicates) AS duplicates, sum(retry_pending) AS retry_pending,
       sum(unaccounted) AS unaccounted, sum(excess_under_review_inr) AS excess_under_review_inr
FROM krishna_bhandari.gold.business_metrics
GROUP BY batch_id;

-- COMMAND ----------

CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.approval_history (
  action_id STRING, actor STRING, action_at TIMESTAMP, run_id STRING, source_id STRING,
  payload_hash STRING, action STRING, reason STRING, projected_affected_rows BIGINT,
  dry_run BOOLEAN NOT NULL
) USING DELTA TBLPROPERTIES ('delta.appendOnly' = 'true');

-- COMMAND ----------

-- Aggregate anomaly evaluation written only by 09_test_evidence.sql. The dashboard reads these
-- counts, never the answer key. Empty until 09 runs.
CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.anomaly_evaluation (
  baseline_id STRING, threshold DOUBLE, labelled BIGINT, unscored BIGINT,
  tp BIGINT, fp BIGINT, fn BIGINT, tn BIGINT, precision DOUBLE, recall DOUBLE,
  evaluated_at TIMESTAMP, evaluated_by STRING
) USING DELTA;

-- COMMAND ----------

CREATE OR REPLACE VIEW krishna_bhandari.monitoring.incident_review AS
WITH latest AS (
  SELECT * FROM krishna_bhandari.monitoring.ai_incident_summary
  QUALIFY row_number() OVER (
    PARTITION BY source_id, payload_hash, evidence_hash, prompt_version
    ORDER BY generated_at DESC, run_id DESC
  ) = 1
), actions AS (
  SELECT * FROM krishna_bhandari.monitoring.approval_history
  QUALIFY row_number() OVER (PARTITION BY source_id, payload_hash ORDER BY action_at DESC, action_id) = 1
)
SELECT e.source_id, e.payload_hash, e.evidence_json, e.evidence_hash, e.prompt_version,
       a.model, coalesce(a.ai_status, 'NOT_GENERATED') AS ai_status, a.ai_error,
       IF(a.ai_status = 'OK', a.response, NULL) AS explanation,
       IF(a.ai_status = 'OK', a.recommended_action, NULL) AS suggested_action,
       h.action AS last_simulation, h.action_at AS simulated_at
FROM krishna_bhandari.monitoring.incident_evidence e
LEFT JOIN latest a USING (source_id, payload_hash, evidence_hash, prompt_version)
LEFT JOIN actions h ON h.source_id = e.source_id AND h.payload_hash = e.payload_hash;

-- COMMAND ----------

-- One row per proven change, not per rule. Compare the exact extraction used by validation
-- with the original document and the persisted result, never with test labels.
CREATE OR REPLACE VIEW krishna_bhandari.monitoring.receipt_repairs AS
WITH evidence AS (
  SELECT o.source_id, o.payload_hash, o.invoice_id, o.batch_id, o.outcome, o.final_rule_codes,
         v.total_text, v.invoice_amount, v.invoice_date, v.contractor, d.document_text,
         e.total_text AS model_total, e.contractor AS model_contractor, e.invoice_date_text AS model_date,
         e.attempt, e.extraction_status, e.run_id AS extraction_run_id, e.extraction_version,
         get(filter(regexp_extract_all(d.document_text, r'\b[0-9]{1,2} [A-Za-z]+ [0-9]{4}\b', 0),
                    x -> replace(x, ' ', '') = replace(e.invoice_date_text, ' ', '')), 0) AS date_span
  FROM krishna_bhandari.monitoring.invoice_operations o
  JOIN krishna_bhandari.silver.validated_invoices v USING (source_id, payload_hash)
  JOIN krishna_bhandari.bronze.raw_documents d USING (source_id, payload_hash)
  JOIN krishna_bhandari.silver.extracted_invoices e
    ON e.payload_hash = v.payload_hash AND e.run_id = v.extraction_run_id
  WHERE e.extraction_status = 'OK'
), fields AS (
  SELECT source_id, payload_hash, invoice_id, batch_id, outcome, extraction_run_id, document_text,
         stack(3,
           'Total', model_total, IF(invoice_amount > 0, total_text, NULL), 'Copied the amount from the invoice',
           'Contractor', model_contractor, contractor, 'Copied the seller heading',
           'Date', model_date, IF(invoice_date IS NOT NULL, date_span, NULL), 'Restored spaces from the invoice date'
         ) AS (field_name, original_value, verified_value, resolution)
  FROM evidence
)
SELECT source_id, payload_hash, invoice_id, batch_id, outcome, extraction_run_id,
       'CORRECTION' AS kind, field_name, original_value, verified_value, resolution,
       substring(document_text, greatest(1, instr(document_text, verified_value) - 18), length(verified_value) + 36) AS proof
FROM fields
WHERE original_value <> verified_value AND contains(document_text, verified_value)
UNION ALL
SELECT e.source_id, e.payload_hash, e.invoice_id, e.batch_id, e.outcome, e.extraction_run_id,
       'RECOVERY', 'Extraction', f.error_message, concat('Attempt ', e.attempt, ': ', e.extraction_status),
       concat('Retried failed extraction; total ', coalesce(e.total_text, 'unavailable')),
       concat_ws(', ', e.final_rule_codes)
FROM evidence e JOIN krishna_bhandari.silver.extracted_invoices f
  ON f.payload_hash = e.payload_hash AND f.extraction_version = e.extraction_version
 AND f.attempt = e.attempt - 1 AND f.extraction_status = 'FAILED';
