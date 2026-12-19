# CivicGuard AI | What changed between receipt and publication

Measured on 19 December 2026 in `krishna_bhandari` using the supplied synthetic data. [Row fixes & review](https://diggibyte.databricks.com/dashboardsv3/01f1fb78bb4c194eb473c52f33aebfb2/published/pages/repairs?o=7474644116043573) shows the same counts. Refresh the dashboard after a run.

## Before and after

**21 invoices showed an issue. Silver corrected 11 and those reached Gold. Two repeats were blocked. Eight still need review.**

| Batch | Received | Had issues | Fixed to Gold | Outside Gold | Duplicate skips | Still open | Total in Gold |
|---|---:|---:|---:|---:|---:|---:|---:|
| History | 200 | 2 | 2 | 0 | 0 | 0 | 200 |
| Clean | 100 | 2 | 2 | 0 | 0 | 0 | 100 |
| Fault | 300 | 17 | 7 | 10 | 2 | 8 | 290 |
| **Total** | **600** | **21** | **11** | **10** | **2** | **8** | **590** |

```mermaid
flowchart LR
    A[600 receipts] --> B[579 without recorded issues]
    A --> C[21 with issues]
    B --> D[590 in Gold]
    C --> E[11 corrected invoices]
    E --> D
    C --> F[10 outside Gold]
    F --> G[2 duplicates blocked]
    F --> H[8 held for review]
    H --> I[4 finance]
    H --> J[2 contractor via AP]
    H --> K[2 work-order feed team]
```

`monitoring.repair_summary` reconstructs the affected population from recorded field changes, successful retries and non-published outcomes. It counts each `(source_id, payload_hash)` once. This is **not** a count of corrupt source documents. The 11 corrected receipts had extraction differences; the other 10 were the supplied exceptions. Corrections depend on model output and may vary on a fresh deployment.

### What SQL could fix

| Receipt | Before | Source-backed result | Outcome |
|---|---|---|---|
| DOC-308 | `INR8,400`, `17Dec2026` | `INR 8,400`, `17 Dec 2026` | Published, counted once |
| DOC-345 | `Net due INR 9,320 in 15 days` | `INR 9,320` | Published |
| DOC-351 | `Meadownline Electric` | `Meadowline Electric` from the invoice heading | Published |
| DOC-042 | Simulated extraction timeout | Attempt 2 read `INR 15,000` | Still held: robust z = 8.09 |
| DOC-044 | `INR 9O,OOO` in the original bill | No valid amount; no guessed digits | Held for a corrected invoice |

Ten totals, one date and one contractor field were corrected. The test found zero corrected values absent from the source. Neither raw documents nor stored AI responses were rewritten.

## Measured checkpoints

| Cumulative checkpoint | Received | Published | Held | Duplicate | Pending | Unaccounted | Excess under review (INR) |
|---|---:|---:|---:|---:|---:|---:|---:|
| History | 200 | 200 | 0 | 0 | 0 | 0 | 0 |
| Clean | 300 | 300 | 0 | 0 | 0 | 0 | 0 |
| Fault with simulated timeout | 600 | 590 | 7 | 2 | 1 | 0 | 80,000 |
| After retry | 600 | 590 | 8 | 2 | 0 | 0 | 80,000 |
| After simulation and replay | 600 | 590 | 8 | 2 | 0 | 0 | 80,000 |

The [acceptance notebook](../../notebooks/09_test_evidence.sql) returned **zero mismatched receipt outcomes, rule sets, amounts or duplicate links**. Gold had 590 rows, quarantine had eight, and all three batches were certified. Certification means every receipt has a confirmed destination or a duplicate record, not that held bills passed validation.

| Check | Measured result |
|---|---|
| Published share | 590 / 600 = 98.33% |
| Raw AI invoice IDs | 600 / 600 exact |
| Raw AI total text | 590 / 600 exact (98.33%) |
| Silver verified total text | 600 / 600 exact, including absent and malformed totals |
| Work orders | 600 received, 599 conforming, one schema exception (WO-108) |
| Duplicate links | DOC-049 to DOC-039; DOC-050 to DOC-040 |
| Frozen reference | 200 history bills; median INR 9,000; median absolute deviation INR 500 |
| Labelled anomaly evaluation | 392 scored, zero unscored; TP 2, FP 0, FN 0, TN 390; precision 100%, recall 100% |
| AI investigation and review | Eight evidence-linked explanations and one simulated hold |

Anomaly evaluation excludes history and unlabelled records. Two positives in one synthetic work category cannot establish production accuracy. `INV-501` exceeded its limit and was unusual (z = 109.27); `INV-502` was unusual even though INR 15,000 was within INR 20,000. Only the first contributes to excess under review.

## Retry, audit and replay proof

- The [fault ingestion](https://dbc-a1adf718-02a7.cloud.databricks.com/jobs/780850405745361/runs/565904950629116?o=7474644116043573) added 300 invoices and 300 orders. The first fault extraction used 297 calls, reused two prior results and simulated one timeout. Publication recorded `FAILED` with only DOC-042 pending (run `17bb6fbb-33f5-4078-a2b1-0dce2e524bd2`).
- [Retry](https://dbc-a1adf718-02a7.cloud.databricks.com/jobs/945472708657134/runs/283481902986066?o=7474644116043573) used one extraction call and reused 299 results. Extraction run `45cead17-45f6-4b1c-90b5-49456dab654e` links to the failed attempt. There were 598 successful distinct extractions and one simulated failure.
- The [review notebook](../../notebooks/08_review.sql) rejected a published receipt, a mismatched confirmation and a blank reason. The confirmed `SIMULATE_HOLD` for DOC-041 recorded an actor, timestamp, reason, originating run, one projected row and `dry_run=true`. Only the audit count changed (0 to 1). Bronze stayed at 600 invoices and 600 orders, Gold at 590, quarantine at eight. No payment or release occurred.
- [Bronze replay](https://dbc-a1adf718-02a7.cloud.databricks.com/jobs/780850405745361/runs/507093787184641?o=7474644116043573) reused 600 incoming records. [Transformation replay](https://dbc-a1adf718-02a7.cloud.databricks.com/jobs/945472708657134/runs/234341686514181?o=7474644116043573) reused 300 extractions and eight explanations. All six replay stages succeeded with zero new rows in their outputs and zero AI calls. One simulated action remained.

## Demo script

**Explain the row counts:** “We received 600 invoices. Two reused earlier texts, so we needed 598 successful extractions. One simulated timeout added a failed attempt, bringing the attempt log to 599. No receipt was lost.”

**Limitations for the deck:** Only two of the 392 labelled examples were positive. The measured precision and recall do not predict performance on new data. The 11 invoices with corrections (12 fields) reflect this model run and may differ on a fresh run.

For public screenshots, use the review notebook's masked result, not the underlying approval table. Crop account details and check free-text reasons before sharing.

1. **Invoice overview:** show 600 received, 590 published and INR 80,000 under review. Trace `INV-431` to `DOC-031` and `ORD-031`: INR 8,000 billed against INR 10,000 approved.
2. **Row fixes & review:** follow 21 affected invoices to 11 published fixes, two duplicates and eight open reviews. Show the two fields fixed on DOC-308. Contrast its verified amount with DOC-044, where the source itself is malformed.
3. **Owner queue:** open DOC-041 in the review notebook. Compare the two originals, the two failed rules, the single INR 80,000 difference, the AI explanation and the simulated hold. Nothing authorizes payment.
4. **Pipeline health:** show the recovered timeout for DOC-042 and explain why it still requires review. Finish on the replay log, zero additional AI calls and zero unaccounted receipts.
