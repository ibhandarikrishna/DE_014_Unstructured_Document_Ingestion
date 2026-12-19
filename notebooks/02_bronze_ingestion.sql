-- Databricks notebook source
-- The Bronze job stages both files in krishna_bhandari.bronze.landing first.
-- Job parameter batch_id: history, clean or fault.
CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.pipeline_runs (
  run_id STRING, batch_id STRING, stage STRING, status STRING,
  started_at TIMESTAMP, ended_at TIMESTAMP,
  rows_in BIGINT, rows_new BIGINT, rows_replayed BIGINT, rows_out BIGINT,
  affected_ids ARRAY<STRING>, error_category STRING, error_message STRING,
  retry_of_run_id STRING
) USING DELTA;

-- COMMAND ----------

BEGIN
  -- A fresh ID even when only this cell is rerun.
  DECLARE v_run_id STRING DEFAULT uuid();
  DECLARE v_batch_id STRING DEFAULT :batch_id;
  DECLARE v_file_set STRING;
  DECLARE v_error STRING;
  DECLARE v_state STRING;
  DECLARE v_rows_in BIGINT;
  DECLARE v_ids ARRAY<STRING>;
  DECLARE v_keys BIGINT;
  DECLARE v_rows_new BIGINT;
  DECLARE v_rows_out BIGINT;
  DECLARE v_feeds BIGINT;
  DECLARE v_invalid BIGINT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_error = MESSAGE_TEXT, v_state = RETURNED_SQLSTATE;
    UPDATE krishna_bhandari.monitoring.pipeline_runs
    SET status = 'FAILED', ended_at = current_timestamp(),
        rows_in = v_rows_in, affected_ids = v_ids,
        error_category = CASE
          WHEN v_state IN ('45000', '22007', '22018', '22023', '22000') THEN 'SOURCE_DATA'
          WHEN v_state IN ('45001', '42K03') THEN 'DEPENDENCY'
          ELSE 'TECHNICAL'
        END,
        error_message = v_error
    WHERE run_id = v_run_id;
    RESIGNAL;
  END;

  INSERT INTO krishna_bhandari.monitoring.pipeline_runs
    (run_id, batch_id, stage, status, started_at, retry_of_run_id)
  SELECT v_run_id, v_batch_id, 'bronze', 'RUNNING', current_timestamp(),
         IF(max_by(status, started_at) = 'FAILED', max_by(run_id, started_at), NULL)
  FROM krishna_bhandari.monitoring.pipeline_runs
  WHERE stage = 'bronze' AND batch_id = v_batch_id;

  IF v_batch_id IS NULL OR v_batch_id NOT IN ('history', 'clean', 'fault') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'batch_id must be history, clean or fault';
  END IF;
  SET v_file_set = IF(v_batch_id = 'fault', 'fault', 'initial');

  CREATE TABLE IF NOT EXISTS krishna_bhandari.bronze.raw_documents (
    feed STRING, source_id STRING, batch_id STRING, payload_hash STRING,
    document_text STRING, event_time TIMESTAMP, arrival_time TIMESTAMP,
    source_file STRING, first_run_id STRING, ingested_at TIMESTAMP
  ) USING DELTA TBLPROPERTIES ('delta.appendOnly' = 'true');

  CREATE TABLE IF NOT EXISTS krishna_bhandari.bronze.raw_work_orders (
    feed STRING, source_id STRING, batch_id STRING, payload_hash STRING,
    raw_json STRING, event_time TIMESTAMP, arrival_time TIMESTAMP,
    source_file STRING, first_run_id STRING, ingested_at TIMESTAMP
  ) USING DELTA TBLPROPERTIES ('delta.appendOnly' = 'true');

  -- Snapshot both files once. Only read the work-order envelope, never rebuild the JSON.
  CREATE OR REPLACE TEMP TABLE bronze_incoming (
    feed STRING, source_id STRING, batch_id STRING, payload_hash STRING, payload STRING,
    event_time TIMESTAMP, arrival_time TIMESTAMP, source_file STRING, occurrence INT
  );
  INSERT INTO bronze_incoming
  WITH envelopes AS (
    SELECT 'invoice' AS feed, source_id, batch_id, event_time, arrival_time,
           document_text AS payload, _metadata.file_path AS source_file
    FROM read_files(
      concat('/Volumes/krishna_bhandari/bronze/landing/invoices_', v_file_set, '.txt'),
      format => 'csv', header => true, sep => '|', mode => 'FAILFAST',
      schema => 'source_id STRING, batch_id STRING, event_time STRING, arrival_time STRING, document_text STRING'
    )
    UNION ALL
    SELECT 'work_order', get_json_object(value, '$.source_id'), get_json_object(value, '$.batch_id'),
           get_json_object(value, '$.event_time'), get_json_object(value, '$.arrival_time'),
           value, _metadata.file_path
    FROM read_files(
      concat('/Volumes/krishna_bhandari/bronze/landing/work_orders_', v_file_set, '.jsonl'),
      format => 'text'
    )
  )
  SELECT feed, source_id, batch_id, sha2(payload, 256) AS payload_hash, payload,
         CAST(event_time AS TIMESTAMP) AS event_time, CAST(arrival_time AS TIMESTAMP) AS arrival_time,
         source_file,
         row_number() OVER (
           PARTITION BY feed, source_id, sha2(payload, 256)
           ORDER BY CAST(arrival_time AS TIMESTAMP), CAST(event_time AS TIMESTAMP)
         ) AS occurrence
  FROM envelopes
  -- Keep unroutable rows visible to the guard below instead of filtering them away.
  WHERE batch_id = v_batch_id OR batch_id IS NULL
     OR (v_file_set = 'initial' AND batch_id NOT IN ('history', 'clean'))
     OR (v_file_set = 'fault' AND batch_id <> 'fault');

  SET (v_rows_in, v_keys, v_feeds, v_invalid, v_ids) = (
    SELECT count(*), count_if(occurrence = 1), count(DISTINCT feed),
           count_if(batch_id IS NULL OR batch_id <> v_batch_id
                    OR source_id IS NULL OR trim(source_id) = '' OR payload IS NULL
                    OR event_time IS NULL OR arrival_time IS NULL),
           array_sort(collect_set(source_id))
    FROM bronze_incoming
  );
  IF v_invalid > 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid receipt metadata or missing payload; inspect bronze_incoming';
  END IF;
  IF v_feeds <> 2 THEN
    SIGNAL SQLSTATE '45001' SET MESSAGE_TEXT = 'Expected both invoices and work orders for the selected batch';
  END IF;

  -- Deduplicate within the source as well as against earlier runs.
  MERGE INTO krishna_bhandari.bronze.raw_documents AS t
  USING (SELECT * FROM bronze_incoming WHERE feed = 'invoice' AND occurrence = 1) AS s
  ON t.feed = s.feed AND t.source_id = s.source_id AND t.payload_hash = s.payload_hash
  WHEN NOT MATCHED THEN INSERT
    (feed, source_id, batch_id, payload_hash, document_text, event_time, arrival_time,
     source_file, first_run_id, ingested_at)
  VALUES
    (s.feed, s.source_id, s.batch_id, s.payload_hash, s.payload, s.event_time, s.arrival_time,
     s.source_file, v_run_id, current_timestamp());

  MERGE INTO krishna_bhandari.bronze.raw_work_orders AS t
  USING (SELECT * FROM bronze_incoming WHERE feed = 'work_order' AND occurrence = 1) AS s
  ON t.feed = s.feed AND t.source_id = s.source_id AND t.payload_hash = s.payload_hash
  WHEN NOT MATCHED THEN INSERT
    (feed, source_id, batch_id, payload_hash, raw_json, event_time, arrival_time,
     source_file, first_run_id, ingested_at)
  VALUES
    (s.feed, s.source_id, s.batch_id, s.payload_hash, s.payload, s.event_time, s.arrival_time,
     s.source_file, v_run_id, current_timestamp());

  SET (v_rows_new, v_rows_out) = (
    WITH landed AS (
      SELECT feed, source_id, payload_hash, first_run_id FROM krishna_bhandari.bronze.raw_documents
      UNION ALL
      SELECT feed, source_id, payload_hash, first_run_id FROM krishna_bhandari.bronze.raw_work_orders
    )
    SELECT count_if(first_run_id = v_run_id), count_if(copies = 1)
    FROM (
      SELECT feed, source_id, payload_hash, min(first_run_id) AS first_run_id, count(*) AS copies
      FROM bronze_incoming JOIN landed USING (feed, source_id, payload_hash)
      WHERE occurrence = 1
      GROUP BY feed, source_id, payload_hash
    ) AS matched_keys
  );
  IF v_rows_out <> v_keys THEN
    SIGNAL SQLSTATE '45002' SET MESSAGE_TEXT = 'Bronze receipt count does not match distinct incoming keys';
  END IF;

  UPDATE krishna_bhandari.monitoring.pipeline_runs
  SET status = 'SUCCEEDED', ended_at = current_timestamp(), affected_ids = v_ids,
      rows_in = v_rows_in, rows_new = v_rows_new, rows_replayed = v_rows_in - v_rows_new,
      rows_out = v_rows_out
  WHERE run_id = v_run_id;

  SELECT run_id, batch_id, status, rows_in, rows_new, rows_replayed, rows_out, retry_of_run_id
  FROM krishna_bhandari.monitoring.pipeline_runs WHERE run_id = v_run_id;
END;

-- COMMAND ----------

SELECT 'invoice' AS feed, count(*) AS cumulative_receipts FROM krishna_bhandari.bronze.raw_documents
UNION ALL
SELECT 'work_order', count(*) FROM krishna_bhandari.bronze.raw_work_orders;
