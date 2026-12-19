-- Databricks notebook source
-- Test only. Run after the completed fault replay. No scoring, model calls or production writes;
-- only aggregate anomaly metrics are saved to monitoring.anomaly_evaluation for the dashboard.
CREATE OR REPLACE VIEW krishna_bhandari.monitoring.test_answer_key AS
SELECT source_id, batch_id, invoice_id, work_order_id, contractor, invoice_date, currency,
       nullif(total_text, '') AS total_text,
       CAST(nullif(invoice_amount, '') AS DECIMAL(18,2)) AS invoice_amount,
       CAST(nullif(approved_amount, '') AS DECIMAL(18,2)) AS approved_amount,
       CAST(nullif(excess_amount, '') AS DECIMAL(18,2)) AS excess_amount, disposition,
       array_sort(IF(nullif(rule_codes, '') IS NULL, array(), split(rule_codes, '[|]'))) AS rule_codes,
       CAST(nullif(anomaly_label, '') AS BOOLEAN) AS anomaly_label, nullif(duplicate_of, '') AS duplicate_of
FROM read_files('/Volumes/krishna_bhandari/monitoring/test_only/expected_results.csv',
                format => 'csv', header => true, inferColumnTypes => false, mode => 'FAILFAST');

-- COMMAND ----------

CREATE OR REPLACE TEMP VIEW receipt_tests AS
WITH actual AS (
  SELECT d.source_id, d.payload_hash, d.batch_id, d.outcome, d.final_rule_codes, d.duplicate_of,
         d.invoice_amount, d.counted_excess, v.total_text, e.invoice_id, e.total_text AS raw_total,
         s.is_anomaly, s.score_status
  FROM krishna_bhandari.monitoring.invoice_operations d
  LEFT JOIN krishna_bhandari.silver.validated_invoices v USING (source_id, payload_hash)
  LEFT JOIN krishna_bhandari.silver.extracted_invoices e
    ON e.payload_hash = d.payload_hash AND e.run_id = v.extraction_run_id
  LEFT JOIN krishna_bhandari.monitoring.invoice_risk_scores s
    ON s.source_id = d.source_id AND s.payload_hash = d.payload_hash AND s.validation_run_id = v.run_id
)
SELECT coalesce(k.source_id, a.source_id) AS source_id, k.batch_id, k.anomaly_label, a.is_anomaly,
       a.score_status, a.outcome, a.counted_excess, a.raw_total, a.total_text, k.total_text AS expected_total,
       a.invoice_id <=> k.invoice_id AS id_correct, a.raw_total <=> k.total_text AS raw_total_correct,
       a.total_text <=> k.total_text AS verified_total_correct,
       array_compact(array(
         IF(k.source_id IS NULL OR a.source_id IS NULL OR NOT (a.batch_id <=> k.batch_id), 'RECEIPT', NULL),
         IF(NOT (a.outcome <=> k.disposition), 'DISPOSITION', NULL),
         IF(NOT (array_sort(a.final_rule_codes) <=> k.rule_codes), 'RULES', NULL),
         IF(NOT (a.duplicate_of <=> k.duplicate_of), 'DUPLICATE_LINK', NULL),
         IF(NOT (a.invoice_amount <=> k.invoice_amount), 'AMOUNT', NULL)
       )) AS mismatches
FROM krishna_bhandari.monitoring.test_answer_key k FULL OUTER JOIN actual a ON a.source_id = k.source_id;

-- COMMAND ----------

-- Keep model output separate from the source spans confirmed by Silver.
SELECT source_id, mismatches, raw_total, total_text, expected_total
FROM receipt_tests
WHERE size(mismatches) > 0 OR NOT id_correct OR NOT raw_total_correct OR NOT verified_total_correct
ORDER BY source_id;

-- COMMAND ----------

SELECT batch_id, count(*) AS received, count_if(outcome = 'PUBLISHED') AS published,
       count_if(outcome = 'HELD') AS held, count_if(outcome = 'DUPLICATE') AS duplicates,
       count_if(outcome = 'RETRY_PENDING') AS pending, count_if(outcome = 'UNACCOUNTED') AS unaccounted,
       coalesce(sum(counted_excess), 0) AS excess_under_review_inr
FROM receipt_tests GROUP BY ROLLUP(batch_id);

