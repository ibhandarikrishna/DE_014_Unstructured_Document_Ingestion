-- Databricks notebook source
BEGIN
  DECLARE v_run_id STRING DEFAULT uuid();
  DECLARE v_batch STRING DEFAULT :batch_id;
  DECLARE v_mode STRING DEFAULT :mode;
  DECLARE v_simulate STRING DEFAULT :simulate_failure;
  DECLARE v_version STRING DEFAULT 'ext-v1';
  DECLARE v_error STRING;
  DECLARE v_state STRING;
  DECLARE v_calls BIGINT;
  DECLARE v_payloads BIGINT;
  DECLARE v_attempts BIGINT;
  DECLARE v_failed ARRAY<STRING>;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_error = MESSAGE_TEXT, v_state = RETURNED_SQLSTATE;
    UPDATE krishna_bhandari.monitoring.pipeline_runs
    SET status = 'FAILED', ended_at = current_timestamp(),
        error_category = IF(v_state = '45001', 'DEPENDENCY', 'TECHNICAL'),
        error_message = v_error, rows_in = v_calls
    WHERE run_id = v_run_id;
    RESIGNAL;
  END;

  INSERT INTO krishna_bhandari.monitoring.pipeline_runs
    (run_id, batch_id, stage, started_at, status, retry_of_run_id)
  SELECT v_run_id, v_batch, 'extraction', current_timestamp(), 'RUNNING',
         IF(max_by(status, started_at) = 'FAILED', max_by(run_id, started_at), NULL)
  FROM krishna_bhandari.monitoring.pipeline_runs
  WHERE batch_id = v_batch AND stage = 'extraction';

  IF v_batch IS NULL OR v_mode IS NULL OR v_simulate IS NULL
     OR v_batch NOT IN ('history', 'clean', 'fault') OR v_mode NOT IN ('smoke', 'batch')
     OR NOT (v_simulate = 'none' OR (v_simulate = 'DOC-042' AND v_batch = 'fault' AND v_mode = 'batch')) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid batch, mode or simulated failure';
  END IF;
  IF v_mode = 'batch' AND v_batch <> 'history' AND NOT EXISTS (
    SELECT 1 FROM krishna_bhandari.monitoring.pipeline_runs
    WHERE stage = 'publish' AND status = 'SUCCEEDED'
      AND batch_id = IF(v_batch = 'clean', 'history', 'clean')
  ) THEN
    SIGNAL SQLSTATE '45001' SET MESSAGE_TEXT = 'Publish history, then clean, before processing the next batch';
  END IF;

  CREATE TABLE IF NOT EXISTS krishna_bhandari.silver.extracted_invoices (
    payload_hash STRING, extraction_version STRING, attempt INT, first_source_id STRING,
    invoice_id STRING, work_order_id STRING, contractor STRING, invoice_date_text STRING,
    currency STRING, total_text STRING, total_in_document BOOLEAN, extraction_status STRING,
    error_category STRING, error_message STRING, ai_function STRING, evidence_json STRING,
    run_id STRING, extracted_at TIMESTAMP
  ) USING DELTA;

  -- Pick the smoke document BEFORE checking the cache: replay must not advance to another bill.
  CREATE OR REPLACE TEMP TABLE extraction_queue (
    payload_hash STRING, first_source_id STRING, document_text STRING, attempt INT, cached BOOLEAN
  );
  INSERT INTO extraction_queue
  WITH distinct_texts AS (
    SELECT payload_hash, min(source_id) AS first_source_id, any_value(document_text) AS document_text
    FROM krishna_bhandari.bronze.raw_documents
    WHERE batch_id = v_batch AND feed = 'invoice'
    GROUP BY payload_hash
  ), payloads AS (
    SELECT *, row_number() OVER (ORDER BY first_source_id, payload_hash) AS position
    FROM distinct_texts
  )
  SELECT p.payload_hash, p.first_source_id, p.document_text, coalesce(max(e.attempt), 0) + 1,
         count_if(e.extraction_status = 'OK') > 0
  FROM payloads p LEFT JOIN krishna_bhandari.silver.extracted_invoices e
    ON p.payload_hash = e.payload_hash AND e.extraction_version = v_version
  WHERE p.position = 1 OR v_mode = 'batch'
  GROUP BY p.payload_hash, p.first_source_id, p.document_text;

  SET (v_payloads, v_attempts, v_calls) = (
    SELECT count(*), count_if(NOT cached), count_if(NOT cached AND first_source_id <> v_simulate)
    FROM extraction_queue
  );
  IF v_payloads = 0 THEN
    SIGNAL SQLSTATE '45001' SET MESSAGE_TEXT = 'Run Bronze for this batch before extraction';
  END IF;

  -- Materialize once so reading six fields or executing a MERGE cannot repeat inference.
  CREATE OR REPLACE TEMP TABLE extraction_results (
    payload_hash STRING, first_source_id STRING, attempt INT, document_text STRING, evidence_json STRING
  );
  IF v_calls > 0 THEN
    INSERT INTO extraction_results
    SELECT payload_hash, first_source_id, attempt, document_text,
           to_json(ai_extract(document_text, '{
             "invoice_id":{"type":"string","description":"Invoice identifier including INV- prefix"},
             "work_order_id":{"type":"string","description":"Work order identifier including WO- prefix"},
             "contractor":{"type":"string","description":"Company performing the repairs, exact name only"},
             "invoice_date":{"type":"string","description":"Invoice issue date exactly as written"},
             "currency":{"type":"string","description":"Three-letter currency code"},
             "total_text":{"type":"string","description":"Final payment requested, including currency prefix, original commas and spelling, e.g. INR 8,000. Copy verbatim even if malformed. Never a component, never calculate or correct. Null if absent."}
           }', map('version','2.1','enableCitations','true','enableConfidenceScores','true')))
    FROM extraction_queue WHERE NOT cached AND first_source_id <> v_simulate;
  END IF;
  INSERT INTO extraction_results
  SELECT payload_hash, first_source_id, attempt, document_text, NULL
  FROM extraction_queue WHERE NOT cached AND first_source_id = v_simulate;

  MERGE INTO krishna_bhandari.silver.extracted_invoices t
  USING (
    WITH parsed AS (
      SELECT *, parse_json(evidence_json) AS result FROM extraction_results
    )
    SELECT payload_hash, v_version AS extraction_version, attempt, first_source_id,
           nullif(upper(trim(result:response.invoice_id.value::STRING)), '') AS invoice_id,
           nullif(upper(trim(result:response.work_order_id.value::STRING)), '') AS work_order_id,
           nullif(trim(result:response.contractor.value::STRING), '') AS contractor,
           nullif(trim(result:response.invoice_date.value::STRING), '') AS invoice_date_text,
           nullif(upper(trim(result:response.currency.value::STRING)), '') AS currency,
           nullif(trim(result:response.total_text.value::STRING), '') AS total_text,
           total_text IS NOT NULL AND instr(document_text, total_text) > 0 AS total_in_document,
           CASE WHEN first_source_id = v_simulate THEN 'SIMULATED_AI_TIMEOUT'
                WHEN result:error_message::STRING IS NOT NULL THEN result:error_message::STRING
                WHEN result:response IS NULL OR is_variant_null(result:response) THEN 'No AI response'
           END AS error_message,
           IF(error_message IS NULL, 'OK', 'FAILED') AS extraction_status,
           IF(error_message IS NULL, NULL, 'TECHNICAL') AS error_category,
           'ai_extract' AS ai_function, evidence_json, v_run_id AS run_id, current_timestamp() AS extracted_at
    FROM parsed
  ) s ON t.payload_hash = s.payload_hash AND t.extraction_version = s.extraction_version AND t.attempt = s.attempt
  WHEN NOT MATCHED THEN INSERT *;

  SET v_failed = (
    SELECT collect_set(first_source_id) FROM krishna_bhandari.silver.extracted_invoices
    WHERE run_id = v_run_id AND extraction_status = 'FAILED'
  );
  UPDATE krishna_bhandari.monitoring.pipeline_runs
  SET status = IF(size(v_failed) > 0, 'FAILED', 'SUCCEEDED'), ended_at = current_timestamp(),
      rows_in = v_calls, rows_new = v_attempts, rows_replayed = v_payloads - v_attempts,
      rows_out = v_attempts - size(v_failed), affected_ids = v_failed,
      error_category = IF(size(v_failed) > 0, 'TECHNICAL', NULL),
      error_message = IF(size(v_failed) > 0, 'See extracted_invoices for per-payload errors', NULL)
  WHERE run_id = v_run_id;

  -- Per-row errors continue to Silver so they can be accounted for as RETRY_PENDING.
  IF v_mode = 'smoke' AND size(v_failed) > 0 THEN
    SIGNAL SQLSTATE '45002' SET MESSAGE_TEXT = 'Smoke extraction failed; inspect silver.extracted_invoices';
  END IF;
  SELECT v_calls AS ai_calls, q.first_source_id, e.invoice_id, e.work_order_id, e.contractor,
         e.invoice_date_text, e.currency, e.total_text, e.total_in_document,
         IF(e.total_in_document, instr(q.document_text, e.total_text) - 1, NULL) AS total_start,
         IF(e.total_in_document, instr(q.document_text, e.total_text) - 1 + length(e.total_text), NULL) AS total_stop,
         e.error_message, e.evidence_json
  FROM extraction_queue q JOIN krishna_bhandari.silver.extracted_invoices e USING (payload_hash)
  WHERE e.extraction_version = v_version
  ORDER BY q.first_source_id, e.attempt DESC LIMIT 3;
END;
