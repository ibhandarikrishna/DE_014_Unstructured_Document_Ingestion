---
name: hackathon-submission
description: Build CivicGuard AI notebook 09_test_evidence.sql and the submission pack - acceptance tests against the answer key (dispositions, rule codes, extraction accuracy, anomaly precision/recall), checkpoint table, replay and retry proofs, README run order, architecture view, deck outline, demo script and the export-before-3:30-PM checklist. Use when writing tests/evidence, README or docs, planning the demo or deck, or when the deadline approaches.
---

# Test evidence (09) and submission

Required: runnable notebooks + generator, README (setup, dependencies, run order), architecture diagram, test evidence, short demo video, concise deck (problem, approach, results, limitations). Export **before 3:30 PM IST on 19 Dec 2026**; aim for 3:00 PM.

## Run order (README must state it)

1. `00_setup.sql` and `01_generate_dataset.sql` once.
2. `02`–`06` with `batch_id = history`, then `clean`. Trace one valid invoice to Gold.
3. `02`–`06` with `batch_id = fault`, then `07` and `08`; inspect DOC-041, record a simulated action.
4. Replay `fault` (`02`–`07`), then run `09`.
5. Retry demo: simulate one transient extraction failure (`v_simulate_failure`), rerun, confirm only that receipt is redone.

## Checkpoint table (09 must produce the actual numbers)

| Checkpoint | Receipts | In Gold | Held | Duplicates | Excess under review |
|---|---:|---:|---:|---:|---:|
| History | 30 | 30 | 0 | 0 | ₹0 |
| Clean | 40 | 40 | 0 | 0 | ₹0 |
| Fault | 50 | 40 | 8 | 2 | ₹80,000 |
| Replay fault | 50 | 40 | 8 | 2 | ₹80,000 |

Capture after each step into a `monitoring.checkpoints` table (or saved query results) so the submission shows measured, not planned, values.

## Tests in 09 (only notebook allowed to read `test_answer_key`)

| Test | Pass condition |
|---|---|
| Disposition per receipt | actual = expected for all 50 (list mismatches) |
| Rule codes | `array_sort(final_rule_codes) = array_sort(expected rule_codes)` |
| Extraction accuracy | invoice_id and total_text vs answer key: report field-level accuracy |
| Anomaly evaluation | TP/FP/FN/TN, precision, recall on 12 labelled receipts (see `invoice-anomaly-scoring`) |
| Reconciliation | `unaccounted = 0`, `retry_pending = 0` |
| Replay safety | replay adds a run row and **0** raw receipts, Gold rows, exceptions, AI calls |
| Retry | simulated failure → `RETRY_PENDING` → attempt 2 `OK`, nothing else re-extracted |
| Work orders | 50 received = 49 conforming + 1 schema exception |
| Audit | simulated action present with actor, time, run ID; no data changed |

Save every result (markdown tables or screenshots) to `docs/test-evidence-2026-12-19.md`.

## Traceability walkthrough

DOC-041 → `bronze.raw_documents` (payload hash, first_run_id) → `silver.extracted_invoices` (`INR 90,000` verbatim) → `silver.validated_invoices` (OVER_LIMIT, matched ORD-101) → `monitoring.invoice_risk_scores` (z 109.27) → `silver.quarantine_records` (excess 80,000) → `monitoring.ai_incident_summary` → `monitoring.approval_history`. Plus one valid invoice to `gold.trusted_invoices` with both Bronze source IDs.

## Deck (6 to 8 slides)

Problem → solution + INV-501 → architecture → engineering (medallion, rules, idempotency, reconciliation) → anomaly method + evaluation → AI explanation + decision boundary → dashboard + measured results → limitations (12-case evaluation, one work type, synthetic data, simulated actions) and next steps.

## Demo video (3 to 5 minutes)

Problem (20 s) → clean run + Gold + dashboard → fault batch → dashboard changes → DOC-041 evidence, z-score, AI summary → simulated hold in audit → replay: nothing changes → reconciliation = 0 unaccounted → wrap-up.

## Export checklist

- [ ] Export notebooks (source format) into `notebooks/`, dashboard JSON into `dashboards/`
- [ ] Evidence and screenshots into `docs/`
- [ ] Record the demo while access still works
- [ ] README updated with measured results; no secrets in git; commit and push
