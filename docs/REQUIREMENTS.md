# DE-014: Unstructured Document Ingestion – Public Services Edition 14

**Primary domain:** DATA ENGINEERING  
**Industry:** Public Services  
**Effort mix:** DATA ENGINEERING: 55% | DATA SCIENCE: 15% | DATA ANALYTICS & BI: 15% | DEVELOPMENT: 15%

## Business scenario

A Public Services enterprise depends on timely, consistent information to run daily operations, serve customers and meet regulatory or contractual commitments. Its information is distributed across its ERP or CRM platform, operational applications, partner feeds, event streams and controlled file exchanges. Teams currently resolve issues through manual checks, spreadsheets and fragmented alerts. This creates delayed decisions, repeated investigation and uncertainty about whether published data can be trusted.

The organisation wants to improve how it extract, validate and index information from operational documents. The solution must work across a realistic lakehouse pattern, preserve source traceability and make operational status visible to both engineers and business consumers. A small but representative dataset should include normal records, late arrivals, duplicates, malformed values and at least one evolving source condition.

The scenario reflects a practical enterprise challenge rather than a toy transformation: a technically successful pipeline is not sufficient unless the resulting data is reliable, explainable and usable by downstream teams. The assigned participant should make reasonable assumptions explicit and keep the implementation small enough to complete and validate during the event. Use synthetic or approved sample data only; do not expose customer, employee or confidential production information.

## Problem statement

Design a working solution for the Public Services enterprise that addresses extract, validate and index information from operational documents. The current process has limited visibility into failures and data defects, and teams cannot consistently distinguish a transient technical issue from a source-data problem or a downstream dependency.

Build a repeatable ingestion and transformation path with clear Bronze, Silver and Gold responsibilities, incremental processing and explicit data-quality rules. Include the relevant intelligence layer: use statistical or machine-learning techniques to score anomalies, predict risk or prioritise exceptions, and use an AI capability to summarise evidence and suggest a next action.

The solution must retain raw evidence, avoid silent data loss, handle retries safely and show which records or datasets were affected. Where an automated action could change or delete data, require a controlled approval or demonstrate it in a safe test mode. The objective is a demonstrable minimum viable platform with measurable reliability and operational value. The assigned participant should make reasonable assumptions explicit and keep the implementation small enough to complete and validate during the event. Use synthetic or approved sample data only; do not expose customer, employee or confidential production information.

## What you need to build

Build an end-to-end lakehouse prototype for the Public Services enterprise. Implement source ingestion from at least two representative formats or feeds, persist raw data, apply validated transformations and publish a curated Gold output. Add metadata-driven configuration or reusable functions where appropriate, plus checks for schema, completeness, uniqueness, freshness and reconciliation.

Implement a focused data-science component that detects anomalies or estimates operational risk; explain the inputs and show a simple evaluation or validation. Add a BI view showing pipeline health, data quality, affected records and business impact. Provide a lightweight application or operational interface to inspect an exception, view supporting evidence and trigger or approve a safe action. Include structured logs, error handling, run status and a concise AI-generated incident explanation grounded in actual run evidence.

Keep scope achievable in three hours: prioritise one complete happy path and one deliberately injected failure over broad but unfinished features. The assigned participant should make reasonable assumptions explicit and keep the implementation small enough to complete and validate during the event. Use synthetic or approved sample data only; do not expose customer, employee or confidential production information. A reviewer must be able to reproduce the main workflow from the submitted instructions and inspect the evidence behind the result.

## Expected output and demonstration criteria

Demonstrate a complete run using sample public services data, then introduce a controlled fault such as a schema change, duplicate batch, delayed file, invalid value or failed dependency that is relevant to the selected theme. Show the issue being detected, the affected data or pipeline being identified, and the proposed response.

Explain how the anomaly or risk score was produced and show the supporting metrics rather than presenting an unexplained AI answer. Demonstrate the curated output, reconciliation or quality result, operational dashboard and the application workflow. The reviewer should be able to trace a sample record from source to final output and see how retries, idempotency and audit evidence are handled.

Submit runnable code, setup instructions, sample data or data-generation scripts, a short architecture view, test evidence and a demo recording. Evaluation will focus on correctness, robustness, clarity of the 55% engineering component, meaningful cross-domain integration, responsible AI use and the business benefit demonstrated. The assigned participant should make reasonable assumptions explicit and keep the implementation small enough to complete and validate during the event. Use synthetic or approved sample data only; do not expose customer, employee or confidential production information.

## Your Databricks workspace

- **Workspace:** [https://diggibyte.databricks.com/?o=7474644116043573](https://diggibyte.databricks.com/?o=7474644116043573). Sign in with your Diggibyte account.
- **Your catalog:** `krishna_bhandari`. Only you and the organisers can use it. Keep all your data in it.
- **Your SQL warehouse:** `krishna_bhandari` (serverless, 2X-Small).
- **AI models:** Claude Opus 5.5 (`system.ai.claude-opus-5-5`), Claude Sonnet 5.5 (`system.ai.claude-sonnet-5-5`), Claude Haiku 5.5 (`system.ai.claude-haiku-5-5`), GPT-6.3 Astra (`system.ai.gpt-6-3-astra`), GPT-6.2 Sol (`system.ai.gpt-6-2-sol`). Call a model by the name in brackets. From tools outside the workspace, use the address `https://dbc-a1adf718-02a7.cloud.databricks.com/ai-gateway/mlflow/v1` with a personal access token that has the `ai-gateway` scope.
- **Embedding models:** `system.ai.bge-large-en`, `system.ai.gte-large-en`, `system.ai.qwen3-embedding-0-6b`.
- **AI functions:** all AI functions in SQL, for example `ai_classify`, `ai_extract`, `ai_summarize`, `ai_parse_document`.
- **MCP services:** all MCP services in `system.ai`, for example `genie_one_mcp`, `web_search`, `dbsql`, `github`, `slack`, `microsoft_365`.
- **AI budget:** 40 USD per person, covering all model calls, AI functions and Genie together. AI usage is blocked for you once you reach it, so plan your usage.
- **Access ends at 3:30 PM IST today.** Export your code and anything else you need for your submission before then.

## What to submit

- **Codebase:** complete source code with a short README, setup steps and dependencies.
- **Demo video:** a short walkthrough of the problem, the solution flow and the key outcome.
- **Presentation:** a concise deck covering the problem, approach, architecture, result and limitations.

Use synthetic or approved sample data only. If something in the workspace does not work, reply to this email: the organisers are in copy.