-- COMMAND ----------

SELECT attempt, extraction_status, e.error_message, p.status AS stage_status, p.rows_in AS model_calls,
       p.rows_replayed AS cached, p.retry_of_run_id, v.disposition AS current_disposition, v.final_rule_codes
FROM krishna_bhandari.silver.extracted_invoices e
JOIN krishna_bhandari.monitoring.pipeline_runs p ON p.run_id = e.run_id
JOIN krishna_bhandari.silver.validated_invoices v ON v.source_id = e.first_source_id AND v.payload_hash = e.payload_hash
WHERE e.first_source_id = 'DOC-042' AND e.extraction_version = 'ext-v1' ORDER BY attempt;

-- COMMAND ----------

CREATE OR REPLACE TEMP VIEW fault_replay AS
SELECT stage, status, run_id, started_at, rows_in, rows_new, rows_replayed
FROM krishna_bhandari.monitoring.pipeline_runs
WHERE batch_id = 'fault' AND stage IN ('bronze','extraction','validation','anomaly','publish','investigation')
QUALIFY row_number() OVER (PARTITION BY stage ORDER BY started_at DESC, run_id DESC) = 1;

-- COMMAND ----------

SELECT * FROM fault_replay ORDER BY started_at;

-- COMMAND ----------

CREATE OR REPLACE TEMP VIEW acceptance AS
WITH totals AS (
  SELECT count(*) AS receipts, count(DISTINCT source_id) AS unique_ids,
         count_if(size(mismatches) > 0) AS mismatches, count_if(id_correct) AS correct_ids,
         count_if(raw_total_correct) AS correct_raw_totals, count_if(verified_total_correct) AS correct_verified_totals,
         count_if(outcome = 'PUBLISHED') AS published, count_if(outcome = 'HELD') AS held,
         count_if(outcome = 'DUPLICATE') AS duplicates, count_if(outcome = 'UNACCOUNTED') AS unaccounted,
         count_if(outcome = 'RETRY_PENDING') AS pending, sum(counted_excess) AS excess
  FROM receipt_tests
), scores AS (
  SELECT count(*) AS labelled, count_if(is_anomaly IS NULL OR score_status <> 'SCORED') AS unscored,
         count_if(anomaly_label AND is_anomaly) AS tp, count_if(NOT anomaly_label AND is_anomaly) AS fp,
         count_if(anomaly_label AND NOT is_anomaly) AS fn, count_if(NOT anomaly_label AND NOT is_anomaly) AS tn
  FROM receipt_tests WHERE anomaly_label IS NOT NULL
), orders AS (
  SELECT count(*) AS orders_received, count_if(schema_status = 'CONFORMING') AS conforming,
         count_if(schema_status = 'SCHEMA_EXCEPTION' AND work_order_id = 'WO-108') AS drift
  FROM krishna_bhandari.silver.work_orders
), retries AS (
  SELECT count_if(e.attempt = 2 AND e.extraction_status = 'OK' AND p.rows_in = 1
                  AND f.error_message = 'SIMULATED_AI_TIMEOUT' AND f.extraction_status = 'FAILED'
                  AND p.retry_of_run_id = f.run_id) AS recovered
  FROM krishna_bhandari.silver.extracted_invoices e
  JOIN krishna_bhandari.silver.extracted_invoices f
    ON f.payload_hash = e.payload_hash AND f.extraction_version = e.extraction_version AND f.attempt = 1
  JOIN krishna_bhandari.monitoring.pipeline_runs p ON p.run_id = e.run_id
  WHERE e.first_source_id = 'DOC-042' AND e.extraction_version = 'ext-v1'
), replay AS (
  SELECT count_if(status = 'SUCCEEDED' AND rows_new = 0
                           AND (stage NOT IN ('extraction','investigation') OR rows_in = 0)) AS replayed_stages
  FROM fault_replay
)
SELECT totals.*, scores.*, tp / nullif(tp + fp, 0) AS precision, tp / nullif(tp + fn, 0) AS recall,
       orders.*, retries.*, replay.replayed_stages,
       (SELECT count(*) FROM krishna_bhandari.gold.trusted_invoices) AS gold_rows,
       (SELECT count(*) FROM krishna_bhandari.silver.quarantine_records) AS quarantine_rows,
       (SELECT count(*) FROM krishna_bhandari.monitoring.incident_review WHERE ai_status = 'OK') AS explanations,
       (SELECT count(*) FROM krishna_bhandari.monitoring.receipt_repairs WHERE kind = 'CORRECTION') AS corrections,
       (SELECT count(*) FROM krishna_bhandari.monitoring.receipt_repairs r
          LEFT JOIN krishna_bhandari.bronze.raw_documents d USING (source_id, payload_hash)
          WHERE r.kind = 'CORRECTION' AND (d.source_id IS NULL OR NOT contains(d.document_text,r.verified_value)
                                         OR r.original_value = r.verified_value)) AS unsupported_changes,
       (SELECT count(*) FROM krishna_bhandari.monitoring.receipt_repairs
          WHERE source_id = 'DOC-042' AND kind = 'RECOVERY' AND outcome = 'HELD'
            AND proof = 'AMOUNT_ANOMALY') AS recovered_but_held,
       (SELECT count(*) FROM krishna_bhandari.monitoring.approval_history h
          WHERE h.source_id = 'DOC-041' AND h.dry_run AND h.action = 'SIMULATE_HOLD'
            AND h.actor IS NOT NULL AND h.action_at IS NOT NULL AND h.run_id IS NOT NULL
            AND h.projected_affected_rows = 1 AND length(trim(h.reason)) > 0) AS audit_rows
