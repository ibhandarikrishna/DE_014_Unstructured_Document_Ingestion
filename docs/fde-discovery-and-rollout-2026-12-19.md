# CivicGuard AI: how we approached it as Forward Deployed Engineers

**Short version:** we did not start from "build a pipeline". We started from *who has to make which decision, and what stops them today*. The pipeline is the engine. What the customer actually buys is the **operating model** around it: every exception has an owner, a next action and a deadline; every batch carries a trust verdict; and every AI suggestion is backed by stored evidence and confirmed by a person.

This document shows that reasoning, the assumptions we made explicit, what we built because of it, and how we would take it from a hackathon prototype to production at a real municipality.

---

## 1. Start with the decision, not the data

The brief's sharpest sentence is: *"teams cannot consistently distinguish a transient technical issue from a source-data problem or a downstream dependency."*

We read that as a **routing and ownership problem**, not a detection problem. Detecting a missing total is trivial. What wastes days today is that nobody knows **whose job it is** to fix it, so every exception goes to the same overloaded finance inbox.

| Stakeholder | Decision they own | What hurts today | What CivicGuard gives them |
|---|---|---|---|
| Accounts payable clerk | Pay, hold or send back this bill | Reads every bill, copies numbers into spreadsheets | 590 of 600 bills need no manual reading; only 8 held bills reach them, each with evidence side by side |
| Finance supervisor | Which exceptions first? Can today's report be used? | No priority, no trust signal, so everything is rechecked | A **prioritised queue** and a **batch trust certificate** |
| Platform engineer | Is this failure mine? | Cannot tell a timeout from a bad document | Technical failures are tagged `TECHNICAL`; rerunning the job retries only unfinished extraction work |
| Work-order feed team | Did our feed break something? | Learns days later | `SCHEMA_DRIFT` and `WORK_ORDER_NOT_FOUND` routed to them as *dependency* issues |
| Contractor | What exactly must I resubmit? | Vague rejections, repeated payment cycles | A specific request: "the total is missing", "the order number WO-999 does not exist" |
| Auditor | Prove nothing was lost and every decision was justified | Evidence spread across emails and spreadsheets | Raw evidence kept unchanged, reconciliation to zero unaccounted, append-only review log |

## 2. Every exception gets an owner, an action and a deadline

This is the core FDE design decision. We encoded it as **configuration, not code**: the table `krishna_bhandari.monitoring.rule_catalog` (built in [`10_operating_model.sql`](../notebooks/10_operating_model.sql)). Changing who owns a rule, or its deadline, is an update to one row, not a code change. This is also the brief's "metadata-driven configuration".

| Rule | Issue type | Owner | Next action | Auto-retry | Deadline |
|---|---|---|---|---|---|
| `AI_EXTRACTION_FAILED` | Technical | Platform | Retry automatically; no one contacts the contractor | Yes | 1 h |
| `MISSING_TOTAL` | Source data | Contractor (via AP) | Request a corrected invoice | No | 72 h |
| `INVALID_TOTAL` | Source data | Contractor (via AP) | Request a corrected invoice; never guess the number | No | 72 h |
| `CONTRACTOR_MISMATCH` | Source data | Finance reviewer | Confirm which contractor did the work | No | 48 h |
| `WORK_ORDER_NOT_FOUND` | Dependency | Work-order feed team | Check whether the order exists or was not sent | No | 24 h |
| `SCHEMA_DRIFT` | Dependency | Work-order feed team | Confirm the field rename (`sanctioned_amount`) and fix the feed contract | No | 24 h |
| `OVER_LIMIT` | Judgement | Finance reviewer | Check for an approved amendment before any payment | No | 48 h |
| `AMOUNT_ANOMALY` | Judgement | Finance reviewer | Ask for supporting documents | No | 48 h |
| `LATE_ARRIVAL` | Freshness | Finance reviewer | Confirm the late submission is acceptable | No | 72 h |
| `DUPLICATE_INVOICE` | Uniqueness | Automatic | Record it; never pay twice; no action needed | No | - |

