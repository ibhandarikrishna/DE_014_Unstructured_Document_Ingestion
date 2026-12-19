# CivicGuard AI | DE-014

**Proposed demo:** Match a municipal contractor's free-text invoice to a JSON work order. If an invoice claims INR 90,000 against an approved INR 10,000, hold it for review and show the original documents and the INR 80,000 difference.

The [organisers' brief](./REQUIREMENTS.md) defines the requirements. The [CivicGuard AI plan](./PLAN.md) covers the invoice example, architecture, initial workspace checks and three-hour schedule. The schema setup notebook is ready; the ingestion pipeline is not yet implemented.

## Databricks setup

1. Sign in to the [hackathon workspace](https://diggibyte.databricks.com/?o=7474644116043573) with your Diggibyte account. You need permission to create schemas in the `krishna_bhandari` catalog.
2. In **Workspace**, open your user folder and select **Import**. Choose [00_setup.sql](./notebooks/00_setup.sql).
3. Open the imported notebook, select the **krishna_bhandari** SQL warehouse (serverless, 2X-Small), and select **Run all**.
4. Check that the last cell returns four rows: `bronze`, `gold`, `monitoring`, `silver`. Rerunning the notebook should return the same four names.

Setup creates only missing schemas. It does not replace data or call AI models. No local packages or personal access token are required.

## Proposed data flow

| Schema | Responsibility |
| --- | --- |
| `bronze` | Retain original invoice text and work order JSON with source IDs and arrival times. |
| `silver` | Extract invoice fields with AI, check duplicates and freshness, match work orders and separate exceptions. |
| `gold` | Publish a searchable index of validated invoices and business metrics. |
| `monitoring` | Record run status, reconciliation counts, anomaly scores, AI explanations and review actions. |

For the demo, process a valid invoice first, then inject the over-limit invoice. Show the SQL rule that held it, the AI explanation and a simulated review action. Retry the batch and verify the valid invoice appears only once in Gold.

Use only synthetic or approved samples and keep all data in `krishna_bhandari`. Never commit credentials. Export the submission before **3:30 PM IST on 19 December 2026**. See [what to submit](./REQUIREMENTS.md#what-to-submit).
