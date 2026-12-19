-- Databricks notebook source
BEGIN
  DECLARE v_run_id STRING DEFAULT uuid();
  DECLARE v_batch STRING DEFAULT :batch_id;
  DECLARE v_error STRING;
  DECLARE v_state STRING;
  DECLARE v_in BIGINT;
  DECLARE v_new BIGINT;
  DECLARE v_published BIGINT;
  DECLARE v_pending BIGINT;
  DECLARE v_missing BIGINT;
  DECLARE v_ids ARRAY<STRING>;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_error = MESSAGE_TEXT, v_state = RETURNED_SQLSTATE;
    UPDATE krishna_bhandari.monitoring.pipeline_runs
    SET status = 'FAILED', ended_at = current_timestamp(), rows_in = v_in, rows_new = v_new,
        rows_replayed = v_in - v_new, rows_out = v_published, affected_ids = v_ids,
        error_category = IF(v_state = '45001', 'DEPENDENCY', 'TECHNICAL'), error_message = v_error
    WHERE run_id = v_run_id;
    RESIGNAL;
  END;

  INSERT INTO krishna_bhandari.monitoring.pipeline_runs
    (run_id, batch_id, stage, started_at, status, retry_of_run_id)
  SELECT v_run_id, v_batch, 'publish', current_timestamp(), 'RUNNING',
         IF(max_by(status, started_at) = 'FAILED', max_by(run_id, started_at), NULL)
  FROM krishna_bhandari.monitoring.pipeline_runs WHERE batch_id = v_batch AND stage = 'publish';

  CREATE TABLE IF NOT EXISTS krishna_bhandari.gold.trusted_invoices (
    invoice_id STRING, contractor STRING, department STRING, site STRING, work_order_id STRING,
    invoice_date DATE, currency STRING, invoice_amount DECIMAL(18,2), approved_amount DECIMAL(18,2),
    dup_key STRING, batch_id STRING, invoice_source_id STRING, invoice_payload_hash STRING,
    work_order_source_id STRING, work_order_payload_hash STRING, published_run_id STRING, published_at TIMESTAMP
  ) USING DELTA;
  CREATE TABLE IF NOT EXISTS krishna_bhandari.silver.quarantine_records (
    source_id STRING, payload_hash STRING, batch_id STRING, invoice_id STRING, contractor STRING,
    work_order_id STRING, work_order_source_id STRING, work_order_payload_hash STRING,
    final_rule_codes ARRAY<STRING>, total_text STRING, invoice_amount DECIMAL(18,2),
    approved_amount DECIMAL(18,2), excess_amount DECIMAL(18,2), recommended_action STRING,
    review_status STRING, run_id STRING, quarantined_at TIMESTAMP
  ) USING DELTA;

  SET (v_in, v_new) = (
    SELECT count(*), count_if(v.disposition IS NULL)
    FROM krishna_bhandari.bronze.raw_documents d
    LEFT JOIN krishna_bhandari.silver.validated_invoices v USING (source_id, payload_hash)
    WHERE d.batch_id = v_batch
  );
  IF v_in = 0 OR EXISTS (
    SELECT 1 FROM krishna_bhandari.bronze.raw_documents d
    LEFT JOIN krishna_bhandari.silver.validated_invoices v USING (source_id, payload_hash)
    LEFT JOIN krishna_bhandari.monitoring.invoice_risk_scores s
      ON s.source_id = d.source_id AND s.payload_hash = d.payload_hash AND s.validation_run_id = v.run_id
    WHERE d.batch_id = v_batch AND s.source_id IS NULL
  ) THEN
    SIGNAL SQLSTATE '45001' SET MESSAGE_TEXT = 'Validation or scoring is missing or stale for this batch';
  END IF;

  -- A held or retrying bill must never reserve a business key. Prefer previously published evidence.
  MERGE INTO krishna_bhandari.silver.validated_invoices t
  USING (
    WITH scored AS (
      SELECT v.source_id, v.payload_hash, v.dup_key, v.arrival_time,
             IF(s.is_anomaly, array_union(v.rule_codes, array('AMOUNT_ANOMALY')), v.rule_codes) AS rules
      FROM krishna_bhandari.silver.validated_invoices v
      JOIN krishna_bhandari.monitoring.invoice_risk_scores s USING (source_id, payload_hash)
      WHERE v.batch_id = v_batch
    ), winners AS (
      SELECT dup_key, source_id, payload_hash FROM scored WHERE size(rules) = 0
      QUALIFY row_number() OVER (PARTITION BY dup_key ORDER BY arrival_time, source_id, payload_hash) = 1
    ), decisions AS (
      SELECT s.source_id, s.payload_hash, s.rules,
             CASE WHEN g.dup_key IS NOT NULL THEN
                    IF(g.invoice_source_id <> s.source_id OR g.invoice_payload_hash <> s.payload_hash,
                       g.invoice_source_id, NULL)
                  WHEN w.source_id <> s.source_id OR w.payload_hash <> s.payload_hash THEN w.source_id
             END AS duplicate_of
      FROM scored s LEFT JOIN krishna_bhandari.gold.trusted_invoices g ON g.dup_key = s.dup_key
      LEFT JOIN winners w ON w.dup_key = s.dup_key
    )
    SELECT source_id, payload_hash, duplicate_of,
           IF(duplicate_of IS NOT NULL, array_union(rules, array('DUPLICATE_INVOICE')), rules) AS final_rule_codes,
           CASE WHEN array_contains(rules, 'AI_EXTRACTION_FAILED') THEN 'RETRY_PENDING'
                WHEN duplicate_of IS NOT NULL THEN 'DUPLICATE'
                WHEN size(rules) > 0 THEN 'HELD'
                ELSE 'PUBLISHED' END AS disposition
    FROM decisions
  ) s ON t.source_id = s.source_id AND t.payload_hash = s.payload_hash
  WHEN MATCHED AND t.disposition IS NULL THEN UPDATE SET
    duplicate_of = s.duplicate_of, final_rule_codes = s.final_rule_codes, disposition = s.disposition;

  MERGE INTO krishna_bhandari.gold.trusted_invoices t
  USING (
    SELECT invoice_id, contractor, department, site, work_order_id, invoice_date, currency,
           invoice_amount, approved_amount, dup_key, batch_id, source_id AS invoice_source_id,
           payload_hash AS invoice_payload_hash, work_order_source_id, work_order_payload_hash,
           v_run_id AS published_run_id, current_timestamp() AS published_at
    FROM krishna_bhandari.silver.validated_invoices
    WHERE batch_id = v_batch AND disposition = 'PUBLISHED' AND is_matched AND size(final_rule_codes) = 0
  ) s ON t.dup_key = s.dup_key
  WHEN NOT MATCHED THEN INSERT *;

  MERGE INTO krishna_bhandari.silver.quarantine_records t
  USING (
    SELECT source_id, payload_hash, batch_id, invoice_id, contractor, work_order_id,
           work_order_source_id, work_order_payload_hash, final_rule_codes, total_text,
           invoice_amount, approved_amount,
           CASE WHEN is_matched AND invoice_amount IS NOT NULL
                THEN greatest(invoice_amount - approved_amount, 0) END AS excess_amount,
           CASE WHEN array_contains(final_rule_codes, 'OVER_LIMIT') THEN 'Request an approved amendment'
                WHEN array_contains(final_rule_codes, 'SCHEMA_DRIFT') THEN 'Confirm the approval schema with the order owner'
                WHEN array_contains(final_rule_codes, 'WORK_ORDER_NOT_FOUND') THEN 'Request the missing work order'
                WHEN array_contains(final_rule_codes, 'AMOUNT_ANOMALY') THEN 'Check the amount against comparable repairs'
                WHEN array_contains(final_rule_codes, 'LATE_ARRIVAL') THEN 'Investigate the delivery delay'
                ELSE 'Verify the source invoice and request a correction' END AS recommended_action,
           'OPEN' AS review_status, v_run_id AS run_id, current_timestamp() AS quarantined_at
    FROM krishna_bhandari.silver.validated_invoices WHERE batch_id = v_batch AND disposition = 'HELD'
  ) s ON t.source_id = s.source_id AND t.payload_hash = s.payload_hash
  WHEN NOT MATCHED THEN INSERT *;

  -- Reconcile persisted destinations, not just the intended Silver dispositions.
  CREATE OR REPLACE TEMP TABLE receipt_check AS
  SELECT d.source_id, d.payload_hash, d.batch_id, v.disposition, v.final_rule_codes,
         CASE WHEN v.disposition = 'PUBLISHED' THEN g.invoice_source_id IS NOT NULL AND q.source_id IS NULL
              WHEN v.disposition = 'HELD' THEN q.source_id IS NOT NULL AND g.invoice_source_id IS NULL
              WHEN v.disposition IN ('DUPLICATE','RETRY_PENDING') THEN g.invoice_source_id IS NULL AND q.source_id IS NULL
              ELSE false END AS accounted
  FROM krishna_bhandari.bronze.raw_documents d
  LEFT JOIN krishna_bhandari.silver.validated_invoices v USING (source_id, payload_hash)
  LEFT JOIN krishna_bhandari.gold.trusted_invoices g
    ON g.invoice_source_id = d.source_id AND g.invoice_payload_hash = d.payload_hash
  LEFT JOIN krishna_bhandari.silver.quarantine_records q
    ON q.source_id = d.source_id AND q.payload_hash = d.payload_hash;

  MERGE INTO krishna_bhandari.monitoring.data_quality_logs t
  USING (
    WITH checks AS (
      SELECT source_id, accounted, final_rule_codes,
             explode(array('DUPLICATE_INVOICE','AMOUNT_ANOMALY','UNACCOUNTED')) AS rule_code
      FROM receipt_check WHERE batch_id = v_batch
    ), results AS (
      SELECT *, IF(rule_code = 'UNACCOUNTED', NOT accounted, array_contains(final_rule_codes, rule_code)) AS failed
      FROM checks
    )
    SELECT v_run_id AS run_id, v_batch AS batch_id, 'publish' AS stage, rule_code,
           count_if(failed) AS failed_count, count(*) AS checked_count,
           array_sort(collect_set(IF(failed, source_id, NULL))) AS affected_ids, current_timestamp() AS checked_at
    FROM results GROUP BY rule_code
  ) s ON t.batch_id = s.batch_id AND t.stage = s.stage AND t.rule_code = s.rule_code
  WHEN MATCHED AND (t.affected_ids <> s.affected_ids OR t.checked_count <> s.checked_count
                    OR t.failed_count <> s.failed_count) THEN UPDATE SET *
  WHEN NOT MATCHED THEN INSERT *;

  SET (v_published, v_missing, v_pending, v_ids) = (
    SELECT count_if(disposition = 'PUBLISHED' AND accounted),
           count_if(NOT accounted) + abs(count(*) - v_in), count_if(disposition = 'RETRY_PENDING'),
           collect_set(IF(NOT accounted OR disposition <> 'PUBLISHED', source_id, NULL))
    FROM receipt_check WHERE batch_id = v_batch
  );
  IF v_missing > 0 OR v_pending > 0 THEN
    SIGNAL SQLSTATE '45002' SET MESSAGE_TEXT = 'Unaccounted or retry-pending receipts; inspect the run and retry this batch';
  END IF;

  CREATE VIEW IF NOT EXISTS krishna_bhandari.gold.business_metrics AS
  SELECT department, currency, count(*) AS published_invoices, sum(invoice_amount) AS published_amount,
         sum(approved_amount) AS approved_amount
  FROM krishna_bhandari.gold.trusted_invoices GROUP BY department, currency;

  UPDATE krishna_bhandari.monitoring.pipeline_runs
  SET status = 'SUCCEEDED', ended_at = current_timestamp(), rows_in = v_in, rows_new = v_new,
      rows_replayed = v_in - v_new, rows_out = v_published, affected_ids = v_ids
  WHERE run_id = v_run_id;
  SELECT count(*) AS received, count_if(disposition = 'PUBLISHED') AS published,
         count_if(disposition = 'HELD') AS held, count_if(disposition = 'DUPLICATE') AS duplicates,
         count_if(disposition = 'RETRY_PENDING') AS retry_pending, count_if(NOT accounted) AS unaccounted
  FROM receipt_check;
END;
