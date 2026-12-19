-- Databricks notebook source
-- CivicGuard AI operating model (FDE layer). Run after 08_operations.sql; safe to rerun at any time.
-- Turns rule results into ownership: every exception gets an owner, a next action, a deadline and a priority.
-- Reads only CivicGuard tables. No AI calls. No data is changed except the small rule_catalog config table.
-- Rationale: docs/fde-discovery-and-rollout-2026-12-19.md

CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.rule_catalog (
  rule_code STRING NOT NULL,
  issue_type STRING,          -- TECHNICAL / SOURCE_DATA / DEPENDENCY / JUDGEMENT / FRESHNESS / UNIQUENESS
  owner_team STRING,          -- who must act
  next_action STRING,
  auto_retry BOOLEAN,
  sla_hours INT,              -- deadline from arrival_time
  severity STRING,            -- HIGH / MEDIUM / LOW
  routing_rank INT,           -- lower wins when a receipt fails several rules
  business_meaning STRING
) USING DELTA;

-- COMMAND ----------

-- Configuration, not code: change an owner or deadline by editing a row here.
MERGE INTO krishna_bhandari.monitoring.rule_catalog t
USING (
  SELECT * FROM VALUES
    ('AI_EXTRACTION_FAILED', 'TECHNICAL',   'Platform',             'Retry automatically; do not contact the contractor',            true,   1, 'MEDIUM', 1,  'The AI service did not return a result. The document itself may be fine.'),
    ('WORK_ORDER_NOT_FOUND', 'DEPENDENCY',  'Work-order feed team', 'Check whether the order exists or was not sent',                false, 24, 'HIGH',   2,  'The bill references an order we never received.'),
    ('SCHEMA_DRIFT',         'DEPENDENCY',  'Work-order feed team', 'Confirm the field change and fix the feed contract',             false, 24, 'HIGH',   3,  'The order arrived in a changed format, so its approved amount cannot be trusted.'),
    ('OVER_LIMIT',           'JUDGEMENT',   'Finance reviewer',     'Check for an approved amendment before any payment',             false, 48, 'HIGH',   4,  'The bill is higher than the amount the city approved.'),
    ('CONTRACTOR_MISMATCH',  'SOURCE_DATA', 'Finance reviewer',     'Confirm which contractor did the work',                          false, 48, 'HIGH',   5,  'The bill and the order name different contractors.'),
    ('CURRENCY_MISMATCH',    'SOURCE_DATA', 'Finance reviewer',     'Confirm the billing currency with the contractor',               false, 48, 'MEDIUM', 6,  'The bill and the order use different currencies.'),
    ('AMOUNT_ANOMALY',       'JUDGEMENT',   'Finance reviewer',     'Ask for supporting documents',                                   false, 48, 'MEDIUM', 7,  'The amount is statistically unusual for this type of repair.'),
    ('MISSING_TOTAL',        'SOURCE_DATA', 'Contractor (via AP)',  'Request a corrected invoice',                                    false, 72, 'MEDIUM', 8,  'The bill has no total amount.'),
    ('INVALID_TOTAL',        'SOURCE_DATA', 'Contractor (via AP)',  'Request a corrected invoice; never guess the number',            false, 72, 'MEDIUM', 9,  'The total is unreadable or not a valid number.'),
    ('INCOMPLETE_INVOICE',   'SOURCE_DATA', 'Contractor (via AP)',  'Verify required fields and request a complete invoice',         false, 72, 'MEDIUM', 10, 'Required invoice details are missing or unsupported by the source.'),
    ('LATE_ARRIVAL',         'FRESHNESS',   'Finance reviewer',     'Confirm the late submission is acceptable',                      false, 72, 'LOW',    10, 'The bill arrived more than 24 hours after its own date.'),
    ('DUPLICATE_INVOICE',    'UNIQUENESS',  'Automatic',            'Recorded; never paid twice; no action needed',                   false, NULL, 'LOW',  11, 'The same contractor and invoice number were already accepted.')
  AS v(rule_code, issue_type, owner_team, next_action, auto_retry, sla_hours, severity, routing_rank, business_meaning)
) s
ON t.rule_code = s.rule_code
WHEN NOT MATCHED THEN INSERT *;

-- COMMAND ----------

-- One row per open exception, routed to exactly one owner, with a transparent priority score.
-- Rules missing from the catalogue are shown as UNROUTED rather than dropped (no silent loss).
CREATE OR REPLACE VIEW krishna_bhandari.monitoring.exception_worklist AS
WITH open_items AS (
  SELECT v.source_id, v.payload_hash, v.batch_id, v.invoice_id, v.contractor, v.work_order_id,
         v.arrival_time, v.disposition, v.final_rule_codes,
         q.excess_amount, q.review_status, r.robust_z
  FROM krishna_bhandari.silver.validated_invoices v
  LEFT JOIN krishna_bhandari.silver.quarantine_records q USING (source_id, payload_hash)
  LEFT JOIN krishna_bhandari.monitoring.invoice_risk_scores r USING (source_id, payload_hash)
  WHERE v.disposition IN ('HELD', 'RETRY_PENDING')
), exploded AS (
  SELECT o.*, explode_outer(o.final_rule_codes) AS rule_code
  FROM open_items o
), per_rule AS (
  SELECT e.*,
         coalesce(c.issue_type, 'UNROUTED') AS issue_type,
         coalesce(c.owner_team, 'UNROUTED: add to rule_catalog') AS owner_team,
         c.next_action, c.auto_retry, c.sla_hours, coalesce(c.severity, 'HIGH') AS severity,
         c.business_meaning, coalesce(c.routing_rank, 0) AS routing_rank
  FROM exploded e
  LEFT JOIN krishna_bhandari.monitoring.rule_catalog c ON c.rule_code = e.rule_code
  QUALIFY row_number() OVER (PARTITION BY e.source_id, e.payload_hash ORDER BY coalesce(c.routing_rank, 0), e.rule_code) = 1
), scored AS (
  SELECT *,
         timestampadd(HOUR, sla_hours, arrival_time) AS due_by,
         CASE severity WHEN 'HIGH' THEN 1.0 WHEN 'MEDIUM' THEN 0.6 ELSE 0.3 END AS severity_weight
  FROM per_rule
)
SELECT source_id, invoice_id, contractor, work_order_id, batch_id, disposition,
       rule_code AS primary_rule, final_rule_codes AS all_failed_rules,
       issue_type, owner_team, next_action, auto_retry, business_meaning,
       due_by, coalesce(current_timestamp() > due_by, false) AS past_due,
       excess_amount, robust_z, review_status,
       -- priority = 40 x severity + 30 x unusualness + 20 x money at stake + 10 x past due (every input shown above)
       round(40 * severity_weight
             + 30 * least(abs(coalesce(robust_z, 0)) / 10, 1)
             + 20 * least(coalesce(excess_amount, 0) / 50000, 1)
             + 10 * IF(coalesce(current_timestamp() > due_by, false), 1, 0), 1) AS priority_score,
       payload_hash
