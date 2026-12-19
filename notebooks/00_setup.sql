-- Databricks notebook source
CREATE SCHEMA IF NOT EXISTS krishna_bhandari.bronze;

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS krishna_bhandari.silver;

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS krishna_bhandari.gold;

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS krishna_bhandari.monitoring;

-- COMMAND ----------

SHOW SCHEMAS IN krishna_bhandari LIKE 'bronze|silver|gold|monitoring';
