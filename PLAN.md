# What exactly is your problem statement?

**DE-014: Unstructured Document Ingestion – Public Services**

Imagine a government department that receives thousands of documents every day:

- Contractor invoices
- Electricity and water bills
- Citizen complaints
- Maintenance reports
- Work orders

These documents arrive in different formats, such as PDFs, emails, CSVs and JSON files.

Currently, employees manually read these documents, extract information, validate it and update spreadsheets.

This creates problems:

- Duplicate invoices may get processed.
- Incorrect amounts may go unnoticed.
- Documents may arrive late.
- Important information may be missing.
- When a pipeline fails, nobody knows exactly what went wrong.

**Your challenge is to automate this entire process using Data Engineering and AI, while ensuring that the resulting data is trustworthy.**

You are not just building a document reader or chatbot. You are building an intelligent document-processing platform.

## My recommended solution

### CivicGuard AI — Intelligent Public Services Document Processing

Let's focus on **municipal contractor invoices and government work orders**.

This gives us a realistic business problem with measurable financial impact.

### Example

A municipal corporation approves a streetlight repair.

**Source 1 — Government work order (JSON)**

```json
{
  "work_order_id": "WO-101",
  "department": "Electricity",
  "approved_amount": 10000,
  "contractor": "ABC Electricals"
}
```

**Source 2 — Contractor invoice (unstructured document)**

> Invoice Number: INV-501\
> Contractor: ABC Electricals\
> Streetlight maintenance completed against work order WO-101.\
> Total amount payable: ₹90,000.

Notice the problem?

The government approved ₹10,000, but the contractor submitted an invoice for ₹90,000.

Our platform should automatically:

1. Read the invoice using AI.
2. Extract the relevant information.
3. Find the corresponding work order.
4. Detect the ₹80,000 discrepancy.
5. Hold the invoice for investigation.
6. Explain the issue using AI.
7. Allow an authorised person to review it.

That's our core demonstration.

## How will we build it?

We will follow the **Medallion Lakehouse Architecture** in Databricks.

```text
   Invoice Documents         Work Orders
    (Text / PDF)                (JSON)
          │                       │
          └───────────┬───────────┘
                      ▼
              BRONZE LAYER
           Original raw documents
                      │
                      ▼
              AI EXTRACTION
          ai_extract / ai_parse_document
                      │
                      ▼
              SILVER LAYER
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
        Valid records     Invalid records
             │                 │
             ▼                 ▼
        BI Dashboard      AI Explanation
                          Human Approval
```

### Bronze — Store everything

Store original documents without modifying them.

Even if a document is invalid, we retain it for investigation and auditing.

### Silver — Extract and validate

Convert unstructured documents into structured records using AI.

| Invoice ID | Work order | Amount | Approved | Status |
|---|---|---:|---:|---|
| INV-501 | WO-101 | ₹90,000 | ₹10,000 | Failed |
| INV-502 | WO-102 | ₹8,000 | ₹10,000 | Passed |
| INV-503 | WO-103 | ₹12,000 | ₹15,000 | Passed |

### Gold — Publish trusted information

Only validated records become available for business reporting.

We will also make documents searchable using invoice ID, contractor, department and work order.

### Quarantine — Investigate problems

Invalid records are stored separately with the reason for failure, original evidence and recommended action.

Nothing is silently deleted.

## Where exactly will we leverage AI?

This is where we can differentiate our solution.

| AI capability | Purpose | Databricks technology |
|---|---|---|
| Document parsing | Read PDF documents | `ai_parse_document()` |
| Information extraction | Extract invoice fields | `ai_extract()` |
| Classification | Identify document type | `ai_classify()` |
| Anomaly detection | Identify unusual invoice amounts | Statistical SQL / ML |
| Incident explanation | Explain failures in business language | `ai_query()` |
| Action recommendation | Suggest corrective actions | Claude Haiku 5.5 |

We will prioritise extraction, anomaly detection and incident explanation. The remaining capabilities can be added if time permits.

### Example AI-generated explanation

> **High-risk invoice detected**
>
> Invoice INV-501 submitted by ABC Electricals exceeds the approved work order amount by ₹80,000.
>
> The submitted amount is nine times the approved amount.
>
> **Recommended action:** Hold the invoice and request supporting documentation from the contractor before further processing.

