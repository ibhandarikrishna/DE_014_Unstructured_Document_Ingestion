# CivicGuard AI | DE-014

**Proposed demo:** Match a municipal contractor's free-text invoice to a JSON work order. If an invoice claims INR 90,000 against an approved INR 10,000, hold it for review and show the original documents and the INR 80,000 difference.

The [organisers' brief](./REQUIREMENTS.md) defines the requirements. The [CivicGuard AI plan](./PLAN.md) covers the architecture, demo and three-hour schedule. The schema setup notebook and [synthetic dataset](./dataset/) are ready; the ingestion pipeline is not yet implemented.

## Databricks setup

1. Sign in to the [hackathon workspace](https://diggibyte.databricks.com/?o=7474644116043573) with your Diggibyte account. You need permission to create schemas in the `krishna_bhandari` catalog.
2. In **Workspace**, open your user folder and select **Import**. Choose [00_setup.sql](./notebooks/00_setup.sql).
3. Open the imported notebook, select the **krishna_bhandari** SQL warehouse (serverless, 2X-Small), and select **Run all**.
4. Check that the last cell returns four rows: `bronze`, `gold`, `monitoring`, `silver`. Rerunning the notebook should return the same four names.

Setup creates only missing schemas. It does not replace data or call AI models. No local packages or personal access token are required.

## Sample dataset

The [dataset](./dataset/) contains four input files with **300 records each** and a 600-row test-only answer key. In Catalog Explorer, upload the inputs to a managed volume in `krishna_bhandari.bronze` in two stages:

| Stage | Invoice text | Work orders | When to use |
| --- | --- | --- | --- |
| Initial | [invoices_initial.txt](./dataset/invoices_initial.txt) | [work_orders_initial.jsonl](./dataset/work_orders_initial.jsonl) | Process `history` (200 pairs) first, then `clean` (100 pairs). |
| Fault | [invoices_fault.txt](./dataset/invoices_fault.txt) | [work_orders_fault.jsonl](./dataset/work_orders_fault.jsonl) | Add 300 receipts and 300 orders. The batch mixes 290 valid invoices with 10 exceptions. Replay the same files to test retries. |

- **Invoices:** One receipt per line. Use `read_files` with `format => 'csv', header => true, sep => '|'`. Send only `document_text` to AI. The other fields are receipt metadata, not extracted invoice fields.
- **Orders:** One JSON object per line. Retain each raw line in Bronze (`format => 'text'`) before parsing it in Silver. Check against all orders received so far, not just the current batch.
- **Time:** `event_time` and `arrival_time` use ISO 8601 with an IST offset. Measure lateness from these fields, not the upload time.
- **Testing only:** Keep [expected_results.csv](./dataset/expected_results.csv) out of ingestion and AI prompts. Compare outputs by `source_id`. Blank amounts are unavailable or not applicable, not zero. Blank `anomaly_label` values are excluded from the scoring evaluation.

Expected after both stages: **600 receipts = 590 published + 8 held + 2 duplicates**. The INR 80,000 excess comes from `INV-501` alone. `INV-502` is unusual but within its approved amount.

For a small AI trial, select `DOC-031` (valid), `DOC-041` (over limit) and `DOC-043` (missing total). Check the remaining budget before processing all 598 distinct invoice texts.

## Proposed data flow

| Schema | Responsibility |
| --- | --- |
| `bronze` | Retain original invoice text and work order JSON with source IDs and arrival times. |
| `silver` | Extract invoice fields with AI, check duplicates and freshness, match work orders and separate exceptions. |
| `gold` | Publish a searchable index of validated invoices and business metrics. |
| `monitoring` | Record run status, reconciliation counts, anomaly scores, AI explanations and review actions. |

For the demo, process a valid invoice first, then inject the over-limit invoice. Show the SQL rule that held it, the AI explanation and a simulated review action. Retry the batch and verify the valid invoice appears only once in Gold.

Use only synthetic or approved samples and keep all data in `krishna_bhandari`. Never commit credentials. Export the submission before **3:30 PM IST on 19 December 2026**. See [what to submit](./REQUIREMENTS.md#what-to-submit).

## AI agent skills

Project skills in [.claude/skills/](./.claude/skills/) follow the open Agent Skills format (`<name>/SKILL.md`). Both Claude Code and GitHub Copilot (VS Code agent mode, Copilot CLI, cloud agent) load them from this one folder, so there's no duplicate copy to keep in sync. [CLAUDE.md](./CLAUDE.md) and [.github/copilot-instructions.md](./.github/copilot-instructions.md) point each tool to them. [PLAN.md](./PLAN.md) remains the source of truth.

| Skill | Use for |
| --- | --- |
| `civicguard-conventions` | Tables, rule codes, dispositions, notebook order, budget and safety rules (read first) |
| `synthetic-doc-generator` | `dataset/` files, volume upload, optional SQL generator, answer key handling |
| `bronze-ingestion` | `02`: replay-safe `MERGE` on feed + source ID + payload hash, run log |
| `ai-document-extraction` | `03`: `ai_extract` of the verbatim total, caching by payload hash, retries |
| `silver-quality-gates` | `04` and `06`: rules, one disposition per receipt, Gold, quarantine, reconciliation |
| `invoice-anomaly-scoring` | `05`: frozen history baseline, robust z-score, precision and recall |
| `grounded-incident-explainer` | `07`: evidence-grounded `ai_query` summaries for held invoices |
| `ops-dashboard-and-review` | `08`: dashboard KPIs and simulated review with audit history |
| `hackathon-submission` | `09`: acceptance tests, checkpoints, deck, demo and export checklist |
