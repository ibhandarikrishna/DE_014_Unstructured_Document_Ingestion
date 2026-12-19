# CivicGuard AI: Checking municipal repair bills against approved work

**DE-014: Unstructured Document Ingestion – Public Services**

We are building a tool that helps a municipal finance team answer three questions: **Which bills match what the city approved? Which need a person to investigate? Did we account for every bill we received?**

## What problem are we solving?

Before a streetlight repair, the city issues a **work order**. It names the contractor, describes the job and sets a spending limit. After the repair, the contractor sends an **invoice** asking for payment.

The two documents arrive separately. The city's system stores the approved amount in a named field. Contractors write bills in different ways: one says "total due", another says "please remit", and a third lists labour and materials before the total. A clerk has to find the right figure, look up the matching order and check whether the bill has already been submitted.

Consider two bills from the **same contractor**, ABC Electricals, in our [sample data](../dataset/):

| Repair | What the city approved | What the contractor billed | What finance should see |
|---|---|---|---|
| Lake Road | `WO-031`: up to ₹10,000 | `INV-431`: ₹8,000 | Include ₹8,000 once in the trusted report. |
| Clock Tower | `WO-101`: up to ₹10,000 | `INV-501`: ₹90,000 | Keep the bill out of the report. Show **₹80,000 over the limit** for review. |

Both bills have a contractor, an order number and a readable total. Simply copying the numbers into a spreadsheet would make both look complete. **The problem becomes visible only when we compare each bill with its own approval.**

## How will CivicGuard resolve it?

Follow the Clock Tower bill from arrival to review:

1. **Keep the originals.** Save the [contractor's invoice](../dataset/inputs/invoices_fault.txt) and the [city's work order](../dataset/inputs/work_orders_fault.jsonl) unchanged. A reviewer can always check what each party actually supplied.
2. **Use AI to read the bill.** The text says "Labour: INR 30,000. Materials: INR 60,000. Total amount due: INR 90,000." AI must pick out `INV-501`, `WO-101`, ABC Electricals and the **₹90,000 total**, not either line item.
3. **Use SQL to check the facts.** Look up `WO-101`, confirm the contractor and currency match, and compare the bill with the approved limit. The calculation is ₹90,000 − ₹10,000 = **₹80,000 excess under review**. The city does not need to rely on an AI judgement for this calculation.
4. **Check whether the amount is unusual.** The middle amount for 200 comparable past repairs is ₹9,000. This check also catches a different case: `INV-502` is within its ₹20,000 limit, but ₹15,000 is unusually high for this work. It needs a second look, but adds nothing to the excess.
5. **Give the reviewer a specific next step.** Show the two Clock Tower documents side by side. AI explains the discrepancy and suggests checking for an approved increase to the work order. The reviewer can record a simulated hold or request another check. The tool never authorises a payment.

## What changes for the team?

**Finance** gets a searchable report of bills that passed and a separate list of bills to investigate. A hold means "check the evidence", not "fraud". The ₹80,000 is an amount to investigate, not a claim of money saved.

**Operations** can tell what to do when a bill is missing from the report. If the total is blank, request a corrected invoice. If the order is missing, check the city's order feed. If the AI service timed out, retry that bill without asking the contractor to resend it.

**How we will prove it works:** We expect **600 invoice submissions = 590 in the report + 8 held for review + 2 repeat submissions**. That accounts for every submission after retries finish. Running the same files again must not add another bill or double the ₹80,000.

