# CivicGuard AI (DE-014): Copilot instructions

Databricks SQL lakehouse hackathon: ingest one fixed synthetic dataset (600 free-text contractor invoices, 600 JSON work orders; never generated or modified), validate, score anomalies, explain with AI, simulated human review. Brief: `docs/REQUIREMENTS.md`. Plan (source of truth): `docs/PLAN.md`. Inputs: `dataset/inputs/`; test-only answer key: `dataset/answer_key/`.

- Agent skills for this repo are in `.claude/skills/<name>/SKILL.md` (Copilot discovers this folder). Start with `civicguard-conventions`.
- [Notebook run order](../README.md#notebook-run-order): `00_setup` once, `civicguard_bronze` (01–02) then `civicguard_silver_gold` (03–07) per batch. After history install `08_operations` then `10_operating_model`. Use `08_review` on demand, replay fault, then run `09_test_evidence` last.
- All data in catalog `krishna_bhandari`; synthetic data only; never commit credentials.
- One disposition per receipt: PUBLISHED / HELD / DUPLICATE / RETRY_PENDING; zero unaccounted receipts.
- Bronze append-only; `MERGE` everywhere; a replay adds only a run-log row (no AI calls).
- AI budget 40 USD: smoke-test one document, cache by payload hash, explain only HELD receipts.
- The answer key is read only by `09_test_evidence.sql`.
