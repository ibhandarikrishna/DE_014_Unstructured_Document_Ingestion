-- Databricks notebook source
-- Set source_id (for example DOC-041). Inspect the evidence before running the simulation cell.
SELECT d.source_id, d.payload_hash, d.document_text, d.event_time, d.arrival_time, d.first_run_id,
       d.source_file, w.raw_json, w.source_id AS order_source_id, w.payload_hash AS order_payload_hash
FROM krishna_bhandari.bronze.raw_documents d
LEFT JOIN krishna_bhandari.silver.validated_invoices v USING (source_id, payload_hash)
LEFT JOIN krishna_bhandari.bronze.raw_work_orders w
  ON w.source_id = v.work_order_source_id AND w.payload_hash = v.work_order_payload_hash
WHERE d.source_id = :source_id;

-- COMMAND ----------

SELECT e.attempt, e.extraction_status, e.invoice_id, e.work_order_id, e.total_text, e.total_in_document,
       e.error_message, e.evidence_json, e.run_id
FROM krishna_bhandari.bronze.raw_documents d JOIN krishna_bhandari.silver.extracted_invoices e USING (payload_hash)
WHERE d.source_id = :source_id ORDER BY e.extracted_at;

-- COMMAND ----------

SELECT v.source_id, v.invoice_id, v.disposition, v.final_rule_codes, v.duplicate_of,
       v.invoice_amount, v.approved_amount, q.excess_amount, s.score_explanation, s.score_status,
       i.ai_status, i.explanation, i.ai_error, i.model, i.prompt_version, i.evidence_json,
       q.recommended_action AS sql_next_action, i.last_simulation, i.simulated_at
FROM krishna_bhandari.silver.validated_invoices v
LEFT JOIN krishna_bhandari.monitoring.invoice_risk_scores s USING (source_id, payload_hash)
LEFT JOIN krishna_bhandari.silver.quarantine_records q USING (source_id, payload_hash)
LEFT JOIN krishna_bhandari.monitoring.incident_review i USING (source_id, payload_hash)
WHERE v.source_id = :source_id;

-- COMMAND ----------

-- action = INSPECT (no write), SIMULATE_HOLD or SIMULATE_REPROCESS_REQUEST.
-- Enter a reason and repeat the source ID in confirm_source_id to simulate one held receipt.
BEGIN
  DECLARE v_source STRING DEFAULT trim(:source_id);
  DECLARE v_action STRING DEFAULT upper(trim(:action));
  DECLARE v_reason STRING DEFAULT trim(:reason);
  DECLARE v_confirm STRING DEFAULT trim(:confirm_source_id);
  IF v_action IS NULL OR v_action NOT IN ('INSPECT','SIMULATE_HOLD','SIMULATE_REPROCESS_REQUEST') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Select INSPECT or a permitted simulation';
  END IF;
  IF v_action <> 'INSPECT' THEN
    IF v_confirm IS NULL OR v_source IS NULL OR v_confirm <> v_source OR nullif(v_reason, '') IS NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'A reason and matching receipt confirmation are required';
    END IF;
    CREATE OR REPLACE TEMP TABLE review_target (source_id STRING, payload_hash STRING, run_id STRING);
    INSERT INTO review_target
    SELECT q.source_id, q.payload_hash, q.run_id
    FROM krishna_bhandari.silver.quarantine_records q
    JOIN krishna_bhandari.silver.validated_invoices v USING (source_id, payload_hash)
    WHERE q.source_id = v_source AND v.disposition = 'HELD' AND q.review_status = 'OPEN';
    IF (SELECT count(*) FROM review_target) <> 1 THEN
      SIGNAL SQLSTATE '45001' SET MESSAGE_TEXT = 'Simulation requires exactly one open held receipt';
    END IF;
    -- Repeating the same confirmed request must not duplicate the audit event.
    MERGE INTO krishna_bhandari.monitoring.approval_history t
    USING (
      SELECT sha2(to_json(array(current_user(), run_id, source_id, payload_hash, v_action, v_reason)), 256) AS action_id,
             current_user() AS actor, current_timestamp() AS action_at, run_id, source_id, payload_hash,
             v_action AS action, v_reason AS reason, 1L AS projected_affected_rows, true AS dry_run
      FROM review_target
    ) s ON t.action_id = s.action_id
    WHEN NOT MATCHED THEN INSERT *;
  END IF;
  -- Keep the actor in the private audit log, not in the result shown during the demo.
  SELECT action_id, IF(actor IS NULL, 'Not recorded', 'Identity withheld') AS reviewer,
         action_at, source_id, action, reason, projected_affected_rows, dry_run, run_id
  FROM krishna_bhandari.monitoring.approval_history WHERE source_id = v_source ORDER BY action_at DESC;
END;
