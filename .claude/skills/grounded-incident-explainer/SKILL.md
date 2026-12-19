---
name: grounded-incident-explainer
description: Build CivicGuard AI notebook 07_ai_investigation.sql - evidence-grounded incident summaries and one next action per HELD invoice using ai_query with system.ai.claude-haiku-5-5, storing model, prompt version, evidence JSON/hash and response, reusing answers while evidence is unchanged, and showing SQL evidence (never a fabricated summary) when AI is unavailable. Use for ai_query prompts, monitoring.ai_incident_summary, responsible-AI guardrails or the AI decision boundary.
---

# Grounded AI investigation (notebook 07)

The AI only **narrates facts SQL already computed** and suggests one next action. It cannot approve payments, change amounts or override rules.

## 1. Verify the model once

```sql
SELECT ai_query('system.ai.claude-haiku-5-5', 'Reply with the single word OK.', failOnError => false) AS r;
```

## 2. Evidence payload (SQL only, no AI)

```sql
DECLARE OR REPLACE VARIABLE v_prompt_version STRING DEFAULT 'incident-v1';

CREATE OR REPLACE TEMP VIEW incident_evidence AS
SELECT q.source_id, q.payload_hash, q.batch_id, ev,
       sha2(to_json(ev), 256) AS evidence_hash, to_json(ev) AS evidence_json
FROM (
  SELECT q.*, named_struct(
      'receipt', q.source_id, 'invoice_id', q.invoice_id, 'contractor', q.contractor,
      'work_order_id', q.work_order_id, 'failed_rules', q.final_rule_codes,
      'total_as_written', q.total_text, 'invoice_amount_inr', q.invoice_amount,
      'approved_amount_inr', q.approved_amount, 'excess_under_review_inr', q.excess_amount,
      'robust_z', s.robust_z, 'baseline_median_inr', s.baseline_median, 'baseline_mad_inr', s.baseline_mad,
      'score_status', s.score_status,
      'event_time', string(v.event_time), 'arrival_time', string(v.arrival_time),
      'work_order_schema_issue', w.unexpected_keys,
      'run_id', q.run_id) AS ev
  FROM krishna_bhandari.silver.quarantine_records q
  JOIN krishna_bhandari.silver.validated_invoices v USING (source_id, payload_hash)
  LEFT JOIN krishna_bhandari.monitoring.invoice_risk_scores s USING (source_id, payload_hash)
  LEFT JOIN krishna_bhandari.silver.work_orders w ON w.work_order_id = q.work_order_id
) q;
```

Only `HELD` receipts get explanations (about 8 calls total). Duplicates and published rows don't need AI.

## 3. Generate, reusing unchanged evidence

```sql
CREATE TABLE IF NOT EXISTS krishna_bhandari.monitoring.ai_incident_summary (
  source_id STRING, payload_hash STRING, batch_id STRING, evidence_hash STRING, evidence_json STRING,
  model STRING, prompt_version STRING, response STRING, recommended_action STRING,
  ai_status STRING,                    -- OK / AI_UNAVAILABLE / CHECK_FAILED
  ai_error STRING, run_id STRING, generated_at TIMESTAMP);

INSERT INTO krishna_bhandari.monitoring.ai_incident_summary
SELECT source_id, payload_hash, batch_id, evidence_hash, evidence_json,
       'system.ai.claude-haiku-5-5', v_prompt_version, r.result,
       regexp_extract(r.result, 'Next action:\\s*([A-Z_]+)', 1),
       CASE WHEN r.errorMessage IS NOT NULL THEN 'AI_UNAVAILABLE' ELSE 'OK' END,
       r.errorMessage, v_run_id, current_timestamp()
FROM (
  SELECT e.*, ai_query('system.ai.claude-haiku-5-5', concat(
'You assist a municipal finance reviewer. Use ONLY the JSON evidence. Write exactly:
Issue: <one sentence naming the failed rules with the exact figures from the evidence>
Impact: <one sentence; describe money as "excess under review", never fraud or savings>
Next action: <one of REQUEST_APPROVED_AMENDMENT, REQUEST_CORRECTED_INVOICE, REQUEST_MISSING_WORK_ORDER, CONFIRM_WORK_ORDER_SCHEMA, CONFIRM_CONTRACTOR, REVIEW_LATE_SUBMISSION, ESCALATE_TO_SUPERVISOR> - <short reason>
If the evidence is insufficient, write "Insufficient evidence". Do not invent numbers. You cannot approve or change anything. Max 80 words.
EVIDENCE: ', e.evidence_json), failOnError => false) AS r
  FROM incident_evidence e
  LEFT ANTI JOIN krishna_bhandari.monitoring.ai_incident_summary a
    ON a.source_id = e.source_id AND a.evidence_hash = e.evidence_hash
   AND a.prompt_version = v_prompt_version AND a.ai_status = 'OK'
);
```

- Anti-join = reuse while evidence is unchanged: a replay makes **zero** AI calls; failed calls are retried next run.
- Expected for INV-501: OVER_LIMIT + AMOUNT_ANOMALY, INR 90,000 vs 10,000, INR 80,000 excess under review, robust z 109.27, next action `REQUEST_APPROVED_AMENDMENT`.

## 4. Groundedness check (SQL)

Mark `ai_status = 'CHECK_FAILED'` (MERGE/UPDATE on this monitoring table) when the response lacks any failed rule code's figure, for example when `excess_under_review_inr > 0` but its digits are missing from the response:

```sql
excess_amount > 0 AND NOT contains(regexp_replace(response, '[^0-9]', ''), string(cast(excess_amount AS BIGINT)))
```

Also fail if `recommended_action` is NULL (not in the allowed list).

## 5. When AI is unavailable

Show `AI_UNAVAILABLE` + `ai_error` + the SQL evidence (rules, amounts, z-score). **Never** display a placeholder that looks like an AI summary. Log the stage with `error_category = 'TECHNICAL'`.

Talking point: *SQL detects, statistics scores, AI explains with the evidence stored next to it, a human decides.*
