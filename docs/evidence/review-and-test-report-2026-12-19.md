# CivicGuard AI (DE-014): code review and live test report

Date: 19 Dec 2026 · Workspace catalog `krishna_bhandari` · Warehouse `f7eff54c4bffb02f`
Method: read-only SQL against the live tables, the Jobs and Lakeview APIs, and a static review of `notebooks/`. The pipeline was **not** re-run for this report; it checks the state left by the last runs.

## Verdict

**The submission is ready.** Every requirement in the brief has working, measurable evidence in the workspace. The live numbers match the existing evidence pack exactly: 600 receipts, 590 in Gold, 8 held, 2 duplicates, 0 unaccounted.

## Live test results

| # | Check | Expected | Live result | Status |
|---|---|---|---|---|
| 1 | Bronze raw invoices / work orders | 600 / 600 | 600 / 600 | PASS |
| 2 | Gold trusted invoices, no duplicate invoice IDs | 590 distinct | 590 rows, 590 distinct | PASS |
| 3 | Quarantine (held) | 8 | 8 | PASS |
| 4 | Dispositions | 590 PUBLISHED / 8 HELD / 2 DUPLICATE | 590 / 8 / 2 | PASS |
| 5 | Batch certification (history, clean, fault) | all certified, 0 unaccounted | 3/3 `CERTIFIED`, unaccounted = 0 | PASS |
| 6 | Injected faults detected | 8 distinct rule codes | OVER_LIMIT, AMOUNT_ANOMALY, MISSING_TOTAL, INVALID_TOTAL, LATE_ARRIVAL, WORK_ORDER_NOT_FOUND, CONTRACTOR_MISMATCH, SCHEMA_DRIFT | PASS |
| 7 | Duplicate batch | DOC-049→DOC-039, DOC-050→DOC-040 | both flagged `DUPLICATE_INVOICE` and kept out of Gold | PASS |
| 8 | Anomaly score explainable | robust z shown | INV-501 z = 109.27, INV-502 z = 8.09 | PASS |
| 9 | Excess value under review | INR 80,000 | INR 80,000 | PASS |
| 10 | AI incident explanations (HELD only) | 8 | 8 rows, 8 distinct receipts | PASS |
| 11 | Failure and retry captured in run log | failed run, then retry | extraction 3 FAILED / 7 SUCCEEDED; publish 1 FAILED / 5 SUCCEEDED; bronze 1 FAILED / 5 SUCCEEDED | PASS |
| 12 | Safe action (approval in test mode) | dry run only | 1 × `SIMULATE_HOLD`, `dry_run = true` | PASS |
| 13 | Source → Gold trace | hash-linked | DOC-001 → INV-401 (INR 8,000); DOC-308 → INV-388 (INR 8,400, repaired from `INR8,400`) via `payload_hash` = `invoice_payload_hash` | PASS |
| 14 | Jobs | latest runs succeed | Setup, Bronze, Silver and Gold: latest runs `SUCCESS` (one earlier setup run hit `INTERNAL_ERROR`, then a rerun succeeded) | PASS |
| 15 | Dashboard | published | `CivicGuard AI - Operations` (`01f1fb78…`) is `ACTIVE` | PASS (visual check not done) |
| 16 | Secrets in repo | none | no tokens found; the answer key is not synced (`databricks.yml`) | PASS |

### Held exception queue (live)

| Receipt | Invoice | Rule | Robust z | Proposed action |
|---|---|---|---|---|
| DOC-041 | INV-501 | OVER_LIMIT, AMOUNT_ANOMALY | 109.27 | Request an approved amendment |
| DOC-042 | INV-502 | AMOUNT_ANOMALY | 8.09 | Check the amount against comparable repairs |
| DOC-043 | INV-503 | MISSING_TOTAL | n/a | Verify the source invoice and request a correction |
| DOC-044 | INV-504 | INVALID_TOTAL | n/a | Verify the source invoice and request a correction |
| DOC-045 | INV-505 | LATE_ARRIVAL | 0.40 | Investigate the delivery delay |
| DOC-046 | INV-506 | WORK_ORDER_NOT_FOUND | -0.67 | Request the missing work order |
| DOC-047 | INV-507 | CONTRACTOR_MISMATCH | 1.21 | Verify the source invoice and request a correction |
| DOC-048 | INV-508 | SCHEMA_DRIFT | -0.20 | Confirm the approval schema with the order owner |

## Requirement coverage

| Brief requirement | Where it is met |
|---|---|
| Two or more formats | Free-text invoices (`ai_extract`) and JSONL work orders, `02_bronze_ingestion.sql` |
| Raw data kept, append-only Bronze | `bronze.raw_documents` and `raw_work_orders` with payload hashes |
| Bronze, Silver and Gold responsibilities | Notebooks 02 → 04 → 06 |
| Metadata-driven rules | `monitoring.rule_catalog` |
| Schema, completeness, uniqueness, freshness and reconciliation checks | SCHEMA_DRIFT, MISSING_TOTAL, DUPLICATE_INVOICE, LATE_ARRIVAL, `batch_certification` |
| Data-science component with evaluation | Robust z (median and MAD) against a frozen history baseline; labelled evaluation TP 2, FP 0, FN 0, TN 390 |
| AI summary grounded in evidence | `07_ai_investigation.sql` (Claude Haiku, HELD receipts only), `monitoring.incident_evidence` |
| BI view | Lakeview `CivicGuard AI - Operations` |
| Application with a safe action | `08_review.sql` plus `approval_history` (dry run) |
| Retries and idempotency | Run log `retry_of_run_id`; AI results cached by payload hash; `MERGE` writes; no destructive DDL (`DELETE`, `TRUNCATE`, `DROP`, `INSERT OVERWRITE` not found) |

## Review findings and risks

**Submission follow-up:** The findings below describe the original review. The dashboard definition was verified against the published workspace resource. The [run order](../../README.md#notebook-run-order) and [demo notes](./test-evidence-2026-12-19.md#demo-script) now cover the counts, limitations and two `08` notebooks. The deployed review output masks the actor; the private audit table retains it. The latest visual check still requires a signed-in browser.

1. **Extraction row count is 599, not 600.** Two repeat submissions reused cached results. The 599 attempt rows comprise 598 successful distinct extractions and one simulated timeout. The successful retry is one of the 598, not an additional success. All 600 receipts have a disposition.
2. **The evaluation sample is small.** Two labelled positives cannot support claims about real-world precision or recall. The evidence pack already says this; keep saying it in the deck.
3. **The repairs depend on model output.** The 11 Silver corrections come from extraction differences and could vary on a fresh deployment. This is documented, but worth listing under limitations.
4. **An approver email address is stored in `approval_history.actor`.** That is acceptable for a private catalog. Pseudonymise it if screenshots will be shared publicly.
5. **There are uncommitted changes.** `dashboards/civicguard_operations.lvdash.json` was modified in the working tree when this review started. Commit or deploy it so the repo matches the live dashboard.
6. **The dashboard was not checked visually** in this pass, only its publish state through the API. Open it once before recording the demo.
7. **The notebook numbering is ambiguous.** Both `08_operations.sql` and `08_review.sql` exist, and `10_operating_model.sql` is missing from the order listed in CLAUDE.md. Update the README order.

## Not done in this pass

- The jobs were not re-run, which would add run-log rows. The results rest on the existing successful runs.
- `09_test_evidence.sql` was not re-executed. The earlier evidence pack reports zero mismatches against the answer key.
