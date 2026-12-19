-- Databricks notebook source
BEGIN
  DECLARE v_run_id STRING DEFAULT uuid();
  DECLARE v_batch STRING DEFAULT :batch_id;
  DECLARE v_error STRING;
  DECLARE v_in BIGINT;
  DECLARE v_new BIGINT;
  DECLARE v_ids ARRAY<STRING>;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_error = MESSAGE_TEXT;
    UPDATE krishna_bhandari.monitoring.pipeline_runs
    SET status = 'FAILED', ended_at = current_timestamp(), rows_in = v_in,
        error_category = 'TECHNICAL', error_message = v_error
    WHERE run_id = v_run_id;
    RESIGNAL;
  END;

  INSERT INTO krishna_bhandari.monitoring.pipeline_runs
    (run_id, batch_id, stage, started_at, status, retry_of_run_id)
  SELECT v_run_id, v_batch, 'anomaly', current_timestamp(), 'RUNNING',
         IF(max_by(status, started_at) = 'FAILED', max_by(run_id, started_at), NULL)
  FROM krishna_bhandari.monitoring.pipeline_runs WHERE batch_id = v_batch AND stage = 'anomaly';

  CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.anomaly_baseline (
    baseline_id STRING, department STRING, n BIGINT, baseline_median DOUBLE, baseline_mad DOUBLE,
    built_from_batch STRING, frozen_at TIMESTAMP, run_id STRING
  ) USING DELTA;
  CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.invoice_risk_scores (
    source_id STRING, payload_hash STRING, batch_id STRING, invoice_id STRING, invoice_amount DECIMAL(18,2),
    baseline_id STRING, baseline_median DOUBLE, baseline_mad DOUBLE, baseline_n BIGINT,
    robust_z DOUBLE, score_status STRING, not_scored_reason STRING, is_anomaly BOOLEAN,
    score_explanation STRING, validation_run_id STRING, run_id STRING, scored_at TIMESTAMP
  ) USING DELTA;

  SET v_in = (SELECT count(*) FROM krishna_bhandari.silver.validated_invoices WHERE batch_id = v_batch);
  IF v_in = 0 OR v_in <> (SELECT count(*) FROM krishna_bhandari.bronze.raw_documents WHERE batch_id = v_batch) THEN
    SIGNAL SQLSTATE '45001' SET MESSAGE_TEXT = 'Run validation for the entire batch before scoring';
  END IF;

  IF v_batch = 'history' THEN
    -- Do not freeze a partial or duplicate history when an extraction needs a retry.
    MERGE INTO krishna_bhandari.monitoring.anomaly_baseline t
    USING (
      WITH history AS (
        SELECT invoice_amount, dup_key
        FROM krishna_bhandari.silver.validated_invoices
        WHERE batch_id = 'history' AND size(rule_codes) = 0 AND invoice_amount IS NOT NULL
          AND department = 'Electricity'
      ), center AS (
        SELECT median(invoice_amount) AS med FROM history
      )
      SELECT 'streetlight_maintenance_v1' AS baseline_id, 'Electricity' AS department,
             count(*) AS n, med AS baseline_median, median(abs(invoice_amount - med)) AS baseline_mad,
             'history' AS built_from_batch, current_timestamp() AS frozen_at, v_run_id AS run_id
      FROM history CROSS JOIN center GROUP BY med
      HAVING count(*) = 200 AND count(DISTINCT dup_key) = 200
    ) s ON t.baseline_id = s.baseline_id
    WHEN NOT MATCHED THEN INSERT *;
  END IF;

  MERGE INTO krishna_bhandari.monitoring.invoice_risk_scores t
  USING (
    WITH inputs AS (
      SELECT v.source_id, v.payload_hash, v.batch_id, v.invoice_id, v.invoice_amount,
             b.baseline_id, b.baseline_median, b.baseline_mad, b.n AS baseline_n,
             v.run_id AS validation_run_id,
             CASE WHEN array_contains(v.rule_codes, 'AI_EXTRACTION_FAILED') THEN 'AI_EXTRACTION_FAILED'
                  WHEN v.invoice_amount IS NULL THEN 'INVALID_AMOUNT'
                  WHEN b.baseline_id IS NULL THEN 'NO_BASELINE'
                  WHEN b.n < 5 THEN 'BASELINE_TOO_SMALL'
                  WHEN b.baseline_mad IS NULL OR b.baseline_mad = 0 THEN 'MAD_ZERO'
             END AS not_scored_reason
      FROM krishna_bhandari.silver.validated_invoices v
      LEFT JOIN krishna_bhandari.monitoring.anomaly_baseline b ON b.baseline_id = 'streetlight_maintenance_v1'
      WHERE v.batch_id = v_batch
    )
    SELECT *,
           CASE WHEN not_scored_reason IS NOT NULL THEN 'NOT_SCORED'
                WHEN batch_id = 'history' THEN 'BASELINE' ELSE 'SCORED' END AS score_status,
           CASE WHEN score_status = 'SCORED'
                THEN 0.6745 * (invoice_amount - baseline_median) / baseline_mad END AS robust_z,
           abs(robust_z) > 3.5 AS is_anomaly,
           CASE WHEN score_status = 'SCORED' THEN concat(
             '0.6745 x (', invoice_amount, ' - ', baseline_median, ') / ', baseline_mad,
             ' = ', round(robust_z, 2), '; flag if absolute score > 3.5')
             ELSE coalesce(not_scored_reason, 'Frozen history member') END AS score_explanation,
           v_run_id AS run_id, current_timestamp() AS scored_at
    FROM inputs
  ) s ON t.source_id = s.source_id AND t.payload_hash = s.payload_hash
  WHEN MATCHED AND (t.validation_run_id <> s.validation_run_id OR NOT (t.baseline_id <=> s.baseline_id))
    THEN UPDATE SET *
  WHEN NOT MATCHED THEN INSERT *;

  SET (v_new, v_ids) = (
    SELECT count_if(run_id = v_run_id), collect_set(IF(is_anomaly OR score_status = 'NOT_SCORED', source_id, NULL))
    FROM krishna_bhandari.monitoring.invoice_risk_scores WHERE batch_id = v_batch
  );
  UPDATE krishna_bhandari.monitoring.pipeline_runs
  SET status = 'SUCCEEDED', ended_at = current_timestamp(), rows_in = v_in, rows_new = v_new,
      rows_replayed = v_in - v_new, rows_out = v_in, affected_ids = v_ids
  WHERE run_id = v_run_id;
  SELECT baseline_n, baseline_median, baseline_mad, score_status, not_scored_reason,
         count(*) AS receipts, count_if(is_anomaly) AS anomalies
  FROM krishna_bhandari.monitoring.invoice_risk_scores WHERE batch_id = v_batch GROUP BY ALL;
END;
