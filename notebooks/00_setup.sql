-- Databricks notebook source
CREATE SCHEMA IF NOT EXISTS krishna_bhandari.bronze;

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS krishna_bhandari.silver;

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS krishna_bhandari.gold;

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS krishna_bhandari.monitoring;

-- COMMAND ----------

-- The operations dashboard reads this run log. Same definition as 02_bronze_ingestion.sql;
-- creating it here lets the dashboard load (empty) before the first Bronze run.
CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.pipeline_runs (
  run_id STRING, batch_id STRING, stage STRING, status STRING,
  started_at TIMESTAMP, ended_at TIMESTAMP,
  rows_in BIGINT, rows_new BIGINT, rows_replayed BIGINT, rows_out BIGINT,
  affected_ids ARRAY<STRING>, error_category STRING, error_message STRING,
  retry_of_run_id STRING
) USING DELTA;

-- COMMAND ----------

SHOW SCHEMAS IN krishna_bhandari LIKE 'bronze|silver|gold|monitoring';
