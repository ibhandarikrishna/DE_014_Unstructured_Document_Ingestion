---
name: ops-dashboard-and-review
description: Build CivicGuard AI notebook 08_operations.sql and the Databricks SQL dashboard - pipeline health, run status/duration, incoming counts, quality pass rate, missing dependencies, duplicates, late arrivals, high-risk invoices, unaccounted receipts and excess under review (counted once per matched invoice) - plus a parameterised SQL notebook to inspect one receipt and append a SIMULATED hold/reprocess action to monitoring.approval_history. Use for dashboard queries, KPIs, the reviewer workflow or audit history.
---

# Operations dashboard and simulated review (notebook 08)

Read only from Gold, Silver and monitoring tables, never call AI functions from dashboard queries. Put the per-run KPIs in the view `gold.business_metrics` (received, published, held, duplicate, retry_pending, unaccounted, quality %, excess under review) so the dashboard and 09 read the same numbers.

## Dashboard (Databricks AI/BI dashboard on the `krishna_bhandari` warehouse)

| KPI / widget | Query basis |
|---|---|
| Latest run status + duration per stage | `pipeline_runs`, latest `run_id` per stage, `ended_at - started_at`; FAILED in red |
| Incoming counts by feed/batch, new vs replayed | `pipeline_runs.rows_in / rows_new / rows_replayed` |
| Quality pass rate | `published / received` from the reconciliation query |
| Missing dependencies | count of `WORK_ORDER_NOT_FOUND` + `SCHEMA_DRIFT` |
| Duplicates | `disposition = 'DUPLICATE'` |
| Late arrivals | `array_contains(final_rule_codes, 'LATE_ARRIVAL')` |
| High-risk invoices | `invoice_risk_scores.is_anomaly` or `OVER_LIMIT` (distinct receipts) |
| NOT_SCORED count | `score_status = 'NOT_SCORED'`, shown, not hidden |
| **Unaccounted receipts** | reconciliation `unaccounted` (target 0) |
| **Excess under review (INR)** | below |
| Failed rules by code | `data_quality_logs` |
| Exception table | quarantine ⋈ risk ⋈ ai_incident_summary ⋈ latest approval |

Exposure: **once per unique matched invoice**, never by summing failed-rule rows:

```sql
SELECT sum(excess) AS excess_under_review_inr
FROM (SELECT DISTINCT dup_key, greatest(invoice_amount - approved_amount, 0) AS excess
      FROM krishna_bhandari.silver.validated_invoices
      WHERE disposition = 'HELD' AND is_matched AND invoice_amount IS NOT NULL);
-- expected after fault (and after replay): 80000
```

Label it "excess under review", not fraud or savings. Format INR with thousands separators. Put the source table name in each widget description.

Anomaly evaluation (precision, recall, confusion matrix) is shown only from `monitoring.anomaly_evaluation`, created empty by 08 and filled with aggregate counts by 09 (idempotent `MERGE`). No dashboard query may read `test_answer_key`.

## Review interface: parameterised SQL notebook

Use a named parameter (`:source_id`, default `DOC-041`); Databricks SQL notebooks render it as a widget. Cells, in order:

1. **Raw invoice**: `bronze.raw_documents` (text, event/arrival time, first_run_id).
2. **Raw work order**: `bronze.raw_work_orders` for the linked order (where available).
3. **Extraction evidence**: `silver.extracted_invoices` (verbatim total, `total_in_document`, attempts).
4. **Rules and disposition**: `silver.validated_invoices` (`final_rule_codes`, `disposition`, `duplicate_of`).
5. **Score**: `monitoring.invoice_risk_scores` (median, MAD, robust z, explanation).
6. **AI explanation**: `monitoring.ai_incident_summary` (response, model, prompt version, evidence JSON, status).
7. **Audit history**: `monitoring.approval_history` for this receipt.
8. **Simulated action**:

```sql
CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.approval_history (
  action_id STRING, actor STRING, action_at TIMESTAMP, run_id STRING, source_id STRING,
  action STRING,              -- SIMULATE_HOLD / SIMULATE_REPROCESS_REQUEST
  reason STRING, projected_affected_rows BIGINT,
  dry_run BOOLEAN);           -- always true: nothing is executed

INSERT INTO krishna_bhandari.monitoring.approval_history
SELECT uuid(), current_user(), current_timestamp(), v.run_id, :source_id,
       :action, :reason,
       1,                     -- projected: this one receipt would be re-held / re-queued
       true
FROM krishna_bhandari.silver.validated_invoices v
WHERE v.source_id = :source_id AND :action IN ('SIMULATE_HOLD', 'SIMULATE_REPROCESS_REQUEST');
```

Then show that only this audit row was added (counts of Bronze, Gold and quarantine unchanged). Append-only. **Never** change source data, publish a held invoice or initiate payment from this notebook. Use parameter markers only; never build SQL by string concatenation.

## Demo checklist

- [ ] After clean: 300 received, 300 published, 0 held, 0 unaccounted, INR 0 excess, 100% quality.
- [ ] After fault: 600 received, 590 published, 8 held, 2 duplicates, 2 amount anomalies, 0 unaccounted, INR 80,000, 98.33% quality.
- [ ] Open DOC-041 in the notebook: raw texts, verbatim total, rules, z = 109.27, AI explanation, record SIMULATE_HOLD.
- [ ] Replay fault: KPIs unchanged; one new run row; approval history unchanged except your action.
