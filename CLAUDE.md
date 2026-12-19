# CivicGuard AI (DE-014): agent instructions

Databricks SQL lakehouse hackathon: ingest one fixed synthetic dataset (600 free-text contractor invoices, 600 JSON work orders; never generated or modified), validate, score anomalies, explain with AI, simulated human review. Brief: [REQUIREMENTS.md](docs/REQUIREMENTS.md). Plan (source of truth): [PLAN.md](docs/PLAN.md). Inputs: [dataset/inputs/](dataset/inputs/); test-only answer key: [dataset/answer_key/](dataset/answer_key/).

- Project skills live in `.claude/skills/` (shared with GitHub Copilot). Load `civicguard-conventions` before any change.
- [Notebook run order](README.md#notebook-run-order): `00_setup` once, `civicguard_bronze` (01–02) then `civicguard_silver_gold` (03–07) per batch. After history install `08_operations` then `10_operating_model`. Use `08_review` on demand, replay fault, then run `09_test_evidence` last.
- All data in catalog `krishna_bhandari`; synthetic data only; never commit credentials.
- One disposition per receipt: PUBLISHED / HELD / DUPLICATE / RETRY_PENDING; zero unaccounted receipts.
- Bronze append-only; `MERGE` everywhere; a replay adds only a run-log row (no AI calls).
- AI budget 40 USD: smoke-test one document, cache by payload hash, explain only HELD receipts.
- The answer key is read only by `09_test_evidence.sql`.
