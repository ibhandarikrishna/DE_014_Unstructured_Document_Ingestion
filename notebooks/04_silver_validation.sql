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
  SELECT v_run_id, v_batch, 'validation', current_timestamp(), 'RUNNING',
         IF(max_by(status, started_at) = 'FAILED', max_by(run_id, started_at), NULL)
  FROM krishna_bhandari.monitoring.pipeline_runs WHERE batch_id = v_batch AND stage = 'validation';

  CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.data_quality_logs (
    run_id STRING, batch_id STRING, stage STRING, rule_code STRING, failed_count BIGINT,
    checked_count BIGINT, affected_ids ARRAY<STRING>, checked_at TIMESTAMP
  ) USING DELTA;
  CREATE TABLE IF NOT EXISTS krishna_bhandari.silver.work_orders (
    feed STRING, work_order_source_id STRING, work_order_payload_hash STRING, batch_id STRING,
    event_time TIMESTAMP, arrival_time TIMESTAMP, ingested_at TIMESTAMP, first_run_id STRING,
    work_order_id STRING, department STRING, site STRING, contractor STRING, currency STRING,
    status STRING, approved_amount DECIMAL(18,2), missing_keys ARRAY<STRING>,
    unexpected_keys ARRAY<STRING>, schema_status STRING, run_id STRING
  ) USING DELTA;
  CREATE TABLE IF NOT EXISTS krishna_bhandari.silver.validated_invoices (
    feed STRING, source_id STRING, payload_hash STRING, batch_id STRING, first_run_id STRING,
    event_time TIMESTAMP, arrival_time TIMESTAMP, ingested_at TIMESTAMP,
    extraction_run_id STRING, invoice_id STRING, work_order_id STRING, contractor STRING,
    currency STRING, invoice_date_text STRING, invoice_date DATE, total_text STRING,
    invoice_amount DECIMAL(18,2), work_order_source_id STRING, work_order_payload_hash STRING,
    department STRING, site STRING, wo_contractor STRING, approved_amount DECIMAL(18,2),
    is_matched BOOLEAN, dup_key STRING, duplicate_of STRING, rule_codes ARRAY<STRING>,
    final_rule_codes ARRAY<STRING>, disposition STRING, run_id STRING, validated_at TIMESTAMP
  ) USING DELTA;

  SET v_in = (SELECT count(*) FROM krishna_bhandari.bronze.raw_documents WHERE batch_id = v_batch);
  IF v_in = 0 OR EXISTS (
    SELECT 1 FROM krishna_bhandari.bronze.raw_documents d
    LEFT ANTI JOIN krishna_bhandari.silver.extracted_invoices e
      ON e.payload_hash = d.payload_hash AND e.extraction_version = 'ext-v1'
    WHERE d.batch_id = v_batch
  ) THEN
    SIGNAL SQLSTATE '45001' SET MESSAGE_TEXT = 'A complete batch of extraction attempts is required';
  END IF;

  -- Retain every order version. Resolve the latest approval only when matching an invoice.
  MERGE INTO krishna_bhandari.silver.work_orders t
  USING (
    WITH parsed AS (
      SELECT b.*, from_json(b.raw_json, 'MAP<STRING,STRING>') AS m,
             array('source_id','batch_id','event_time','arrival_time','work_order_id',
                   'department','site','contractor','approved_amount','currency','status') AS required_keys
      FROM krishna_bhandari.bronze.raw_work_orders b
      LEFT ANTI JOIN krishna_bhandari.silver.work_orders w
        ON b.source_id = w.work_order_source_id AND b.payload_hash = w.work_order_payload_hash
    )
    SELECT feed, source_id AS work_order_source_id, payload_hash AS work_order_payload_hash,
           batch_id, event_time, arrival_time, ingested_at, first_run_id,
           upper(trim(m['work_order_id'])) AS work_order_id, trim(m['department']) AS department,
           trim(m['site']) AS site, trim(m['contractor']) AS contractor,
           upper(trim(m['currency'])) AS currency, m['status'] AS status,
           CASE WHEN m['approved_amount'] RLIKE '^[0-9]+([.][0-9]{1,2})?$'
                THEN try_cast(m['approved_amount'] AS DECIMAL(18,2)) END AS approved_amount,
           array_except(required_keys, map_keys(m)) AS missing_keys,
           array_except(map_keys(m), required_keys) AS unexpected_keys,
           CASE WHEN size(missing_keys) = 0 AND size(unexpected_keys) = 0
                  AND work_order_id RLIKE '^WO-[0-9]+$' AND department <> '' AND site <> ''
                  AND contractor <> '' AND currency <> '' AND approved_amount > 0 AND status = 'APPROVED'
                THEN 'CONFORMING' ELSE 'SCHEMA_EXCEPTION' END AS schema_status,
           v_run_id AS run_id
    FROM parsed
  ) s ON t.work_order_source_id = s.work_order_source_id AND t.work_order_payload_hash = s.work_order_payload_hash
  WHEN NOT MATCHED THEN INSERT *;

  MERGE INTO krishna_bhandari.silver.validated_invoices t
  USING (
    WITH latest AS (
      SELECT * FROM krishna_bhandari.silver.extracted_invoices
      WHERE extraction_version = 'ext-v1'
      QUALIFY row_number() OVER (PARTITION BY payload_hash ORDER BY attempt DESC) = 1
    ), orders AS (
      SELECT * FROM krishna_bhandari.silver.work_orders
      QUALIFY row_number() OVER (PARTITION BY work_order_id
        ORDER BY arrival_time DESC, ingested_at DESC, work_order_source_id, work_order_payload_hash) = 1
    ), tokens AS (
      SELECT d.*, e.run_id AS extraction_run_id, e.extraction_status, e.invoice_id, e.work_order_id,
             e.currency, e.invoice_date_text, e.total_text AS raw_total, e.contractor AS raw_contractor,
             regexp_extract(d.document_text, r'^([A-Za-z][A-Za-z .&]+) - (?:Invoice |INV-)', 1) AS seller_heading,
             regexp_extract_all(d.document_text, r'\bINR\s+[A-Za-z0-9,]+(?:\.[0-9]+)?(?=\s|[.;)](?:\s|$)|$)', 0) AS source_amounts,
             regexp_extract_all(e.total_text, r'\bINR\s*[A-Za-z0-9,]+(?:\.[0-9]+)?(?=\s|[.;)](?:\s|$)|$)', 0) AS model_amounts
      FROM krishna_bhandari.bronze.raw_documents d JOIN latest e USING (payload_hash)
      WHERE d.batch_id = v_batch
    ), evidence AS (
      -- Accept only a single amount token backed by an exact source value apart from spaces.
      SELECT *,
             array_distinct(filter(source_amounts, x -> size(model_amounts) = 1
               AND regexp_replace(x, r'\s+', '') = regexp_replace(get(model_amounts, 0), r'\s+', ''))) AS total_spans,
             filter(regexp_extract_all(document_text, r'\b(?:[0-9]{1,2} [A-Za-z]+ [0-9]{4}|[0-9]{4}-[0-9]{2}-[0-9]{2})\b', 0),
               x -> replace(x, ' ', '') = replace(invoice_date_text, ' ', '')) AS date_spans,
             -- A copied seller heading can disprove a model typo; never copy the order's contractor.
             CASE WHEN seller_heading <> '' AND NOT contains(lower(document_text), lower(raw_contractor))
                  THEN seller_heading ELSE raw_contractor END AS contractor
      FROM tokens
    ), matched AS (
      SELECT d.feed, d.source_id, d.payload_hash, d.batch_id, d.first_run_id, d.event_time,
             d.arrival_time, d.ingested_at, d.extraction_run_id, d.extraction_status,
             d.invoice_id, d.work_order_id, d.contractor, d.currency, d.invoice_date_text,
             coalesce(try_cast(get(d.date_spans, 0) AS DATE),
                      try_to_timestamp(get(d.date_spans, 0), 'd MMM yyyy')::DATE,
                      try_to_timestamp(get(d.date_spans, 0), 'd MMMM yyyy')::DATE) AS invoice_date,
             IF(size(d.total_spans) = 1, get(d.total_spans, 0), d.raw_total) AS total_text,
             size(d.total_spans) = 1 AS total_in_document, contains(upper(d.document_text), d.invoice_id) AS id_evidence,
             contains(upper(d.document_text), d.work_order_id) AS order_evidence,
             w.work_order_source_id, w.work_order_payload_hash, w.department, w.site,
             w.contractor AS wo_contractor, w.approved_amount, w.schema_status, w.currency AS wo_currency,
             upper(regexp_replace(d.contractor, '[^A-Za-z0-9]', '')) AS contractor_key,
             contractor_key = upper(regexp_replace(w.contractor, '[^A-Za-z0-9]', '')) AS same_contractor,
             concat(contractor_key, '|', d.invoice_id) AS dup_key
      FROM evidence d LEFT JOIN orders w ON w.work_order_id = d.work_order_id
    ), amounts AS (
      SELECT *, regexp_replace(total_text, '^INR +', '') AS digits,
             CASE WHEN total_in_document AND digits RLIKE '^([0-9]+|[0-9]{1,3}(,[0-9]{3})+)([.][0-9]{1,2})?$'
                  THEN try_cast(replace(digits, ',', '') AS DECIMAL(18,2)) END AS amount,
             coalesce(schema_status = 'CONFORMING' AND same_contractor AND currency = wo_currency, false) AS is_matched
      FROM matched
    )
    SELECT feed, source_id, payload_hash, batch_id, first_run_id, event_time, arrival_time, ingested_at,
           extraction_run_id, invoice_id, work_order_id, contractor, currency, invoice_date_text,
           invoice_date, total_text, IF(amount > 0, amount, NULL) AS invoice_amount,
           work_order_source_id, work_order_payload_hash, department, site, wo_contractor,
           approved_amount, is_matched, dup_key, CAST(NULL AS STRING) AS duplicate_of,
           CASE WHEN extraction_status <> 'OK' THEN array('AI_EXTRACTION_FAILED')
                ELSE array_compact(array(
                  IF(invoice_id IS NULL OR NOT id_evidence OR NOT (invoice_id RLIKE '^INV-[0-9]+$')
                     OR contractor_key IS NULL OR contractor_key = '' OR invoice_date IS NULL
                     OR currency IS NULL OR work_order_id IS NULL OR NOT order_evidence, 'INCOMPLETE_INVOICE', NULL),
                  IF(total_text IS NULL, 'MISSING_TOTAL', NULL),
                  IF(total_text IS NOT NULL AND (amount IS NULL OR amount <= 0), 'INVALID_TOTAL', NULL),
                  IF(work_order_source_id IS NULL, 'WORK_ORDER_NOT_FOUND', NULL),
                  IF(schema_status = 'SCHEMA_EXCEPTION', 'SCHEMA_DRIFT', NULL),
                  IF(schema_status = 'CONFORMING' AND NOT same_contractor, 'CONTRACTOR_MISMATCH', NULL),
                  IF(currency <> 'INR' OR (schema_status = 'CONFORMING' AND currency <> wo_currency), 'CURRENCY_MISMATCH', NULL),
                  IF(is_matched AND amount > approved_amount, 'OVER_LIMIT', NULL),
                  IF(arrival_time > event_time + INTERVAL 24 HOURS, 'LATE_ARRIVAL', NULL)
                )) END AS rule_codes,
           CAST(NULL AS ARRAY<STRING>) AS final_rule_codes, CAST(NULL AS STRING) AS disposition,
           v_run_id AS run_id, current_timestamp() AS validated_at
    FROM amounts
  ) s ON t.source_id = s.source_id AND t.payload_hash = s.payload_hash
  WHEN MATCHED AND (t.disposition IS NULL OR t.disposition = 'RETRY_PENDING')
    AND (t.extraction_run_id <> s.extraction_run_id OR t.rule_codes <> s.rule_codes
         OR NOT (t.invoice_amount <=> s.invoice_amount) OR NOT (t.invoice_date <=> s.invoice_date)) THEN UPDATE SET *
  WHEN NOT MATCHED THEN INSERT *;

  MERGE INTO krishna_bhandari.monitoring.data_quality_logs t
  USING (
    WITH checks AS (
      SELECT 'validation' AS stage, source_id, rule_codes,
             explode(array('AI_EXTRACTION_FAILED','INCOMPLETE_INVOICE','MISSING_TOTAL','INVALID_TOTAL',
               'WORK_ORDER_NOT_FOUND','SCHEMA_DRIFT','CONTRACTOR_MISMATCH','CURRENCY_MISMATCH',
               'OVER_LIMIT','LATE_ARRIVAL')) AS rule_code
      FROM krishna_bhandari.silver.validated_invoices WHERE batch_id = v_batch
      UNION ALL
      SELECT 'work_orders', work_order_source_id,
             IF(schema_status = 'SCHEMA_EXCEPTION', array('SCHEMA_DRIFT'), array()), 'SCHEMA_DRIFT'
      FROM krishna_bhandari.silver.work_orders WHERE batch_id = v_batch
    )
    SELECT v_run_id AS run_id, v_batch AS batch_id, stage, rule_code,
           count_if(array_contains(rule_codes, rule_code)) AS failed_count, count(*) AS checked_count,
           array_sort(collect_set(IF(array_contains(rule_codes, rule_code), source_id, NULL))) AS affected_ids,
           current_timestamp() AS checked_at
    FROM checks GROUP BY stage, rule_code
  ) s ON t.batch_id = s.batch_id AND t.stage = s.stage AND t.rule_code = s.rule_code
  WHEN MATCHED AND (t.affected_ids <> s.affected_ids OR t.checked_count <> s.checked_count
                    OR t.failed_count <> s.failed_count) THEN UPDATE SET *
  WHEN NOT MATCHED THEN INSERT *;

  SET (v_new, v_ids) = (
    SELECT count_if(run_id = v_run_id), collect_set(IF(size(rule_codes) > 0, source_id, NULL))
    FROM krishna_bhandari.silver.validated_invoices WHERE batch_id = v_batch
  );
  UPDATE krishna_bhandari.monitoring.pipeline_runs
  SET status = 'SUCCEEDED', ended_at = current_timestamp(), rows_in = v_in, rows_new = v_new,
      rows_replayed = v_in - v_new, rows_out = v_in, affected_ids = v_ids
  WHERE run_id = v_run_id;
  SELECT stage, rule_code, checked_count, failed_count, affected_ids
  FROM krishna_bhandari.monitoring.data_quality_logs WHERE batch_id = v_batch AND failed_count > 0;
END;