The result is the view `monitoring.exception_worklist`: **one queue per owner**. The measured split was two for the feed team, two for contractors and four for finance. Auto-retry indicates eligibility; the demonstration used an explicit rerun.

## 3. Prioritise by risk and money, transparently

The brief asks to *"prioritise exceptions"*. A queue sorted by arrival time wastes the reviewer's first hour. Our priority score is deliberately simple so a finance manager can check it by hand:

```text
priority = 40 x severity (high 1.0, medium 0.6, low 0.3)
         + 30 x min(|robust z| / 10, 1)          -- how unusual the amount is
         + 20 x min(excess_amount / 50,000, 1)    -- money at stake
         + 10 x (1 if past the deadline else 0)   -- urgency
```

Every input is shown in the worklist next to the score. INV-501 (excess ₹80,000, z = 109) lands at the top; a late but normal bill lands at the bottom. No machine-learning black box is needed to explain the order to a supervisor.

## 4. Answer "can I trust today's data?" before anyone asks

Downstream teams don't want 15 data-quality metrics; they want a yes or no. The view `gold.batch_certification` gives one row per batch:

- received, published, held, duplicate, retry pending, unaccounted
- **certified = true only if** unaccounted = 0 and retry pending = 0

Finance reporting should read Gold only for certified batches. This turns reconciliation from an engineering check into a **business promise**.

## 5. Measure value in the customer's language

**Before and after:** 21 of 600 receipts showed an issue. Silver corrected 12 extracted fields on 11 invoices and published those invoices to Gold. Of the 10 left outside Gold, two were resubmissions blocked automatically and **eight needed a person**. The other 579 invoices were published without any recorded correction.

| Batch | Received | Had issues | Fixed to Gold | Outside Gold | Duplicate skips | Still open | Total in Gold |
|---|---:|---:|---:|---:|---:|---:|---:|
| History | 200 | 2 | 2 | 0 | 0 | 0 | 200 |
| Clean | 100 | 2 | 2 | 0 | 0 | 0 | 100 |
| Fault | 300 | 17 | 7 | 10 | 2 | 8 | 290 |
| **Total** | **600** | **21** | **11** | **10** | **2** | **8** | **590** |

This is a retrospective count of distinct receipts with a recorded correction, technical recovery or non-published outcome, not a claim that 21 source documents were defective. The 10 injected exceptions are distinct from the 11 invoices with corrected extraction output. `DOC-308` had two fields fixed but counts once. `DOC-042` recovered from a timeout but remains held for an anomaly; it also counts once. See [measured evidence and demo script](./evidence/test-evidence-2026-12-19.md).

| Metric | Measured on the sample unless noted | Why it matters |
|---|---|---|
| Straight-through rate | 590 / 600 = **98.3%** | Bills that need no human reading |
| Excess under review | **₹80,000** (counted once) | Money at risk, framed as "to investigate", never "fraud" or "saved" |
| Exceptions by owner | Contractor 2 · Feed team 2 · Finance 4 | Shows the routing problem is solved |
| Unaccounted receipts | **0** | Nothing lost; the audit question answered |
| Clerk time (assumption) | ~60 h → ~1 h per 600 bills | *Assumes 6 min per manual check.* To be validated in shadow mode, not claimed as fact |
| AI workload | 598 successful distinct extractions + 8 explanations | The measured full replay made zero AI calls. This excludes compute cost and the model connectivity probe. |

## 6. Assumptions we made explicit (and would confirm with the customer)

