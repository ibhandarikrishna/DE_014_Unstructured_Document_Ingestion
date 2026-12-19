# CivicGuard AI: architecture, data flow and folder structure

**Problem (DE-014):** A public services department receives contractor invoices as free text and approved work orders as JSON. Teams cannot tell a transient technical failure from a bad document or a missing dependency. They also cannot prove that every received document was either published or held.

**Answer:** One Databricks SQL lakehouse in catalog `krishna_bhandari`. **SQL detects, statistics scores, AI explains, a human decides.** Every invoice receipt ends in exactly one disposition: `PUBLISHED`, `HELD`, `DUPLICATE` or `RETRY_PENDING`.

## 1. End-to-end data flow

```mermaid
flowchart LR
  subgraph SRC["Sources: synthetic, dataset/inputs"]
    INV["Contractor invoices<br/>free text, pipe-delimited<br/>invoices_*.txt"]
    WO["Approved work orders<br/>JSON lines<br/>work_orders_*.jsonl"]
  end

  subgraph BRZ["BRONZE: raw evidence, append-only"]
    VOL[("Volume bronze.landing<br/>01_stage_to_volume.py")]
    RD[("bronze.raw_documents")]
    RW[("bronze.raw_work_orders")]
  end

  subgraph SLV["SILVER: extract, validate, score"]
    EX[("silver.extracted_invoices<br/>03 ai_extract, cached by payload hash")]
    WOS[("silver.work_orders<br/>04 schema check")]
    VAL[("silver.validated_invoices<br/>04 rules: completeness, validity,<br/>match, uniqueness, freshness")]
    SC[("monitoring.invoice_risk_scores<br/>05 robust z vs frozen baseline")]
  end

  PUB{"06 one disposition<br/>per receipt"}

  subgraph GLD["GOLD: trusted output"]
    GT[("gold.trusted_invoices<br/>PUBLISHED")]
    BM[["gold.business_metrics<br/>gold.batch_certification"]]
  end

  QR[("silver.quarantine_records<br/>HELD")]
  DR["DUPLICATE / RETRY_PENDING<br/>recorded in Silver, never published"]

  subgraph INT["INTELLIGENCE and OPERATIONS"]
    AI[("monitoring.ai_incident_summary<br/>07 Claude Haiku, HELD only")]
    WL[["monitoring.exception_worklist<br/>10 owner, next action, deadline, priority"]]
    LOG[("monitoring.pipeline_runs<br/>monitoring.data_quality_logs")]
  end

  subgraph USE["CONSUMERS"]
    DASH["AI/BI dashboard<br/>CivicGuard AI - Operations"]
    REV["08_review.sql<br/>inspect evidence"]
    AH[("monitoring.approval_history<br/>simulated, dry_run = true")]
  end

  subgraph TST["TEST ONLY"]
    KEY["dataset/answer_key<br/>expected_results.csv"]
    T09["09_test_evidence.sql<br/>acceptance asserts"]
    EVAL[("monitoring.anomaly_evaluation<br/>aggregate counts only")]
  end

  INV --> VOL
  WO --> VOL
  VOL -->|"02 MERGE on feed + source_id + payload_hash"| RD
  VOL --> RW
  RD --> EX
  RW --> WOS
  EX --> VAL
  WOS --> VAL
  VAL --> SC
  VAL --> PUB
  SC --> PUB
  PUB -->|PUBLISHED| GT
  PUB -->|HELD| QR
  PUB --> DR
  GT --> BM
  QR --> AI
  QR --> WL
  BM --> DASH
  WL --> DASH
  AI --> DASH
  LOG --> DASH
  QR --> REV
  AI --> REV
  REV -->|"SIMULATE_HOLD / SIMULATE_REPROCESS_REQUEST"| AH
  BRZ -.->|run log| LOG
  SLV -.->|run log + rule results| LOG
  GLD -.->|run log| LOG
  KEY --> T09
  GT --> T09
  QR --> T09
  T09 --> EVAL
  EVAL --> DASH
```

| Layer | Responsibility | Notebooks |
|---|---|---|
| Bronze | Land both feeds unchanged; keep every raw receipt with payload hash, event and arrival time and run ID. Replays add only a run-log row. | `01`, `02` |
| Silver | Extract invoice fields with AI (verbatim totals, never guessed), parse JSON against the expected schema, apply data-quality rules, score amounts statistically. | `03`, `04`, `05` |
| Gold | Publish only receipts that passed every rule; hold the rest in quarantine; reconcile received = published + held + duplicate + retry pending. | `06` |
| Intelligence | Explain each held receipt from stored evidence only; route each exception to one owner with a transparent priority. | `07`, `10` |
| Operations | Install the dashboard views, inspect one receipt and record a simulated action. | `08_operations`, `08_review` |
| Test | Compare every receipt with the answer key and save aggregate anomaly metrics. | `09` |

## 2. Controlled faults: detection and response