The important distinction is that **SQL detects the financial violation, AI explains it, and a human makes the final decision.**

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
₹90,000  ← Abnormal
```

We can calculate a statistical anomaly score using the historical distribution of comparable invoices.

We will validate it against deliberately injected anomalies and measure how many abnormal and normal invoices it correctly identifies.

This makes our solution explainable rather than relying on an arbitrary AI-generated risk score.

## What failures should we demonstrate?

We will generate synthetic data covering the following scenarios.

| Scenario | Expected behaviour |
|---|---|
| Valid invoice | Publish to Gold |
| Duplicate invoice | Prevent double processing |
| Missing invoice amount | Quarantine |
| Excessive invoice amount | Flag as high risk |
| Late-arriving document | Flag freshness violation |
| Changed source field | Detect schema change |
| AI service temporarily unavailable | Log technical failure and allow retry |
| Missing work order | Flag dependency issue |

Our main live demonstration will focus on the excessive invoice amount.

## What will our dashboard look like?

An illustrative dashboard could show:

| KPI | Example value |
|---|---:|
| Documents received | 100 |
| Successfully processed | 90 |
| Quarantined | 10 |
| Data quality score | 90% |
| Duplicate invoices | 3 |
| High-risk invoices | 4 |
| Excess amount under review | ₹4,50,000 |

Below these metrics, we will provide an exception investigation interface.

The reviewer can select an invoice, inspect the original document, see the validation failure, read the AI explanation and trigger a safe reprocessing simulation.

## How do we maximise our evaluation score?

Your problem statement explicitly mentions the effort distribution.

| Component | Weight | What we will demonstrate |
|---|---:|---|
| Data Engineering | **55%** | Bronze, Silver, Gold, ingestion, validation, incremental processing, audit logs |
| Data Science | 15% | Anomaly detection and evaluation |
| Analytics & BI | 15% | Operational dashboard and business impact |
| Development | 15% | Exception investigation and approval interface |

**Do not spend most of the hackathon building a chatbot or a fancy UI.** Data Engineering is your biggest scoring opportunity.

## Your Databricks setup

I have successfully verified your signed-in Databricks workspace.

| Resource | Status |
|---|---|
| Databricks workspace | ✅ Accessible |
| [krishna_bhandari catalog](https://diggibyte.databricks.com/explore/data/krishna_bhandari?o=7474644116043573) | ✅ Available |
| [krishna_bhandari SQL warehouse](https://diggibyte.databricks.com/sql/warehouses/f7eff54c4bffb02f?o=7474644116043573) | ✅ Available, currently stopped |
| Warehouse type | Serverless 2X-Small |
| AI budget | $40, as per the email |
| Access deadline | 3:30 PM IST |

I haven't created any tables, started compute or consumed any AI budget.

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
│   ├── validated_invoices
│   └── quarantine_records
│
├── gold
│   ├── trusted_invoices
│   ├── invoice_risk_scores
│   └── business_metrics
│
└── monitoring
    ├── pipeline_runs
    ├── data_quality_logs
    ├── ai_incident_summary
    └── approval_history
```

Everything will remain inside your assigned catalog.

## Our three-hour execution plan

| Time | Activity |
|---|---|
| 0–20 min | Setup schemas and generate synthetic documents |
| 20–60 min | Bronze ingestion and AI extraction |
| 60–100 min | Silver validation, incremental processing and Gold |
| 100–120 min | Anomaly detection and AI incident explanation |
| 120–145 min | Dashboard and investigation interface |
| 145–165 min | Failure injection, retries and testing |
| 165–180 min | README, presentation, demo recording and export |

---

**My recommendation:** Let's build **CivicGuard AI** entirely within Databricks, using SQL, Delta tables and built-in AI functions first. We don't need to configure external APIs, personal access tokens or complicated infrastructure.

Our winning story should be:

> **We don't just extract information from documents. We verify whether that information can be trusted, identify financial risks, explain failures using AI and enable accountable human intervention.**

That is what makes this an enterprise-grade hackathon solution rather than a simple document extraction demo.
