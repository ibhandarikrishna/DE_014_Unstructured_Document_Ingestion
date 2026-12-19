---
name: civicguard-conventions
description: Project-wide rules for the CivicGuard AI hackathon (DE-014, unstructured invoice + JSON work-order ingestion on Databricks SQL). Use before writing ANY notebook, SQL, dashboard or doc in this repo, and whenever choosing a catalog, schema, table, column, rule code, disposition, notebook name or model, or deciding whether something costs AI budget, changes data, or risks the 3:30 PM IST deadline.
---

# CivicGuard AI conventions

Source of truth: [docs/PLAN.md](../../../docs/PLAN.md) and the files in [dataset/](../../../dataset/). If this skill and PLAN.md disagree, PLAN.md wins; then fix this skill.

## Story and scope

- Question answered: which contractor invoices match approved work orders, which need investigation, and did any document go missing?
- Demo: publish valid invoices, then the fault batch. `INV-501` (ABC Electricals) claims INR 90,000 against `WO-101` approved for INR 10,000, so it is held with **INR 80,000 excess under review**. AI explains, a reviewer records a **simulated** action, and replaying the batch changes nothing.
- **SQL detects, statistics scores, AI explains, a human decides.** Report "excess under review", never "fraud" or "money saved".
- Assumptions: one invoice per approved work order, INR only, no instalments, all work is comparable streetlight maintenance (department Electricity).
- Build in Databricks SQL + Delta + built-in AI functions on the `krishna_bhandari` serverless warehouse. PDF parsing, classification, embeddings, chatbots and custom apps are **stretch goals only**.
- Weights: Data Engineering 55%, Data Science 15%, BI 15%, Development 15%.

## Workspace

| Item | Value |
|---|---|
| Catalog | `krishna_bhandari` (all data, always three-part names) |
| Schemas | `bronze`, `silver`, `gold`, `monitoring` |
| Model | `system.ai.claude-haiku-5-5` (only model used) |
| AI budget | 40 USD for model calls + AI functions + Genie together |
| Access ends | **3:30 PM IST, 19 Dec 2026**: export by 3:00 PM |

## Tables

```text
bronze      volume `landing`  (the four uploaded input files, unchanged)
            raw_documents, raw_work_orders          (append-only raw evidence)
silver      extracted_invoices, work_orders, validated_invoices, quarantine_records
gold        trusted_invoices, business_metrics (view)
monitoring  pipeline_runs, data_quality_logs, anomaly_baseline, invoice_risk_scores,
            ai_incident_summary, approval_history, anomaly_evaluation (aggregates from 09)
            volume `test_only` + test_answer_key   (read ONLY by 09)
```

## Data

One fixed dataset: inputs in `dataset/inputs/`, test-only answer key in `dataset/answer_key/`; never generated or modified: see `dataset-and-answer-key`. Totals: **600 invoices = 590 published + 8 held + 2 duplicates**, INR 80,000 excess under review; 600 work orders = 599 conforming + 1 schema exception.

## Lineage columns (every receipt-level table)

`feed` ('invoice' / 'work_order'), `source_id` (DOC-nnn / ORD-nnn), `batch_id` (`history` / `clean` / `fault`), `payload_hash` (sha2-256 of the raw payload), `event_time`, `arrival_time`, `first_run_id`, `run_id`, `ingested_at`. A receipt = (`feed`, `source_id`, `payload_hash`).

## Dispositions (exactly one per invoice receipt)

| Disposition | Meaning |
|---|---|
| `PUBLISHED` | All rules passed; row in `gold.trusted_invoices` |
| `HELD` | At least one rule failed; row in `silver.quarantine_records` |
| `DUPLICATE` | Same normalised contractor + invoice ID as an earlier accepted receipt; recorded, never published |
| `RETRY_PENDING` | Technical failure (for example AI call failed); retry only this work |

Precedence when several apply: `RETRY_PENDING` > `DUPLICATE` > `HELD` > `PUBLISHED`. **Record every failed rule**, but assign one disposition.