**What exists today:** The [sample files](../dataset/), [schema setup](../notebooks/00_setup.sql), Bronze job and [Silver and Gold job](../README.md#run-silver-and-gold) are ready. Full-dataset figures above are test targets, not live results.

**Scope:** One invoice per approved work order, INR only, no instalments. The synthetic examples cover streetlight maintenance in the Electricity department.

## How will we build it?

In Databricks, we will keep three versions of the information: **Bronze** is what we received, **Silver** is what we read and checked, and **Gold** is what finance can use for reporting. We keep held bills separately for investigation.

```text
   Invoice Documents         Work Orders
       (Text)                   (JSON)
          │                       │
          └───────────┬───────────┘
                      ▼
              BRONZE LAYER
           Original raw documents
                      │
                      ▼
              AI EXTRACTION
        ai_extract on invoice text
                      │
                      ▼
              SILVER LAYER
          JSON schema checks
          Cleaning and validation
          Duplicate detection
          Work order matching
                      │
                      ▼
             ANOMALY DETECTION
               Risk scoring
                      │
             ┌────────┴────────┐
             ▼                 ▼
         GOLD LAYER       QUARANTINE
        Valid records     Held invoices
             │                 │
             ▼                 ▼
        BI Dashboard      AI Explanation
                          Human Approval (simulated)

   Monitoring: run status, rule results, lineage and audit history
```

### Use the supplied dataset

Follow the [Bronze job instructions](../README.md#run-bronze-ingestion). The bundle deploys the four inputs to the workspace. The job stages the initial file pair for `history` and `clean`, and the separate `fault` pair only when run for `fault`. Reuse the same files and source IDs for replay tests.

The invoice text includes itemised bills, emails and payment requests. Each receipt carries `source_id`, `batch_id`, `event_time` and `arrival_time`. Extract invoice fields only from `document_text`. Parse work orders with SQL, not AI.

| Batch | Invoice receipts | JSON orders | Purpose |
|---|---:|---:|---|
| `history` | 200 | 200 | Valid streetlight maintenance invoices for the statistical baseline |
| `clean` | 100 | 100 | New valid invoices to prove incremental publishing and evaluate false positives |
| `fault` | 300 | 300 | Mix 290 valid invoices with 8 holds and 2 duplicates after the clean run |
| **Total** | **600** | **600** | Reconcile the two feeds separately |

The [answer key](../dataset/answer_key/expected_results.csv) has one row per invoice receipt: expected fields, disposition, rule codes and anomaly label where applicable. Only the test notebook may read it. Never use labels in prompts, validation, scoring or publication decisions.

### Bronze — Store everything

Store original documents without modifying them.

Even if a document is invalid, we retain it for investigation and auditing.

Read the pipe-delimited invoice file into `raw_documents` and keep each JSON line intact in `raw_work_orders`. Preserve the source file, receipt metadata, payload hash, ingestion time and first run ID.

- **Same source, same content:** An insert-only Delta `MERGE` on `(feed, source_id, payload_hash)` skips the replay.
- **Same source, changed content:** Retain a new raw version for review. Never overwrite the earlier evidence.
- **New source, same invoice:** Keep the new receipt. Silver decides whether it is a business duplicate.

### Silver — Extract and validate

Convert unstructured documents into structured records using AI.

| Invoice ID | Work order | Amount | Approved | Status after validation and scoring |
|---|---|---:|---:|---|
| INV-431 | WO-031 | ₹8,000 | ₹10,000 | Passed |
| INV-501 | WO-101 | ₹90,000 | ₹10,000 | Held: over limit and statistically unusual |
| INV-502 | WO-102 | ₹15,000 | ₹20,000 | Held: statistically unusual only |
| INV-503 | WO-103 | Missing | ₹9,500 | Held: missing total |

1. **Schema and completeness:** Check required JSON keys, invoice and order IDs, contractor, date, currency and total. Preserve the original amount text, verify it against the document and use `TRY_CAST` to a positive `DECIMAL(18,2)` after validating the format. Never replace missing or invalid values with zero.
2. **Uniqueness:** Keep the first valid invoice for each normalised contractor and invoice ID. Link later receipts to it, both within a batch and across batches.
3. **Freshness:** Flag `arrival_time - event_time > 24 hours`. Use source timestamps, not the notebook clock.
4. **Matching:** Left join to all orders received so far so that an unmatched invoice stays visible. Require an approved order with matching contractor and currency before comparing amounts.

### Gold — Publish trusted information

Only validated records become available for business reporting.

We will also make documents searchable using invoice ID, contractor, department and work order.

Use `MERGE` to publish each accepted business key once to `trusted_invoices`. A search for `INV-431` should lead back to both the invoice (`DOC-031`) and its approval (`ORD-031`), including the exact payload versions used.

### Quarantine — Investigate problems

Invalid records are stored separately with the reason for failure, original evidence and recommended action.

Nothing is silently deleted.

Keep every failed rule but assign one outcome per receipt, in this order: `RETRY_PENDING` for a technical failure, `DUPLICATE` for a repeat of an accepted invoice, `HELD` for other failed checks, otherwise `PUBLISHED`. Two failures on `INV-501` produce **one** held invoice in `quarantine_records`.

### How do we recover from a failed run?

Give each attempt a new run ID. Log each stage's status, start and end times, new and replayed counts, affected IDs, error category and retry outcome in `pipeline_runs`. Record rule results in `data_quality_logs`.

A missing total needs a corrected document. A missing order needs the other feed. An AI timeout needs a retry. Resume unfinished work even if the receipt is already in Bronze. Never report a failed stage as successful.

## Where exactly will we leverage AI?

AI has two jobs: read invoices written in different styles and explain why a bill needs attention. SQL reads the structured work orders, checks the amounts and calculates the statistical score.

- **Extraction:** Smoke-test [ai_extract](https://docs.databricks.com/aws/en/sql/language-manual/functions/ai_extract) on one itemised invoice. Request invoice ID, work order ID, contractor, invoice date, currency and the verbatim total. If version 2.1 is supported, enable citations and confidence scores and show the source span for the total. Inspect errors and missing fields explicitly.
- **Cost control:** Start with one document and use `LIMIT 3` for development. Check observed spend before scaling to 600 receipts. Skip successful extractions by `(payload_hash, extraction_version)` and existing explanations by `(source_id, evidence_hash, prompt_version)` before calling AI. Dashboard refreshes read saved results.
- **Investigation:** Verify `ai_query()` with the assigned `system.ai.claude-haiku-5-5` model. Pass only the affected IDs, failed rules, SQL-calculated amounts, score and run evidence. Ask for a short explanation and one next action. Save the model, prompt version, evidence and response. If unavailable, show the error and SQL evidence, not a fabricated AI summary.

### Example AI-generated explanation

Illustrative wording for the demo, not a recorded model response:

> **High-risk invoice detected**
>
> Invoice INV-501 submitted by ABC Electricals exceeds the approved work order amount by ₹80,000.
>
> The submitted amount is nine times the approved amount.
>
> **Recommended action:** Hold the invoice and request supporting documentation from the contractor before further processing.

The important distinction is that **SQL detects the financial violation, AI explains it, and a human makes the final decision.**

AI cannot approve payments, change amounts or override rules. The reviewer can check whether an approved amendment exists.

## How will we handle Data Science?

We don't need to train a complicated machine-learning model.

We can use statistical anomaly detection.

For example, suppose historical invoices for similar streetlight repairs have these amounts:

```text
₹8,000
₹9,000
₹10,000
₹9,500
₹8,500
```

Now a new invoice arrives for **₹90,000**. It looks unusual, but how unusual? And what if an invoice is unusual *without* exceeding its approved limit?

Use only the 200 validated historical invoices for comparable work. Freeze this baseline before scoring the new batches so that a large new claim cannot shift the benchmark. The median is ₹9,000 and the median absolute deviation (MAD) is ₹500.

```text
MAD = median(abs(historical_amount - historical_median))
robust_z = 0.6745 * (invoice_amount - historical_median) / MAD
flag for review when abs(robust_z) > 3.5
```

| New amount | Approved | Robust Z-score | Decision |
|---:|---:|---:|---|
| ₹10,000 | ₹10,000 | 1.35 | Publish if all other rules pass |
| ₹15,000 | ₹20,000 | 8.09 | Statistical review only |
| ₹90,000 | ₹10,000 | 109.27 | Over limit and statistically unusual; count once |

If fewer than five comparable observations exist, MAD is zero or the amount is invalid, record `NOT_SCORED` with a reason. Continue deterministic checks. Do not treat an unavailable score as proof of normality.

We will validate it against deliberately injected anomalies and measure how many abnormal and normal invoices it correctly identifies.

Evaluate only the **392 labelled cases**: 100 clean invoices, 290 normal invoices from the fault batch and two amount anomalies. Exclude history and blank labels. Report the confusion matrix, precision, recall and any unscored cases. Compare extracted IDs and totals with the answer key as a separate accuracy check. Two positive examples from one type of repair cannot establish performance across departments.

This makes our solution explainable rather than relying on an arbitrary AI-generated risk score.

## What failures should we demonstrate?

Use the supplied synthetic files for the business cases. Simulate the technical failure separately so that we can show recovery without corrupting any input.

| Scenario | Example | Expected behaviour |
|---|---|---|
| Valid invoice | `INV-431` | Publish to Gold once |
| Excessive invoice amount | `INV-501` | Hold: `OVER_LIMIT` and `AMOUNT_ANOMALY` |
| Unusual amount within approval | `INV-502` | Hold: `AMOUNT_ANOMALY` only, no excess |
| Missing invoice amount | `INV-503` | Quarantine: `MISSING_TOTAL` |
| Malformed invoice amount | `INV-504`, `INR 9O,OOO` with letters | Quarantine: `INVALID_TOTAL`, never guess |
| Late-arriving document | `INV-505`, over 24 hours late | Flag `LATE_ARRIVAL` |
| Missing work order | `INV-506` references `WO-999` | Hold: `WORK_ORDER_NOT_FOUND` |
| Contractor mismatch | `INV-507` and `WO-107` | Hold: `CONTRACTOR_MISMATCH` |
| Changed source field | `WO-108` uses `sanctioned_amount` instead of `approved_amount` | Preserve JSON, flag `SCHEMA_DRIFT` and hold `INV-508` |
| Duplicate invoice | `INV-439` and `INV-440` resent under new source IDs | Record `DUPLICATE_INVOICE` twice, no new Gold rows |
| AI service temporarily unavailable | Simulate one failed extraction | Log `AI_EXTRACTION_FAILED`, mark `RETRY_PENDING` and retry only that receipt |

The two duplicates refer to earlier orders and one order reference is deliberately absent, so three supplied orders have no invoice. Reconcile the order feed separately: **600 received = 599 conforming orders + one schema exception**.

Our main live demonstration will focus on the excessive invoice amount.

Show `INV-502` alongside it. A simple comparison with the approved amount would miss this second case. That is what the statistical check adds.

## Operations dashboard

Refresh the [three-page operations dashboard](../README.md#operations-dashboard) before and after adding the fault files. These are the expected cumulative values; see [measured results](./evidence/test-evidence-2026-12-19.md) for the live run.

| KPI | After clean | After fault |
|---|---:|---:|
| Invoice documents received | 300 | 600 |
| Successfully published to Gold | 300 | 590 |
| Quarantined for review | 0 | 8 |
| Data quality score (published / received) | 100% | 98.33% |
| Duplicate invoices | 0 | 2 |
| High-risk invoices flagged by the amount score | 0 | 2 |
| Excess amount under review | ₹0 | ₹80,000 |
| Unaccounted receipts | 0 | 0 |

- **For engineers:** Show run status, duration, incoming counts and failures by rule. Drill into late arrivals, missing dependencies and pending retries by source ID.
- **For finance:** Plot invoiced versus approved amounts. Show the contractor, failed checks, score, excess and recommended action for each exception.

Calculate excess once per unique matched invoice with valid amounts using `greatest(invoice_amount - approved_amount, 0)`. Never sum failed-rule rows. Otherwise the two flags on `INV-501` would incorrectly turn ₹80,000 into ₹1,60,000.

**Row fixes & review:** 21 distinct invoices showed an issue. Silver corrected 12 fields on 11 invoices that reached Gold. Of the 10 remaining outside Gold, two were duplicates and eight need review. The recovered extraction for `DOC-042` is one of those eight, not a ninth case.

The reviewer can select an invoice, inspect the original document, see the validation failure, read the AI explanation and trigger a safe reprocessing simulation.

### What does the reviewer actually do?

1. Select `INV-501` in a parameterised SQL notebook. Display the original invoice and order alongside the extracted total, rule results, score and AI explanation.
2. Choose to keep the invoice on hold or request reprocessing, enter a reason and confirm the **simulation**.
3. Append the actor, timestamp, run ID, receipt ID, action, reason, projected affected rows and `dry_run = true` to `approval_history`. Verify that only this audit entry was added. No source change, Gold release or payment is allowed.

## How we think about it as Forward Deployed Engineers

A working pipeline is not the deliverable. The customer's pain, in the brief's own words, is that teams *cannot tell a technical glitch from a bad document or a missing dependency*. That is an **ownership** problem, so we designed the operating model first. Full reasoning: [FDE discovery and rollout](./fde-discovery-and-rollout-2026-12-19.md).

| FDE question | Our answer | Built in |
|---|---|---|
| Who must act on each exception? | Every rule has an owner, next action and deadline, held as configuration | `monitoring.rule_catalog` |
| What should a reviewer do first? | One queue per owner, sorted by a transparent priority score (severity, unusualness, money, overdue) | `monitoring.exception_worklist` |
| Can downstream teams trust today's data? | One verdict per batch: certified only with zero unaccounted receipts and zero pending retries | `gold.batch_certification` |
| How do we prove value? | Straight-through rate (590/600), ₹80,000 under review counted once, workload by owner | Dashboard and [10_operating_model.sql](../notebooks/10_operating_model.sql) |
| How would this be adopted? | Discovery, 2–4 weeks in shadow mode next to the clerks, then assisted mode, then production | [Rollout plan](./fde-discovery-and-rollout-2026-12-19.md#8-how-we-would-roll-this-out-for-real) |

Expected routing of the 8 held bills: contractor 2 (missing and invalid totals), work-order feed team 2 (missing order, schema drift), finance reviewer 4 (over limit, unusual amount, contractor mismatch, late arrival).

## How do we maximise our evaluation score?

The [organisers' brief](./REQUIREMENTS.md) explicitly mentions the effort distribution.

| Component | Weight | What we will demonstrate |
|---|---:|---|
| Data Engineering | **55%** | Bronze, Silver, Gold, ingestion, validation, incremental processing, audit logs |
| Data Science | 15% | Anomaly detection and evaluation |
| Analytics & BI | 15% | Operational dashboard and business impact |
| Development | 15% | Exception investigation and approval interface |

**Do not spend most of the hackathon building a chatbot or a fancy UI.** Data Engineering is your biggest scoring opportunity.

Prove that `INV-431` reaches Gold exactly once and `INV-501` never reaches it, even after a retry. Finish the text and JSON workflow first. PDF parsing, classification, embeddings, a chatbot and a custom app are stretch goals, not dependencies.

## Your Databricks setup

| Resource | What to use |
|---|---|
| [Databricks workspace](https://diggibyte.databricks.com/?o=7474644116043573) | Sign in with your Diggibyte account |
| [krishna_bhandari catalog](https://diggibyte.databricks.com/explore/data/krishna_bhandari?o=7474644116043573) | All synthetic inputs, Delta tables and outputs |
| [krishna_bhandari SQL warehouse](https://diggibyte.databricks.com/sql/warehouses/f7eff54c4bffb02f?o=7474644116043573) | Run the SQL notebooks and dashboard |
| Warehouse type | Serverless 2X-Small |
| AI budget | **$40** shared across model calls, AI functions and Genie. Check usage before scaling up or retrying. |
| Access deadline | **3:30 PM IST, 19 December 2026**. Target export by **3:00 PM IST**. |

Our proposed catalog structure is:

```text
krishna_bhandari
│
├── bronze
│   ├── raw_documents
│   └── raw_work_orders
│
├── silver
│   ├── extracted_invoices
│   ├── work_orders
│   ├── validated_invoices
│   └── quarantine_records
│
├── gold
│   ├── trusted_invoices
│   └── business_metrics (view)
│
└── monitoring
    ├── pipeline_runs
    ├── data_quality_logs
    ├── anomaly_baseline
    ├── invoice_risk_scores
    ├── ai_incident_summary
    ├── approval_history
    └── test_answer_key (test notebook only)
```

Everything will remain inside your assigned catalog.

Keep risk scores in `monitoring` because they cover held invoices as well as trusted ones. The [setup notebook](../notebooks/00_setup.sql) creates the four schemas and run log. Use three-part names such as `krishna_bhandari.gold.trusted_invoices` in SQL.

### Notebook run order and acceptance tests

| Step | Deliverable |
|---|---|
| [00_setup.sql](../notebooks/00_setup.sql) | Create the four schemas if missing |
| [01_stage_to_volume.py](../notebooks/01_stage_to_volume.py) | Copy the selected input pair from the bundle workspace folder to the managed landing volume |
| `02_bronze_ingestion.sql` | Ingest the selected batch and track new versus replayed receipts |
| [03_ai_extraction.sql](../notebooks/03_ai_extraction.sql) | Extract fields once per distinct payload and save evidence |
| [04_silver_validation.sql](../notebooks/04_silver_validation.sql) | Validate, build business keys, match orders and record failures |
| [05_anomaly_detection.sql](../notebooks/05_anomaly_detection.sql) | Establish the historical baseline and score new invoices |
| [06_gold_publish.sql](../notebooks/06_gold_publish.sql) | Deduplicate against accepted invoices after scoring, publish trusted invoices, update exceptions and reconcile counts |
| [07_ai_investigation.sql](../notebooks/07_ai_investigation.sql) | Generate grounded incident summaries and next actions |
| [08_operations.sql](../notebooks/08_operations.sql) | Install reporting views and the simulation audit table |
| [10_operating_model.sql](../notebooks/10_operating_model.sql) | Install routing, repair summary and certification after 08 |
| [08_review.sql](../notebooks/08_review.sql) | Inspect evidence and confirm a simulated hold or reprocessing request |
| [09_test_evidence.sql](../notebooks/09_test_evidence.sql) | Compare actual outcomes with labels, evaluate scores and verify replay safety |

Run setup once. Run the Bronze job (01–02) then Silver and Gold (03–07) for `history`. Install 08 operations and 10, process `clean`, then trace `INV-431` to Gold. Process `fault` with the [retry simulation](../README.md#run-silver-and-gold). Inspect `INV-501` in 08 review, record a simulated action, replay `fault` and run 09.

| Checkpoint | Cumulative invoice receipts | In Gold | Held | Duplicates | Excess under review |
|---|---:|---:|---:|---:|---:|
| History | 200 | 200 | 0 | 0 | ₹0 |
| Clean batch | 300 | 300 | 0 | 0 | ₹0 |
| Fault batch | 600 | 590 | 8 | 2 | ₹80,000 |
| Replay same fault batch | 600 | 590 | 8 | 2 | ₹80,000 |

Reconcile `received = published + held + duplicate + retry_pending` by distinct receipt. Require **zero unaccounted receipts** and zero pending retries at completion.

**Two different tests prove recovery:**

- **Retry unfinished work:** Simulate a timeout on the first extraction attempt for `INV-502`. Show one pending receipt, then a successful second attempt for that receipt only. It should now be held for the statistical rule, not the timeout.
- **Replay completed work:** Rerun the same fault files. Show the new run log and zero new raw receipts, Gold rows, exception records or AI calls. The original review action and the ₹80,000 figure must be unchanged.

## Our three-hour execution plan

| Elapsed time | Activity |
|---|---|
| 0–20 min | Set up schemas, run the Bronze job for history and test AI on one document |
| 20–45 min | Ingest Bronze and verify incremental tracking |
| 45–75 min | Extract fields, validate Silver and check exception reasons |
| 75–95 min | Establish the baseline, publish Gold, reconcile the clean run and test replay |
| 95–115 min | Inject faults, score anomalies and generate the incident explanation |
| 115–140 min | Build the dashboard and simulated review workflow |
| 140–155 min | Verify fault handling, retries and audit history; save test evidence |
| 155–180 min | Finish instructions, deck, demo recording and export |

### Submission checklist

- [ ] Export runnable notebooks and the dashboard definition before workspace access ends.
- [ ] Include the [five dataset files](../dataset/), architecture diagram and [README](../README.md) with setup, dependencies and run order.
- [ ] Save actual reconciliation results, extraction accuracy, anomaly evaluation, retry logs and the simulated review audit entry.
- [ ] Record a short demo: `INV-431` in Gold → inject `INV-501` → inspect evidence → simulate review → replay and reconcile.
- [ ] Prepare a concise deck covering the problem, approach, architecture, results and limitations.

---

**My recommendation:** Let's build **CivicGuard AI** entirely within Databricks, using SQL, Delta tables and built-in AI functions first. We don't need to configure external APIs, personal access tokens or complicated infrastructure.

Our winning story should be:

> **We don't just extract information from documents. We verify whether that information can be trusted, identify financial risks, explain failures using AI and enable accountable human intervention.**

That is what makes this an enterprise-grade hackathon solution rather than a simple document extraction demo.