| Assumption | Why we made it | Question for the customer |
|---|---|---|
| One invoice per approved work order, INR only, no instalments | Keeps the matching rule exact | Do you have partial or staged payments? |
| Over the approved amount by any rupee = hold | Conservative for public money | Is there an approved tolerance (for example 5%)? |
| Late = arrival more than 24 h after the bill's own date | Uses source timestamps, not our clock | What lateness actually matters for your payment terms? |
| Comparable work = streetlight maintenance in one department | The baseline needs like-for-like jobs | Which job categories should have separate baselines? |
| The work-order feed is the source of truth for approvals | Only structured approval source we have | Are amendments recorded in the same system? |
| Reviewer actions are simulated | The brief requires safe test mode for data-changing actions | Who is authorised to release a held bill, and under what limit? |

## 7. Responsible AI: where AI is allowed, and where it is not

- **AI reads** messy invoices (extracting the *final* total, not a line item) and **explains** a held bill in plain language.
- **SQL decides** facts: matching, the ₹80,000 difference, duplicates, freshness.
- **Statistics score** how unusual an amount is, with every input visible.
- **A person decides** what happens. AI cannot approve, change amounts or override a rule.
- Every explanation stores the model, prompt version and the exact evidence it saw. If the AI service is down, the reviewer sees the SQL evidence and an "AI unavailable" status, never an invented summary.
- Verbatim check: an extracted total must appear word-for-word in the document, so `INR 9O,OOO` is held as invalid instead of silently becoming 90,000.

## 8. How we would roll this out for real

| Phase | Duration | What happens | Exit criterion |
|---|---|---|---|
| 0. Discovery | 1 week | Shadow two clerks; collect 3 months of real bills and approvals; confirm the assumptions table | Rule catalogue signed off by the finance lead |
| 1. Shadow mode | 2–4 weeks | CivicGuard runs next to the manual process; **no decisions change**; we compare its holds with the clerks' decisions daily | ≥ 95% agreement; every disagreement explained |
| 2. Assisted mode | 4 weeks | Clerks work from the prioritised worklist; release still manual | Time per bill and backlog measurably lower |
| 3. Production | Ongoing | Straight-through publishing for certified batches; alerts per owner | Agreed service levels per owner met |

**Production hardening** (not built in the hackathon, listed honestly):

- Auto Loader / Lakeflow Declarative Pipelines instead of batch jobs, with expectations mapped from the rule catalogue
- Unity Catalog groups: clerks see Gold and the review queue only; engineers see Bronze and Silver; nobody edits Bronze
- Alerts routed by `owner_team` (email or Teams) when a deadline is near
- A real approval flow (maker-checker) replacing the simulated action, with spending limits per role
- Per-category baselines and periodic re-baselining, monitored for drift
- PDF and scanned bills via `ai_parse_document` once the text path is proven

## 9. Runbook: what to do when something breaks

| Symptom | Category | First response | Who |
|---|---|---|---|
| Stage `FAILED`, `error_category = TECHNICAL` | Transient | Rerun the same batch; only pending work is redone; no duplicate output possible | Platform |
| Receipts in `RETRY_PENDING` after rerun | Persistent technical | Check AI budget and endpoint status; escalate if not resolved in 1 h | Platform |
| Spike in `MISSING_TOTAL` / `INVALID_TOTAL` from one contractor | Source data | Send one consolidated correction request; check their invoice template | AP + contractor |
| `SCHEMA_DRIFT` on work orders | Dependency | Hold linked bills; ask feed team to confirm the change; update the contract | Feed team |
| Batch not certified (unaccounted > 0) | Pipeline integrity | Do not use Gold for that batch; trace receipts by `source_id` from Bronze | Platform |

## 10. What this changed in what we built

| FDE insight | Built as |
|---|---|
| The pain is ownership, not detection | `monitoring.rule_catalog` + `monitoring.exception_worklist` (owner, action, deadline) |
| Reviewers need an order of work | Transparent priority score in the worklist |
| Downstream needs a trust verdict | `gold.batch_certification` |
| Value must be measurable | Straight-through rate, exposure once, exceptions by owner on the dashboard |
| Trust in AI must be earned | Evidence stored per explanation; verbatim total check; human decision only |
| Adoption beats features | Shadow-mode rollout plan and runbook above |
