---
name: hackathon-submission
description: Build CivicGuard AI notebook 09_test_evidence.sql and the submission pack - acceptance tests against the answer key (600 dispositions, rule codes, extraction accuracy, anomaly precision/recall on 392 labelled cases), checkpoint table, replay and retry proofs, README run order, architecture view, deck outline, demo script and the export-before-3:30-PM checklist. Use when writing tests/evidence, README or docs, planning the demo or deck, or when the deadline approaches.
---

# Test evidence (09) and submission

Required: runnable notebooks, the five `dataset/` files, README (setup, dependencies, run order), architecture diagram, test evidence, short demo video, concise deck (problem, approach, architecture, results, limitations). Export **before 3:30 PM IST on 19 Dec 2026**; target 3:00 PM. The dataset is fixed and shipped as files: no generator.

## Run order (README must state it)

1. `00_setup.sql` once (four schemas); create the `bronze.landing` volume in Catalog Explorer.
2. Upload the initial pair to `bronze.landing`; run 02 to 06 for `history`, then `clean`. Trace `INV-431` (DOC-031) to Gold.
3. Upload the fault pair; run 02 to 06 for `fault` with `v_simulate_failure = 'DOC-042'` in 03, then rerun 03 to 06 with it reset (retry proof).
4. Run 07 and 08; inspect `INV-501` (DOC-041) and record a simulated action.
5. Replay `fault` (02 to 07 unchanged files), then create the `monitoring.test_only` volume, upload `expected_results.csv` there and run 09.

## Checkpoints (09 shows measured values; capture after each step)

| Checkpoint | Receipts | In Gold | Held | Duplicates | Excess under review |
|---|---:|---:|---:|---:|---:|
| History | 200 | 200 | 0 | 0 | ₹0 |
| Clean | 300 | 300 | 0 | 0 | ₹0 |
| Fault | 600 | 590 | 8 | 2 | ₹80,000 |
| Replay fault | 600 | 590 | 8 | 2 | ₹80,000 |

Store snapshots in `monitoring.data_quality_logs` (rule `CHECKPOINT`) or saved query results so the submission shows measured, not planned, numbers.

## Tests in 09 (the only notebook that reads `test_answer_key`)

| Test | Pass condition |
|---|---|
| Disposition per receipt | actual = expected for all 600; list any mismatch by `source_id` |
| Rule codes | `array_sort(final_rule_codes) = array_sort(expected)` for the 10 exceptions; empty for the rest |
| Duplicates | DOC-049 → DOC-039, DOC-050 → DOC-040 |
| Extraction accuracy | `invoice_id` and `total_text` vs answer key over 600 receipts; report field-level accuracy |
| Anomaly evaluation | TP/FP/FN/TN, precision, recall on the **392** labelled cases; report unscored ones |
| Reconciliation | 600 = 590 + 8 + 2 + 0; `unaccounted = 0`, `retry_pending = 0` |
| Exposure | INR 80,000, counted once (not 1,60,000) |
| Work orders | 600 received = 599 conforming + 1 schema exception (WO-108) |
| Replay safety | replay adds a run row and **0** raw receipts, Gold rows, exceptions, AI calls |
| Retry | DOC-042: attempt 1 `FAILED` → `RETRY_PENDING`; attempt 2 `OK` → HELD `AMOUNT_ANOMALY`; nothing else re-extracted |
| Audit | simulated action has actor, time, run ID, `dry_run = true`; no data changed |

Save results to `docs/test-evidence-2026-12-19.md` (tables or screenshots).

## Traceability walkthrough

DOC-041 → `bronze.raw_documents` (payload hash, first_run_id) → `silver.extracted_invoices` (`INR 90,000` verbatim) → `silver.validated_invoices` (OVER_LIMIT, ORD-101) → `monitoring.invoice_risk_scores` (z 109.27) → `silver.quarantine_records` (excess 80,000) → `monitoring.ai_incident_summary` → `monitoring.approval_history`. Plus DOC-031 → `gold.trusted_invoices` linking DOC-031 and ORD-031 with their payload hashes.

## Deck (6 to 8 slides)

Problem (two ABC Electricals bills) → solution + INV-501 → architecture → engineering (medallion, rules, idempotency, reconciliation) → anomaly method + 392-case evaluation (INV-502 shows what the limit check misses) → AI explanation + decision boundary → dashboard + measured results → limitations (synthetic data, 2 positive cases, one work type, simulated actions) and next steps.

## Demo video (3 to 5 minutes)

INV-431 in Gold → load fault files → dashboard changes → DOC-041 evidence, z-score, AI summary → simulated hold in audit → replay: nothing changes → reconciliation 0 unaccounted → wrap-up.

## Export checklist

- [ ] Export notebooks (source) into `notebooks/`, dashboard JSON into `dashboards/`
- [ ] Evidence and screenshots into `docs/`
- [ ] Record the demo while access still works
- [ ] README updated with measured results; no secrets in git; commit and push