FROM totals CROSS JOIN scores CROSS JOIN orders CROSS JOIN retries CROSS JOIN replay;

-- COMMAND ----------

SELECT *, round(100 * correct_ids / receipts, 2) AS invoice_id_accuracy_pct,
       round(100 * correct_raw_totals / receipts, 2) AS raw_total_accuracy_pct,
       round(100 * correct_verified_totals / receipts, 2) AS verified_total_accuracy_pct
FROM acceptance;

-- COMMAND ----------

-- Save only the aggregate confusion matrix so labels never leave this notebook. Saved before the
-- assertions so the dashboard also shows a failing evaluation. A rerun with equal counts writes nothing.
MERGE INTO krishna_bhandari.monitoring.anomaly_evaluation t
USING (
  SELECT b.baseline_id, CAST(3.5 AS DOUBLE) AS threshold, a.labelled, a.unscored, a.tp, a.fp, a.fn, a.tn,
         CAST(a.precision AS DOUBLE) AS precision, CAST(a.recall AS DOUBLE) AS recall,
         current_timestamp() AS evaluated_at, current_user() AS evaluated_by
  FROM acceptance a CROSS JOIN krishna_bhandari.monitoring.anomaly_baseline b
) s ON t.baseline_id = s.baseline_id AND t.threshold = s.threshold
WHEN MATCHED AND NOT (t.labelled <=> s.labelled AND t.unscored <=> s.unscored AND t.tp <=> s.tp
                      AND t.fp <=> s.fp AND t.fn <=> s.fn AND t.tn <=> s.tn) THEN UPDATE SET *
WHEN NOT MATCHED THEN INSERT *;

-- COMMAND ----------

SELECT assert_true(receipts = 600 AND unique_ids = 600 AND mismatches = 0
                   AND correct_ids = receipts AND correct_verified_totals = receipts,
                   'Inspect receipt, rule, duplicate and extraction mismatches') AS receipt_check,
       assert_true(published = 590 AND held = 8 AND duplicates = 2 AND unaccounted = 0 AND pending = 0
                   AND gold_rows = published AND quarantine_rows = held AND excess = 80000,
                   'Reconciliation or excess check failed') AS reconciliation_check,
       assert_true(orders_received = 600 AND conforming = 599 AND drift = 1, 'Order schema check failed') AS order_check,
       assert_true(labelled = 392 AND unscored = 0 AND tp = 2 AND tn = 390 AND fp = 0 AND fn = 0,
                   'Check labelled anomaly scores') AS score_check,
       assert_true(unsupported_changes = 0 AND recovered_but_held = 1,
                   'Check the source spans and post-retry decision in receipt_repairs') AS correction_check,
       assert_true(recovered = 1 AND replayed_stages = 6 AND audit_rows > 0 AND explanations = held,
                   'Verify retry, replay, investigation and simulation evidence') AS recovery_check
FROM acceptance;
