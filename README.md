# CivicGuard AI | DE-014

CivicGuard AI checks free-text municipal repair invoices against approved work orders in Databricks. It answers three questions for accounts payable: **Which bills match the approved work? Who should investigate the exceptions? Did every receipt get accounted for?**

**Only 8 of 600 synthetic invoices needed human review.** Of the 21 receipts with recorded issues, 11 reached the trusted reporting table (Gold) after source-backed corrections, 2 were blocked as duplicates and 8 were held. In total, 590 invoices reached Gold, with no receipts missing or awaiting retry. Publication is not payment approval.

[Setup](#databricks-setup) · [Run order](#notebook-run-order) · [Folder structure](#folder-structure) · [Architecture](./docs/architecture-and-data-flow-2026-12-19.md) · [Measured results](./docs/evidence/test-evidence-2026-12-19.md) · [Dashboard screenshots](./docs/evidence/dashboard-2026-12-19/)

## How we applied a Forward Deployed Engineering (FDE) mindset

The [brief](./docs/REQUIREMENTS.md) describes teams struggling to tell a technical failure from a bad invoice or a missing dependency. We started with the decision each team needs to make. A timeout calls for a retry, a missing total needs a corrected bill, and a missing work order needs the feed team. Sending all three to finance would leave the original problem unsolved.

| Decision | What we built | What happened in the demo |
| --- | --- | --- |
| Can accounts payable trust the extracted amount? | SQL checks the total against the original text and never guesses missing or malformed digits. | Silver corrected 12 extracted fields across 11 invoices that reached Gold. A bill that actually said `INR 9O,OOO` stayed on hold. |
| Who should act first? | A [rule catalogue and worklist](./notebooks/10_operating_model.sql) assign each exception an owner, priority, deadline and next action. | Of 8 holds, 4 went to finance, 2 to contractors via accounts payable and 2 to the work-order feed team. |
| Does a timeout mean the bill is defective? | Failed extraction stays `RETRY_PENDING`. A rerun reuses successful results. | Only `DOC-042` needed another extraction. Replaying the completed batch made zero AI calls. |
| Can a supervisor use the batch for reporting? | `gold.batch_certification` checks that every receipt is accounted for and no retries remain. | All three batches were certified after retry. Held bills remained outside Gold. |

**Why combine rules and statistics?** `INV-501` billed INR 90,000 against INR 10,000 approved. It failed both the limit and anomaly checks, but the dashboard counts **INR 80,000 excess under review** only once. `INV-502` billed INR 15,000 against INR 20,000 approved. It passed the limit check but was unusual compared with similar work, so finance could still investigate it.

AI extracts fields and explains holds using stored evidence. SQL applies the rules, and a person decides what to do next. Review actions are simulated and only write to the audit log.

**Before rollout**, we would confirm the demo assumptions with finance: one invoice per approved work order, INR only, no instalments and comparable streetlight repairs. We would then run alongside manual review and compare decisions, review time and backlog before changing the workflow. See the [FDE discovery and rollout plan](./docs/fde-discovery-and-rollout-2026-12-19.md).

## Folder structure

```text
DE_014_Unstructured_Document_Ingestion/
|-- databricks.yml                 # Bundle target, three jobs and dashboard
|-- notebooks/                     # 00 setup, 01-07 pipeline, 08-10 operations and tests
|-- dataset/
|   |-- inputs/                    # Invoice text and work-order JSONL, initial and fault pairs
|   `-- answer_key/                # Expected results for notebook 09 only
|-- dashboards/
|   `-- civicguard_operations.lvdash.json
|-- docs/                          # Brief, plan, architecture, FDE notes, slides and demo script
|   `-- evidence/                  # Measured checkpoints, test report and dashboard screenshots
|-- .claude/skills/                # Shared project skills
|-- .github/                       # Copilot instructions
|-- CLAUDE.md                      # Claude Code instructions
`-- README.md
```

[Project plan](./docs/PLAN.md) · [Presentation](./docs/civicguard-ai-demo-2026-12-19.pptx) · [Demo narration and screen cues](./docs/demo-video-script-2026-12-19.md)

## Databricks setup

### 1. Check prerequisites

- **Local:** Clone or download the repository, open PowerShell in its root and install the [Databricks CLI](https://docs.databricks.com/aws/en/dev-tools/cli/install) (tested with 1.10.0). The notebooks run in Databricks, not on your workstation.
- **Workspace:** The [bundle](./databricks.yml) targets the hackathon workspace and its serverless SQL warehouse. You need permission to deploy jobs and an AI/BI dashboard, use serverless notebook compute for staging, and run SQL with `ai_extract` and `ai_query` (`system.ai.claude-haiku-5-5`).
- **Data:** The notebooks use `krishna_bhandari` in Unity Catalog. The job identity must be able to create schemas, tables, views and volumes and read/write the project data. A different workspace requires its own host and warehouse ID, plus access to the same catalog name. Changing the CLI profile alone does not change the SQL references.

### 2. Sign in and deploy

```powershell
databricks version
# Complete browser OAuth for the configured workspace. Never commit credentials.
databricks auth login --host https://dbc-a1adf718-02a7.cloud.databricks.com --profile civicguard

databricks bundle validate -p civicguard --strict
databricks bundle plan -p civicguard
# Review the plan before deploying.
databricks bundle deploy -p civicguard
databricks bundle summary -p civicguard
```

The default `hackathon` target syncs [notebooks](./notebooks/) and the four input files to `CivicGuard_AI/hackathon/files/notebooks` and `files/dataset/inputs` under your workspace user folder. The answer key in `dataset/answer_key/` is never synced. The bundle manages three jobs and the [AI/BI dashboard](./dashboards/civicguard_operations.lvdash.json). Deployment does **not** run jobs, write to a volume or grant dashboard access.

### 3. Initialise the catalog

Run [00_setup.sql](./notebooks/00_setup.sql) once to create missing schemas and the run log:

```powershell
databricks bundle run civicguard_setup -p civicguard
```

Check that setup lists `bronze`, `gold`, `monitoring` and `silver`. The pipeline status table reads `monitoring.pipeline_runs` directly. The other [dashboard widgets](#operations-dashboard) require the reporting views installed after the first full Silver and Gold run.

## Notebook run order

After setup, run **Bronze (01 → 02) then Silver and Gold (03 → 07) for each batch**. Wait for each job to finish before continuing. These steps reproduce the [measured run](./docs/evidence/test-evidence-2026-12-19.md) starting with empty tables. If the workspace already contains the completed run, inspect the saved evidence instead of clearing tables: cached successes skip the simulated timeout.

### 1. Load history and smoke-test one invoice

```powershell
databricks bundle run civicguard_bronze -p civicguard --params batch_id=history
databricks bundle run civicguard_silver_gold -p civicguard --params "batch_id=history,mode=smoke"
```

`smoke` is the default. It extracts one invoice without publishing a partial batch. Check the extracted fields against the original and confirm remaining spend against the USD 40 hackathon AI budget before proceeding.

```powershell
databricks bundle run civicguard_silver_gold -p civicguard --params "batch_id=history,mode=batch"
```

**Checkpoint:** 200 published invoices establish the historical baseline. In the deployed workspace `files/notebooks` folder, run [08_operations.sql](./notebooks/08_operations.sql) then [10_operating_model.sql](./notebooks/10_operating_model.sql) **once** on the same SQL warehouse to install reporting, routing and certification. These notebooks are not job tasks.

### 2. Process the clean batch

```powershell
databricks bundle run civicguard_bronze -p civicguard --params batch_id=clean
databricks bundle run civicguard_silver_gold -p civicguard --params "batch_id=clean,mode=batch"
```

**Checkpoint:** Refresh the [operations dashboard](#operations-dashboard). Expect 300 published invoices in total, including `INV-431` (`DOC-031`).

### 3. Introduce a fault and recover

```powershell
databricks bundle run civicguard_bronze -p civicguard --params batch_id=fault
databricks bundle run civicguard_silver_gold -p civicguard --params "batch_id=fault,mode=batch,simulate_failure=DOC-042"
```

The **first full fault run is expected to fail** for this demonstration. Verify that `DOC-042` is the single `RETRY_PENDING` receipt before rerunning Silver and Gold without the simulation:

```powershell
databricks bundle run civicguard_silver_gold -p civicguard --params "batch_id=fault,mode=batch"
```

**Checkpoint:** `DOC-042` is now held for `AMOUNT_ANOMALY`, not a timeout. Expect **600 received = 590 published + 8 held + 2 duplicates + 0 pending**. Continue with [review, replay and test](#review-replay-and-test) to record the simulated hold, replay the unchanged batch and run notebook 09 last.

## Sample dataset

The [dataset](./dataset/) folder holds four input files with **300 records each** in [inputs/](./dataset/inputs/) and a 600-row test-only answer key in [answer_key/](./dataset/answer_key/). The Bronze job selects the following pairs automatically. No manual upload is needed.

| Stage | Invoice text | Work orders | When to use |
| --- | --- | --- | --- |
| Initial | [invoices_initial.txt](./dataset/inputs/invoices_initial.txt) | [work_orders_initial.jsonl](./dataset/inputs/work_orders_initial.jsonl) | Process `history` (200 pairs) first, then `clean` (100 pairs). |
| Fault | [invoices_fault.txt](./dataset/inputs/invoices_fault.txt) | [work_orders_fault.jsonl](./dataset/inputs/work_orders_fault.jsonl) | Add 300 receipts and 300 orders. The batch mixes 290 valid invoices with 10 exceptions. Replay the same files to verify nothing is duplicated. |

- **Invoices:** One receipt per line. Use `read_files` with `format => 'csv', header => true, sep => '|'`. Send only `document_text` to AI. The other fields are receipt metadata, not extracted invoice fields.
- **Orders:** One JSON object per line. Retain each raw line in Bronze (`format => 'text'`) before parsing it in Silver. Check against all orders received so far, not just the current batch.
- **Time:** `event_time` and `arrival_time` use ISO 8601 with an IST offset. Measure lateness from these fields, not the upload time.
- **Testing only:** Keep [expected_results.csv](./dataset/answer_key/expected_results.csv) out of ingestion and AI prompts. Compare outputs by `source_id`. Blank amounts are unavailable or not applicable, not zero. Blank `anomaly_label` values are excluded from the scoring evaluation.

**Why 599 extraction attempts for 600 receipts?** Two resubmissions reused earlier payloads, leaving 598 distinct invoice texts. Silver stores **598 successful extractions + one simulated failed attempt = 599 attempts**. The successful retry is already included in the 598.

## Run Bronze ingestion

Run **CivicGuard AI - Bronze ingestion** from Jobs & Pipelines with `batch_id` (default `history`), or use the [CLI sequence above](#notebook-run-order). The job runs one batch at a time, without AI calls:

1. [01_stage_to_volume.py](./notebooks/01_stage_to_volume.py) runs on serverless notebook compute. It creates `krishna_bhandari.bronze.landing` if needed and copies the selected pair from the deployed `files/dataset/inputs` folder to `/Volumes/krishna_bhandari/bronze/landing/`. It verifies the bytes, skips identical files and fails rather than overwriting conflicting files.
2. Only after staging succeeds, [02_bronze_ingestion.sql](./notebooks/02_bronze_ingestion.sql) runs on the SQL warehouse. It filters by `batch_id` and merges into `krishna_bhandari.bronze.raw_documents` and `krishna_bhandari.bronze.raw_work_orders`.

The job identity needs access to both compute types, the deployed files, permission to create and read/write the volume, and permission to create and write tables in `bronze` and `monitoring`.

| `batch_id` | New rows (both feeds) | Replayed rows | Cumulative invoices | Cumulative orders |
| --- | ---: | ---: | ---: | ---: |
| `history` | 400 | 0 | 200 | 200 |
| `clean` | 200 | 0 | 300 | 300 |
| `fault` | 600 | 0 | 600 | 600 |
| `fault` again | 0 | 600 | 600 | 600 |

These are expected counts starting from empty tables. Inspect staging failures in the job's `stage_to_volume` task. Each SQL ingestion attempt adds one `bronze` row to `krishna_bhandari.monitoring.pipeline_runs`. `rows_in` counts input lines, `rows_new` counts inserts, `rows_replayed` counts repeated receipt keys and `rows_out` counts distinct input keys present in Bronze. The last cell shows cumulative counts by feed.

The insert-only merges preserve the first run ID and source file. A changed payload under the same source ID creates another version; identical invoice text under a different ID is also retained. If an attempt fails, inspect `error_message`, correct the input or dependency and rerun the same batch. Already landed rows are not rewritten.

## Run Silver and Gold

After each Bronze run, start **CivicGuard AI - Silver and Gold** separately. Choose `mode=smoke` for extraction only or `mode=batch` for all five tasks. A successful replay uses cached extractions, preserves the frozen baseline and publishes no new rows.

| Task | Result |
| --- | --- |
| [03_ai_extraction.sql](./notebooks/03_ai_extraction.sql) | `ai_extract` 2.1 on invoice text only, with citations and confidence in `silver.extracted_invoices.evidence_json`. Successful attempts are reused by payload hash and extraction version. |
| [04_silver_validation.sql](./notebooks/04_silver_validation.sql) | Parse work orders, validate required fields, verbatim totals, freshness and approvals, and record rule results. |
| [05_anomaly_detection.sql](./notebooks/05_anomaly_detection.sql) | Freeze median and MAD from 200 valid history bills. Score later batches and flag absolute robust z-scores above 3.5. |
| [06_gold_publish.sql](./notebooks/06_gold_publish.sql) | Resolve duplicates against accepted bills, publish trusted invoices, quarantine holds, and check actual destinations. `gold.business_metrics` aggregates published amounts. |
| [07_ai_investigation.sql](./notebooks/07_ai_investigation.sql) | Explain held invoices only, using `ai_query` with `system.ai.claude-haiku-5-5`. Reuse successful responses for unchanged evidence and prompt version. Inspect SQL evidence if the service or checks fail. |

For the [retry demonstration](#3-introduce-a-fault-and-recover), inspect `krishna_bhandari.monitoring.pipeline_runs` for per-attempt counts (`extraction.rows_in` counts AI calls) and `krishna_bhandari.monitoring.data_quality_logs` for the latest rule results per batch.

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

1. **Review.** In [08_review.sql](./notebooks/08_review.sql), set `source_id=DOC-041` and run the first three cells. Inspect both originals, extraction attempts, rules, score and AI explanation. For the acceptance test, run the last cell with **`action=SIMULATE_HOLD`**, a nonblank `reason` and `confirm_source_id=DOC-041`. An identical request by the same actor is idempotent. `INSPECT` is read-only and `SIMULATE_REPROCESS_REQUEST` is a separate simulation; neither satisfies the hold assertion.
2. **Replay.** Run both jobs again with unchanged inputs. Confirm zero new output rows, zero calls in both AI stages and the original simulation in `monitoring.approval_history`.

   ```powershell
   databricks bundle run civicguard_bronze -p civicguard --params batch_id=fault
   databricks bundle run civicguard_silver_gold -p civicguard --params "batch_id=fault,mode=batch"
   ```

3. **Stage the test key.** Run `CREATE VOLUME IF NOT EXISTS krishna_bhandari.monitoring.test_only;` in SQL. Upload the test file once, **outside** the bundle and landing volume:

   ```powershell
   databricks fs cp .\dataset\answer_key\expected_results.csv dbfs:/Volumes/krishna_bhandari/monitoring/test_only/expected_results.csv -p civicguard
   ```

4. **Verify.** Run [09_test_evidence.sql](./notebooks/09_test_evidence.sql) last, in order in one SQL notebook session. Expect zero mismatches in receipt outcomes, rule sets, amounts and duplicate links. The field comparison deliberately lists raw extraction differences even if Silver recovered them. Successful `assert_true` checks return null; violations raise errors.

## Data flow

| Schema | Responsibility |
| --- | --- |
| `bronze` | Retain original invoice text and work order JSON with source IDs and arrival times. |
| `silver` | Extract invoice fields with AI, check duplicates and freshness, match work orders and separate exceptions. |
| `gold` | Publish a searchable index of validated invoices and business metrics. |
| `monitoring` | Record run status, reconciliation counts, anomaly scores, AI explanations and review actions. |

## Updating the deployment

For notebook development, use `databricks bundle sync --watch -p civicguard` to push local edits. For dashboard or job changes, rerun validation, plan and deployment. If editing the dashboard in Databricks, save any local changes first, then pull the UI version with `databricks bundle generate dashboard --resource civicguard_operations --force -p civicguard` before redeploying. This overwrites the local dashboard definition.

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
