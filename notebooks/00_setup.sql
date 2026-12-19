-- Databricks notebook source
CREATE SCHEMA IF NOT EXISTS krishna_bhandari.bronze;

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS krishna_bhandari.silver;

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS krishna_bhandari.gold;

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS krishna_bhandari.monitoring;

-- COMMAND ----------

SELECT schema_name
FROM krishna_bhandari.information_schema.schemata
WHERE schema_name IN ('bronze', 'silver', 'gold', 'monitoring')
ORDER BY schema_name;
