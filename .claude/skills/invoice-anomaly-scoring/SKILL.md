---
name: invoice-anomaly-scoring
description: Build CivicGuard AI notebook 05_anomaly_detection.sql - freeze a historical baseline (median, MAD) from the 200 validated history invoices, score new invoices with robust_z = 0.6745 * (amount - median) / MAD, flag abs(z) > 3.5 as AMOUNT_ANOMALY, record NOT_SCORED with a reason, and evaluate precision/recall on the 392 labelled cases (100 clean, 290 normal fault, 2 anomalies). Use for monitoring.anomaly_baseline, monitoring.invoice_risk_scores, thresholds, score explanations or evaluation.
---

# Anomaly detection (notebook 05)

Transparent statistics in SQL, no black-box model. The score must be explainable from three numbers: amount, baseline median, baseline MAD.

## Method (from PLAN.md section 6)

```text
MAD      = median(abs(historical_amount - historical_median))
robust_z = 0.6745 * (invoice_amount - historical_median) / MAD
flag AMOUNT_ANOMALY when abs(robust_z) > 3.5      (Iglewicz-Hoaglin modified z-score cut-off)
```

History = 200 valid invoices between 8,000 and 10,000 → median **9,000**, MAD **500**.

| Amount | Approved | robust_z | Result |
|---:|---:|---:|---|
| 10,000 | 10,000 | 1.35 | publish if other rules pass |
| 15,000 | 20,000 | 8.09 | statistical review only (`AMOUNT_ANOMALY`) |
| 90,000 | 10,000 | 109.27 | `OVER_LIMIT` + `AMOUNT_ANOMALY`, exposure counted once |

## 1. Freeze the baseline (only when `:batch_id = 'history'`)

```sql
CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.anomaly_baseline AS   -- IF NOT EXISTS = frozen
WITH h AS (
  SELECT invoice_amount AS a FROM krishna_bhandari.silver.validated_invoices
  WHERE batch_id = 'history' AND size(rule_codes) = 0 AND invoice_amount IS NOT NULL
), m AS (SELECT median(a) AS med, count(*) AS n FROM h)
SELECT 'streetlight_maintenance_v1' AS baseline_id, 'Electricity' AS department,
       m.n, m.med AS baseline_median,
       (SELECT median(abs(h.a - m.med)) FROM h) AS baseline_mad,
       'history' AS built_from_batch, current_timestamp() AS frozen_at
FROM m;
```

Show it in the notebook output: n = 200, median 9000, MAD 500. Never rebuild it from clean/fault data (that would let anomalies shift the baseline). History receipts get `score_status = 'BASELINE'`, not a score.

## 2. Score clean / fault receipts

```sql
CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.invoice_risk_scores (
  source_id STRING, payload_hash STRING, batch_id STRING, invoice_id STRING, invoice_amount DECIMAL(18,2),
  baseline_id STRING, baseline_median DECIMAL(18,2), baseline_mad DECIMAL(18,2), baseline_n BIGINT,
  robust_z DOUBLE, score_status STRING,          -- SCORED / NOT_SCORED / BASELINE
  not_scored_reason STRING,                      -- NO_BASELINE / BASELINE_TOO_SMALL / MAD_ZERO / INVALID_AMOUNT
  is_anomaly BOOLEAN, score_explanation STRING, run_id STRING, scored_at TIMESTAMP);
```

```sql
MERGE INTO krishna_bhandari.monitoring.invoice_risk_scores t
USING (
  SELECT v.source_id, v.payload_hash, v.batch_id, v.invoice_id, v.invoice_amount,
         b.baseline_id, b.baseline_median, b.baseline_mad, b.n AS baseline_n,
         CASE WHEN b.baseline_id IS NULL OR b.n < 5 OR b.baseline_mad = 0 OR v.invoice_amount IS NULL THEN NULL
              ELSE round(0.6745 * (v.invoice_amount - b.baseline_median) / b.baseline_mad, 2) END AS robust_z,
         CASE WHEN b.baseline_id IS NULL THEN 'NO_BASELINE' WHEN b.n < 5 THEN 'BASELINE_TOO_SMALL'
              WHEN b.baseline_mad = 0 THEN 'MAD_ZERO' WHEN v.invoice_amount IS NULL THEN 'INVALID_AMOUNT' END AS not_scored_reason
  FROM krishna_bhandari.silver.validated_invoices v
  LEFT JOIN krishna_bhandari.monitoring.anomaly_baseline b ON b.department = 'Electricity'
  WHERE v.batch_id = :batch_id AND v.batch_id <> 'history'
) s
ON t.source_id = s.source_id AND t.payload_hash = s.payload_hash
WHEN NOT MATCHED THEN INSERT (source_id, payload_hash, batch_id, invoice_id, invoice_amount, baseline_id,
  baseline_median, baseline_mad, baseline_n, robust_z, score_status, not_scored_reason, is_anomaly,
  score_explanation, run_id, scored_at)
VALUES (s.source_id, s.payload_hash, s.batch_id, s.invoice_id, s.invoice_amount, s.baseline_id,
  s.baseline_median, s.baseline_mad, s.baseline_n, s.robust_z,
  CASE WHEN s.robust_z IS NULL THEN 'NOT_SCORED' ELSE 'SCORED' END, s.not_scored_reason,
  abs(s.robust_z) > 3.5,                                                      -- NULL when not scored
  CASE WHEN s.robust_z IS NOT NULL THEN format_string(
    'robust z = 0.6745 x (%s - %s) / %s = %.2f; threshold 3.5', s.invoice_amount, s.baseline_median, s.baseline_mad, s.robust_z) END,
  v_run_id, current_timestamp());
```

(Insert history receipts separately with `score_status = 'BASELINE'` so every receipt has a row.) `NOT_SCORED` is **not** "normal": deterministic rules still run, and the dashboard shows the count.

## 3. Evaluation (in 09, the only notebook that reads the answer key)

Evaluate **only** the 392 labelled cases (`anomaly_label IS NOT NULL`): 100 clean, 290 normal fault invoices and the 2 amount anomalies (DOC-041, DOC-042). Never history or the 8 non-amount exceptions. Report unscored labelled cases separately:

```sql
WITH p AS (
  SELECT k.source_id, k.anomaly_label AS actual, coalesce(s.is_anomaly, false) AS predicted
  FROM krishna_bhandari.monitoring.test_answer_key k
  JOIN krishna_bhandari.monitoring.invoice_risk_scores s USING (source_id)
  WHERE k.anomaly_label IS NOT NULL
), c AS (
  SELECT count_if(predicted AND actual) tp, count_if(predicted AND NOT actual) fp,
         count_if(NOT predicted AND actual) fn, count_if(NOT predicted AND NOT actual) tn FROM p)
SELECT *, round(tp / nullif(tp + fp, 0), 2) AS precision, round(tp / nullif(tp + fn, 0), 2) AS recall FROM c;
```

Report actual numbers plus the limitation: only 2 positive cases and one comparable work type, so perfect scores do not prove generalisation. Show the history distribution with INV-501 and INV-502 marked as the explanatory visual.