```mermaid
flowchart LR
  F["Fault batch<br/>300 receipts:<br/>290 valid + 10 injected"] --> R{"Silver rules<br/>+ robust z"}
  R -->|"TECHNICAL<br/>AI_EXTRACTION_FAILED"| T["RETRY_PENDING<br/>retry only that receipt"]
  R -->|"SOURCE DATA<br/>MISSING_TOTAL, INVALID_TOTAL,<br/>CONTRACTOR_MISMATCH"| S["HELD<br/>contractor / finance"]
  R -->|"DEPENDENCY<br/>WORK_ORDER_NOT_FOUND,<br/>SCHEMA_DRIFT"| D["HELD<br/>work-order feed team"]
  R -->|"JUDGEMENT<br/>OVER_LIMIT, AMOUNT_ANOMALY,<br/>LATE_ARRIVAL"| J["HELD<br/>finance reviewer"]
  R -->|"UNIQUENESS<br/>DUPLICATE_INVOICE"| U["DUPLICATE<br/>recorded, never paid twice"]
  R -->|"all rules pass"| P["PUBLISHED<br/>gold.trusted_invoices"]
  S --> X["AI explanation from evidence<br/>+ simulated reviewer action"]
  D --> X
  J --> X
```

| Injected case | Detected by | Outcome | Response |
|---|---|---|---|
| `INV-501`: INR 90,000 against WO-101's INR 10,000 | `OVER_LIMIT` + `AMOUNT_ANOMALY` (z = 109.27) | HELD, INR 80,000 excess under review | Check for an approved amendment |
| `INV-502`: INR 15,000, within approval | `AMOUNT_ANOMALY` (z = 8.09) | HELD | Ask for supporting documents |
| `INV-503` / `INV-504`: missing / `INR 9O,OOO` total | `MISSING_TOTAL` / `INVALID_TOTAL` | HELD, not scored | Request a corrected invoice; never guess |
| `INV-505`: 50 hours late | `LATE_ARRIVAL` | HELD | Confirm the late submission |
| `INV-506`: references `WO-999` | `WORK_ORDER_NOT_FOUND` | HELD | Check the work-order feed |
| `INV-507`: different contractor | `CONTRACTOR_MISMATCH` | HELD | Confirm who did the work |
| `INV-508`: `WO-108` uses `sanctioned_amount` | `SCHEMA_DRIFT` | HELD | Fix the feed contract |
| `INV-439`, `INV-440` resent | `DUPLICATE_INVOICE` | DUPLICATE | None; original kept |
| `DOC-042`: simulated AI timeout | `AI_EXTRACTION_FAILED` | RETRY_PENDING, then retried once; ends HELD as `INV-502` | Retry only that payload |

Result: **600 received = 590 published + 8 held + 2 duplicates + 0 retry pending, 0 unaccounted.** Replaying the fault batch adds run-log rows only: no receipts, Gold rows, exceptions or AI calls.

## 3. Folder structure

```text
DE_014_Unstructured_Document_Ingestion/
├── README.md                     Setup, run order, dashboard guide, review and test steps
├── CLAUDE.md                     Agent instructions (Claude Code)
├── databricks.yml                Bundle: setup, Bronze and Silver/Gold jobs, dashboard
├── .github/
│   └── copilot-instructions.md   Agent instructions (GitHub Copilot)
├── .claude/skills/               Project skills shared by both agents, one per stage
│   ├── civicguard-conventions/   Names, rules, dispositions, budget (read first)
│   ├── dataset-and-answer-key/   Files, batches, injected faults
│   ├── bronze-ingestion/         02
│   ├── ai-document-extraction/   03
│   ├── silver-quality-gates/     04, 06
│   ├── invoice-anomaly-scoring/  05
│   ├── grounded-incident-explainer/ 07
│   ├── ops-dashboard-and-review/ 08 + dashboard
│   └── hackathon-submission/     09 + submission pack
├── dataset/
│   ├── inputs/                   Synthetic sources, never modified (300 records each)
│   │   ├── invoices_initial.txt      history (200) + clean (100) invoice text
│   │   ├── invoices_fault.txt        fault batch: 290 valid + 10 injected
│   │   ├── work_orders_initial.jsonl
│   │   └── work_orders_fault.jsonl   includes WO-108 schema drift
│   └── answer_key/
│       └── expected_results.csv  Test only; read only by 09, never synced to the landing volume
├── notebooks/                    Run in this order (see README)
│   ├── 00_setup.sql              Schemas and run log
│   ├── 01_stage_to_volume.py     Copy inputs to the landing volume (verified, no overwrite)
│   ├── 02_bronze_ingestion.sql   Append-only raw receipts, replay-safe MERGE
│   ├── 03_ai_extraction.sql      ai_extract with cache, retry and simulated timeout
│   ├── 04_silver_validation.sql  Schema, completeness, validity, match, duplicates, freshness
│   ├── 05_anomaly_detection.sql  Frozen baseline (median, MAD) and robust z
│   ├── 06_gold_publish.sql       One disposition, Gold, quarantine, reconciliation
│   ├── 07_ai_investigation.sql   Evidence-grounded explanation for HELD receipts
│   ├── 08_operations.sql         Dashboard views, approval and evaluation tables
│   ├── 08_review.sql             Reviewer interface: inspect and simulate an action
│   ├── 09_test_evidence.sql      Acceptance tests against the answer key
│   └── 10_operating_model.sql    Rule catalogue, owner worklist, batch certification
├── dashboards/
│   └── civicguard_operations.lvdash.json  AI/BI dashboard (7 pages)
└── docs/
    ├── REQUIREMENTS.md           Organisers' brief
    ├── PLAN.md                   Design, rules, demo plan (source of truth)
    ├── architecture-and-data-flow-2026-12-19.md  This file
    ├── fde-discovery-and-rollout-2026-12-19.md   Ownership model and rollout
    └── evidence/                 Measured results, review report, demo script
```
