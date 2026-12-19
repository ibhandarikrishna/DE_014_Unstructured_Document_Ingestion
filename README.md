# CivicGuard AI | DE-014

**Measured result:** Of 600 invoices, 21 had an issue. Silver corrected 12 fields across 11 invoices that reached Gold. Two duplicate submissions were blocked, leaving **8 invoices for review** and INR 80,000 excess under review. [See the measured checkpoints and demo walkthrough](./docs/evidence/test-evidence-2026-12-19.md).

**Recording the demo:** [9:30 narration and screen cues](./docs/demo-video-script-2026-12-19.md) · [Dashboard screenshots and expanded invoice explanation](./docs/evidence/dashboard-2026-12-19/).

The [organisers' brief](./docs/REQUIREMENTS.md) defines the requirements. The [CivicGuard AI plan](./docs/PLAN.md) covers the architecture, demo and three-hour schedule. The [data-flow diagram and folder structure](./docs/architecture-and-data-flow-2026-12-19.md) give the one-page view. The bundle includes setup, [Bronze ingestion](./notebooks/02_bronze_ingestion.sql) and a separate [Silver and Gold job](#run-silver-and-gold) for the [synthetic dataset](./dataset/).

**How we approached it (FDE view):** Each open exception has one owner, a next action, deadline and priority. Each batch has a reconciliation verdict. See [FDE discovery and rollout](./docs/fde-discovery-and-rollout-2026-12-19.md).

## Notebook run order

1. Run `00_setup` once. For each batch (`history`, then `clean`, then `fault`), run Bronze (`01` → `02`) followed by Silver and Gold (`03` → `04` → `05` → `06` → `07`, `mode=batch`).
2. After the first successful history batch, run [08_operations.sql](./notebooks/08_operations.sql) then [10_operating_model.sql](./notebooks/10_operating_model.sql) **once** to install reporting, routing and certification. Then continue with clean and fault. For the retry demo, [simulate the timeout](#run-silver-and-gold) on the first full fault run only.
3. The two `08_` notebooks serve different roles: **operations** installs the views; **[review](./notebooks/08_review.sql)** is an on-demand interface for a human. Inspect a held receipt after the fault retry, record a simulation, replay fault, then run [09_test_evidence.sql](./notebooks/09_test_evidence.sql) last.

**Why 599 extraction rows for 600 receipts?** Two resubmissions reused earlier payloads, leaving 598 distinct invoice texts. Silver stores **598 successful extractions + one simulated failed attempt = 599 attempts**. The retry succeeded and is already included in the 598. All 600 receipts have a disposition.

## Databricks setup

Deploy [the Databricks bundle](./databricks.yml) from the repository root with the Databricks CLI (tested with 1.10.0). Use browser OAuth for the [hackathon workspace](https://diggibyte.databricks.com/?o=7474644116043573). You need access to the `krishna_bhandari` serverless SQL warehouse, permission to create schemas in the assigned catalog, and permission to create jobs and dashboards.

```powershell
# Once per workstation, or to renew the profile:
databricks auth login --host https://dbc-a1adf718-02a7.cloud.databricks.com --profile civicguard

databricks bundle validate -p civicguard --strict
databricks bundle plan -p civicguard
databricks bundle deploy -p civicguard
databricks bundle summary -p civicguard
```

The default `hackathon` target syncs [notebooks](./notebooks/) and the four input files to `CivicGuard_AI/hackathon/files/notebooks` and `files/dataset/inputs` under your workspace user folder. The answer key in `dataset/answer_key/` is never synced. The bundle manages three jobs and the [AI/BI dashboard](./dashboards/civicguard_operations.lvdash.json). Deployment does **not** run jobs, write to a volume or grant dashboard access.

Run [00_setup.sql](./notebooks/00_setup.sql) separately to create missing schemas and the run log:

```powershell
databricks bundle run civicguard_setup -p civicguard
```

Check that setup lists `bronze`, `gold`, `monitoring` and `silver`. The pipeline status table reads `monitoring.pipeline_runs` directly. The other [dashboard widgets](#operations-dashboard) require the reporting views installed after the first full Silver and Gold run.

For notebook development, use `databricks bundle sync --watch -p civicguard` to push local edits. For dashboard or job changes, rerun validation, plan and deployment. If editing the dashboard in Databricks, save any local changes first, then pull the UI version with `databricks bundle generate dashboard --resource civicguard_operations --force -p civicguard` before redeploying. This overwrites the local dashboard definition.

## Sample dataset

The [dataset](./dataset/) folder holds four input files with **300 records each** in [inputs/](./dataset/inputs/) and a 600-row test-only answer key in [answer_key/](./dataset/answer_key/). The Bronze job selects the following pairs automatically. No manual upload is needed.

| Stage | Invoice text | Work orders | When to use |
| --- | --- | --- | --- |
| Initial | [invoices_initial.txt](./dataset/inputs/invoices_initial.txt) | [work_orders_initial.jsonl](./dataset/inputs/work_orders_initial.jsonl) | Process `history` (200 pairs) first, then `clean` (100 pairs). |
| Fault | [invoices_fault.txt](./dataset/inputs/invoices_fault.txt) | [work_orders_fault.jsonl](./dataset/inputs/work_orders_fault.jsonl) | Add 300 receipts and 300 orders. The batch mixes 290 valid invoices with 10 exceptions. Replay the same files to test retries. |

- **Invoices:** One receipt per line. Use `read_files` with `format => 'csv', header => true, sep => '|'`. Send only `document_text` to AI. The other fields are receipt metadata, not extracted invoice fields.
- **Orders:** One JSON object per line. Retain each raw line in Bronze (`format => 'text'`) before parsing it in Silver. Check against all orders received so far, not just the current batch.
- **Time:** `event_time` and `arrival_time` use ISO 8601 with an IST offset. Measure lateness from these fields, not the upload time.
- **Testing only:** Keep [expected_results.csv](./dataset/answer_key/expected_results.csv) out of ingestion and AI prompts. Compare outputs by `source_id`. Blank amounts are unavailable or not applicable, not zero. Blank `anomaly_label` values are excluded from the scoring evaluation.

Expected after both stages: **600 receipts = 590 published + 8 held + 2 duplicates**. The INR 80,000 excess comes from `INV-501` alone. `INV-502` is unusual but within its approved amount.

The smoke run uses the first invoice by source ID in the selected batch. Check the remaining AI budget before processing all 598 distinct invoice texts.

## Run Bronze ingestion

After setup, run **CivicGuard AI - Bronze ingestion** from Jobs & Pipelines with `batch_id` (default `history`), or use the CLI. The job runs one batch at a time, without AI calls:

1. [01_stage_to_volume.py](./notebooks/01_stage_to_volume.py) runs on serverless notebook compute. It creates `krishna_bhandari.bronze.landing` if needed and copies the selected pair from the deployed `files/dataset/inputs` folder to `/Volumes/krishna_bhandari/bronze/landing/`. It verifies the bytes, skips identical files and fails rather than overwriting conflicting files.
2. Only after staging succeeds, [02_bronze_ingestion.sql](./notebooks/02_bronze_ingestion.sql) runs on the SQL warehouse. It filters by `batch_id` and merges into `krishna_bhandari.bronze.raw_documents` and `krishna_bhandari.bronze.raw_work_orders`.

The job identity needs access to both compute types, the deployed files, permission to create and read/write the volume, and permission to create and write tables in `bronze` and `monitoring`.

```powershell
databricks bundle run civicguard_bronze -p civicguard --params batch_id=history
databricks bundle run civicguard_bronze -p civicguard --params batch_id=clean
databricks bundle run civicguard_bronze -p civicguard --params batch_id=fault
# Repeat the last command to test replay.
```

| `batch_id` | New rows (both feeds) | Replayed rows | Cumulative invoices | Cumulative orders |
| --- | ---: | ---: | ---: | ---: |
| `history` | 400 | 0 | 200 | 200 |
| `clean` | 200 | 0 | 300 | 300 |
| `fault` | 600 | 0 | 600 | 600 |
| `fault` again | 0 | 600 | 600 | 600 |

These are expected counts starting from empty tables. Inspect staging failures in the job's `stage_to_volume` task. Each SQL ingestion attempt adds one `bronze` row to `krishna_bhandari.monitoring.pipeline_runs`. `rows_in` counts input lines, `rows_new` counts inserts, `rows_replayed` counts repeated receipt keys and `rows_out` counts distinct input keys present in Bronze. The last cell shows cumulative counts by feed.

The insert-only merges preserve the first run ID and source file. A changed payload under the same source ID creates another version; identical invoice text under a different ID is also retained. If an attempt fails, inspect `error_message`, correct the input or dependency and rerun the same batch. Already landed rows are not rewritten.

## Run Silver and Gold

Run Bronze **then** `civicguard_silver_gold` for each batch in order: `history`, `clean`, `fault`. The separate job requires SQL warehouse and `ai_extract` access, read access to Bronze, table creation and write access in `silver`, `monitoring` and `gold`, and permission to create the Gold view.

```powershell
# Default mode: extract only one distinct payload, never publish a partial batch.
databricks bundle run civicguard_silver_gold -p civicguard --params batch_id=history,mode=smoke
# Inspect the smoke result and AI spend, then process the remaining history payloads.
databricks bundle run civicguard_silver_gold -p civicguard --params batch_id=history,mode=batch
```

Repeat the second command with `batch_id=clean` and then `batch_id=fault` after their respective Bronze runs. A successful replay uses cached extractions, preserves the frozen baseline and publishes no new rows.

| Task | Result |
| --- | --- |
| [03_ai_extraction.sql](./notebooks/03_ai_extraction.sql) | `ai_extract` 2.1 on invoice text only, with citations and confidence in `silver.extracted_invoices.evidence_json`. Successful attempts are reused by payload hash and extraction version. |
| [04_silver_validation.sql](./notebooks/04_silver_validation.sql) | Parse work orders, validate required fields, verbatim totals, freshness and approvals, and record rule results. |
| [05_anomaly_detection.sql](./notebooks/05_anomaly_detection.sql) | Freeze median and MAD from 200 valid history bills. Score later batches and flag absolute robust z-scores above 3.5. |
| [06_gold_publish.sql](./notebooks/06_gold_publish.sql) | Resolve duplicates against accepted bills, publish trusted invoices, quarantine holds, and check actual destinations. `gold.business_metrics` aggregates published amounts. |
| [07_ai_investigation.sql](./notebooks/07_ai_investigation.sql) | Explain held invoices only, using `ai_query` with `system.ai.claude-haiku-5-5`. Reuse successful responses for unchanged evidence and prompt version. Inspect SQL evidence if the service or checks fail. |

To demonstrate recovery, use `--params batch_id=fault,mode=batch,simulate_failure=DOC-042` on the **first full fault run**. The job reports failure after recording `RETRY_PENDING`. Rerun with `--params batch_id=fault,mode=batch` to retry only failed payloads. Inspect `krishna_bhandari.monitoring.pipeline_runs` for per-attempt counts (`extraction.rows_in` counts AI calls) and `krishna_bhandari.monitoring.data_quality_logs` for the latest rule results per batch.

## Operations dashboard

Open [CivicGuard AI - Operations](https://dbc-a1adf718-02a7.cloud.databricks.com/dashboardsv3/01f1fb78bb4c194eb473c52f33aebfb2/published?w=7474644116043573) or run `databricks bundle open civicguard_operations -p civicguard`. On a fresh deployment, after the first successful `mode=batch` run, run [08_operations.sql](./notebooks/08_operations.sql) then [10_operating_model.sql](./notebooks/10_operating_model.sql) once on the same warehouse. Use the owner of `gold.business_metrics` with permission to create monitoring tables and views. These views update with the underlying records.

- **Executive summary** (landing page) is the BI view in four sections: **pipeline health** (latest stage status, failed attempts later recovered, replays that added no rows, certified batches, unaccounted receipts), **data quality** (pass rate, record-level checks, failures by dimension), **affected records** (receipts kept out of Gold by issue type, separating technical, source-data and dependency problems, with owner and next action) and **business impact** (trusted value published, billed value on hold, excess under review, duplicate billing kept out, invoices decided without manual review, open work by owner).
- **Invoice overview** compares billed and approved amounts, shows published totals by contractor, and lists exceptions and trusted invoices. Search by source or invoice ID. The pass rate is total published divided by total received. Excess under review counts a matched held invoice once, even if multiple rules fail.
- **Anomaly & risk score** explains the robust z score: the frozen baseline (n, median, MAD), coverage (scored, flagged, not scored), the z distribution, the top 10 scores, each flagged or unscored invoice with its stored calculation, and how each exception priority is built. Precision, recall and the confusion matrix come from `monitoring.anomaly_evaluation`, which [09_test_evidence.sql](./notebooks/09_test_evidence.sql) fills with aggregate counts only. The dashboard never reads the answer key. These widgets stay empty until 09 runs.
- **Quality & reconciliation** shows received = published + held + duplicate + retry pending per batch, with physical Bronze, Gold and quarantine row counts and the certification verdict. It also shows pass rate and affected IDs by quality dimension (schema, completeness, validity, consistency, uniqueness, freshness, reconciliation, statistical, technical), the work-order feed reconciliation (600 = 599 + 1 schema exception) and arrival lag measured from source event time.
- **Visual insights** shows disposition share and reasons for exclusion from Gold as pie charts, published value by contractor as horizontal bars, a billed-vs-approved scatter, daily arrivals by batch and a cumulative trusted-value area chart.
- **[Row fixes & review](https://diggibyte.databricks.com/dashboardsv3/01f1fb78bb4c194eb473c52f33aebfb2/published/pages/repairs?o=7474644116043573)** shows affected invoices, what reached Gold after correction, duplicates and remaining work. Compare original AI output with verified source spans. The owner queue shows priority, due time, evidence and next action.
- **Pipeline health** shows unaccounted receipts, pending retries, duplicates, latest stage status and duration, feed volumes, replay counts, late arrivals, missing dependencies, unscored receipts and affected source IDs by rule.

Select **Refresh** after each batch. Refreshes query saved data only; they never run AI, change dispositions or initiate payments. Viewers use their own warehouse and data permissions. The review queue is empty when all receipts are published.

## Review, replay and test

1. In [08_review.sql](./notebooks/08_review.sql), set `source_id=DOC-041` and run the first three cells. Inspect both originals, extraction attempts, rules, score and AI explanation. The last cell supports `action=INSPECT` without writing. To simulate, set `action=SIMULATE_HOLD` or `SIMULATE_REPROCESS_REQUEST`, supply `reason`, and repeat `DOC-041` in `confirm_source_id`. Only one open held receipt can be targeted. An identical confirmed request by the same actor is idempotent.
2. Replay both jobs for `fault`, with `mode=batch` and no failure simulation for Silver and Gold. Check that both AI stages logged zero calls and that the simulation remains in `monitoring.approval_history`.
3. Run `CREATE VOLUME IF NOT EXISTS krishna_bhandari.monitoring.test_only;` in SQL. Upload the test file once, **outside** the bundle and landing volume:

```powershell
databricks fs cp .\dataset\answer_key\expected_results.csv dbfs:/Volumes/krishna_bhandari/monitoring/test_only/expected_results.csv -p civicguard
```

4. Run [09_test_evidence.sql](./notebooks/09_test_evidence.sql) in order in one SQL notebook session. It requires the completed simulation, retry and replay. The field comparison deliberately lists raw extraction differences even if Silver recovered them. Successful `assert_true` checks return null; violations raise errors.

## Data flow

| Schema | Responsibility |
| --- | --- |
| `bronze` | Retain original invoice text and work order JSON with source IDs and arrival times. |
| `silver` | Extract invoice fields with AI, check duplicates and freshness, match work orders and separate exceptions. |
| `gold` | Publish a searchable index of validated invoices and business metrics. |
| `monitoring` | Record run status, reconciliation counts, anomaly scores, AI explanations and review actions. |

For the demo, process a valid invoice first, then inject the over-limit invoice. Show the SQL rule that held it, the AI explanation and a simulated review action. Retry the batch and verify the valid invoice appears only once in Gold.

Use only synthetic or approved samples and keep all data in `krishna_bhandari`. Never commit credentials. Export the submission before **3:30 PM IST on 19 December 2026**. See [what to submit](./docs/REQUIREMENTS.md#what-to-submit).

## AI agent skills

Project skills in [.claude/skills/](./.claude/skills/) follow the open Agent Skills format (`<name>/SKILL.md`). Both Claude Code and GitHub Copilot (VS Code agent mode, Copilot CLI, cloud agent) load them from this one folder, so there's no duplicate copy to keep in sync. [CLAUDE.md](./CLAUDE.md) and [.github/copilot-instructions.md](./.github/copilot-instructions.md) point each tool to them. [PLAN.md](./docs/PLAN.md) remains the source of truth.

| Skill | Use for |
| --- | --- |
| `civicguard-conventions` | Tables, rule codes, dispositions, notebook order, budget and safety rules (read first) |
| `dataset-and-answer-key` | The fixed `dataset/` files, upload steps, demo IDs and test-only answer key |
| `bronze-ingestion` | `02`: replay-safe `MERGE` on feed + source ID + payload hash, run log |
| `ai-document-extraction` | `03`: `ai_extract` of the verbatim total, caching by payload hash, retries |
| `silver-quality-gates` | `04` and `06`: rules, one disposition per receipt, Gold, quarantine, reconciliation |
| `invoice-anomaly-scoring` | `05`: frozen history baseline, robust z-score, precision and recall |
| `grounded-incident-explainer` | `07`: evidence-grounded `ai_query` summaries for held invoices |
| `ops-dashboard-and-review` | `08`: dashboard KPIs and simulated review with audit history |
| `hackathon-submission` | `09`: acceptance tests, checkpoints, deck, demo and export checklist |