FROM scored;

-- COMMAND ----------

-- One row per receipt, even when there are several repairs or a recovered timeout and a hold.
-- The initial issue count is reconstructed from evidence, not a count of failed pipeline runs.
CREATE OR REPLACE VIEW krishna_bhandari.monitoring.repair_summary AS
WITH fixes AS (
  SELECT source_id, payload_hash, count_if(kind = 'CORRECTION') AS changed_fields,
         bool_or(kind = 'RECOVERY') AS recovered
  FROM krishna_bhandari.monitoring.receipt_repairs GROUP BY source_id, payload_hash
), receipts AS (
  SELECT o.batch_id, o.outcome, coalesce(f.changed_fields, 0) AS changed_fields,
         coalesce(f.recovered, false) AS recovered
  FROM krishna_bhandari.monitoring.invoice_operations o
  LEFT JOIN fixes f USING (source_id, payload_hash)
)
SELECT batch_id, count(*) AS received,
       count_if(changed_fields > 0 OR recovered OR outcome <> 'PUBLISHED') AS affected,
       count_if(outcome = 'PUBLISHED' AND (changed_fields > 0 OR recovered)) AS fixed_published,
       count_if(outcome = 'PUBLISHED' AND changed_fields = 0 AND NOT recovered) AS unchanged_published,
       sum(changed_fields) AS corrected_fields, count_if(recovered) AS recovered,
       count_if(outcome <> 'PUBLISHED') AS outside_gold,
       count_if(outcome = 'DUPLICATE') AS duplicate_skips,
       count_if(outcome IN ('HELD','RETRY_PENDING','UNACCOUNTED')) AS remaining
FROM receipts GROUP BY batch_id;

-- COMMAND ----------

-- Verify the actual Gold and quarantine destinations, not only the intended disposition.
CREATE OR REPLACE VIEW krishna_bhandari.gold.batch_certification AS
WITH receipts AS (
  SELECT batch_id, nullif(outcome,'UNACCOUNTED') AS disposition
  FROM krishna_bhandari.monitoring.invoice_operations
)
SELECT batch_id,
       count(*)                                   AS received,
       count_if(disposition = 'PUBLISHED')        AS published,
       count_if(disposition = 'HELD')             AS held,
       count_if(disposition = 'DUPLICATE')        AS duplicate,
       count_if(disposition = 'RETRY_PENDING')    AS retry_pending,
       count_if(disposition IS NULL)              AS unaccounted,
       round(100 * count_if(disposition = 'PUBLISHED') / count(*), 2) AS straight_through_pct,
       count_if(disposition IS NULL) = 0 AND count_if(disposition = 'RETRY_PENDING') = 0 AS certified,
       CASE WHEN count_if(disposition IS NULL) > 0 THEN 'NOT CERTIFIED: receipts unaccounted, trace from Bronze'
            WHEN count_if(disposition = 'RETRY_PENDING') > 0 THEN 'NOT CERTIFIED: technical retries pending'
            ELSE 'CERTIFIED: every receipt published, held or recorded as duplicate' END AS verdict,
       current_timestamp()                        AS evaluated_at
FROM receipts
GROUP BY batch_id;

-- COMMAND ----------

-- Batch verdicts (expected after fault: history 200/200, clean 100/100, fault 300 = 290 + 8 + 2, all certified).
SELECT * FROM krishna_bhandari.gold.batch_certification
ORDER BY CASE batch_id WHEN 'history' THEN 1 WHEN 'clean' THEN 2 ELSE 3 END;

-- COMMAND ----------

-- Workload by owner (expected after fault: Contractor 2, Work-order feed team 2, Finance reviewer 4).
SELECT owner_team, issue_type, count(*) AS open_items, sum(coalesce(excess_amount, 0)) AS excess_under_review,
       count_if(past_due) AS past_due
FROM krishna_bhandari.monitoring.exception_worklist
GROUP BY owner_team, issue_type
ORDER BY open_items DESC;

-- COMMAND ----------

-- The reviewer's queue, highest priority first (expected top: INV-501, excess 80,000, z ~ 109).
SELECT priority_score, invoice_id, contractor, primary_rule, all_failed_rules, owner_team, next_action,
       due_by, past_due, excess_amount, robust_z, business_meaning
FROM krishna_bhandari.monitoring.exception_worklist
ORDER BY priority_score DESC, due_by;