## Rule codes (match `dataset/answer_key/expected_results.csv`)

| Code | Category | Fires when |
|---|---|---|
| `MISSING_TOTAL` | source data | no total in the document |
| `INVALID_TOTAL` | source data | total text fails the numeric format (for example `INR 9O,OOO`); never guess |
| `WORK_ORDER_NOT_FOUND` | dependency | no work order with that ID |
| `SCHEMA_DRIFT` | dependency | linked work order failed schema check (for example `sanctioned_amount` instead of `approved_amount`) |
| `CONTRACTOR_MISMATCH` | source data | invoice contractor ≠ work-order contractor |
| `CURRENCY_MISMATCH` | source data | currency differs |
| `OVER_LIMIT` | source data | invoice amount > approved amount (only after contractor + currency match) |
| `LATE_ARRIVAL` | freshness | `arrival_time - event_time > 24 hours` |
| `AMOUNT_ANOMALY` | statistical | abs(robust z) > 3.5 vs the frozen history baseline |
| `DUPLICATE_INVOICE` | uniqueness | later receipt of an accepted invoice |
| `AI_EXTRACTION_FAILED` | technical | AI call errored → `RETRY_PENDING`, not a document defect |

## Notebook run order (`notebooks/`)

Follow the [README order](../../../README.md#notebook-run-order). Run `00_setup.sql` once, then `civicguard_bronze` (01–02) and `civicguard_silver_gold` (03–07, `mode=batch`) for `history`, `clean`, `fault` in order. After history install `08_operations.sql` then `10_operating_model.sql`. Use `08_review.sql` for a simulated review after the fault retry, replay fault and run `09_test_evidence.sql` last.
Each notebook starts `DECLARE OR REPLACE VARIABLE v_run_id STRING DEFAULT uuid();`. SQL session variables use a `v_` prefix so they never collide with a column such as `run_id`.

## Hard rules

1. Synthetic data only (fictional contractors and sites). Never commit tokens, `.env` or `.databrickscfg`.
2. **Bronze is append-only.** No UPDATE/DELETE/OVERWRITE.
3. **No silent loss**: `received = published + held + duplicate + retry_pending` by distinct receipt; zero unaccounted.
4. **Idempotent**: `MERGE` everywhere. A replay adds a run log row and nothing else: no raw receipts, Gold rows, exceptions or AI calls.
5. Never replace missing/invalid values with zero. `TRY_CAST` only after the format is validated.
6. Use **source event and arrival times**, never `current_timestamp()`, for freshness.
7. Every stage writes `monitoring.pipeline_runs`; never report a failed step as `SUCCEEDED`.
8. AI never approves, changes amounts or overrides rules. Review actions are **simulated** and only append to `approval_history`.
9. `test_answer_key` is read only by `09_test_evidence.sql`, never by prompts, validation, scoring or publishing.

## AI budget guard

Smoke-test one document first. Cache extractions by (`payload_hash`, `extraction_version`) and explanations by (`source_id`, `evidence_hash`, `prompt_version`); anti-join before every AI call. The 600 receipts contain 598 distinct invoice texts. Check spend before scaling beyond the trial.

## Naming

Notebooks as above. Other new docs: `descriptive-name-YYYY-MM-DD.md` (org rule). Skill folders/`SKILL.md` are exempt (fixed by the Agent Skills standard).

## Which skill next

| Task | Skill |
|---|---|
| Dataset files, upload (01), demo IDs, answer key | `dataset-and-answer-key` |
| Bronze receipts, run IDs, replay (02) | `bronze-ingestion` |
| AI extraction, caching, retries (03) | `ai-document-extraction` |
| Validation, dispositions, Gold, reconciliation (04, 06) | `silver-quality-gates` |
| Baseline, robust z, evaluation (05) | `invoice-anomaly-scoring` |
| Grounded explanations (07) | `grounded-incident-explainer` |
| Dashboard + simulated review (08) | `ops-dashboard-and-review` |
| Test evidence, README, deck, export (09) | `hackathon-submission` |
