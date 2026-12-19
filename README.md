# CivicGuard AI | DE-014

**Proposed demo:** Match a municipal contractor's free-text invoice to a JSON work order. If an invoice claims INR 90,000 against an approved INR 10,000, hold it for review and show the original documents and the INR 80,000 difference.

The [organisers' brief](./docs/REQUIREMENTS.md) defines the requirements. The [CivicGuard AI plan](./docs/PLAN.md) covers the architecture, demo and three-hour schedule. Schema setup and [Bronze ingestion](./notebooks/02_bronze_ingestion.sql) are ready for the [synthetic dataset](./dataset/). Silver and Gold are planned.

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

The default `hackathon` target syncs [notebooks](./notebooks/) and the four input files to `CivicGuard_AI/hackathon/files/notebooks` and `files/dataset/inputs` under your workspace user folder. The answer key in `dataset/answer_key/` is never synced. The bundle manages the setup job, Bronze job and [AI/BI dashboard](./dashboards/civicguard_operations.lvdash.json). Deployment does **not** run jobs, write to a volume or grant dashboard access.

Run [00_setup.sql](./notebooks/00_setup.sql) separately to create only missing schemas, then open the dashboard:

```powershell
databricks bundle run civicguard_setup -p civicguard
databricks bundle open civicguard_operations -p civicguard
```

Check that setup lists `bronze`, `gold`, `monitoring` and `silver`. The initial dashboard reads catalog metadata, not invoice results. Neither setup nor the dashboard calls AI.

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

For a small AI trial, select `DOC-031` (valid), `DOC-041` (over limit) and `DOC-043` (missing total). Check the remaining budget before processing all 598 distinct invoice texts.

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

## Proposed data flow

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
