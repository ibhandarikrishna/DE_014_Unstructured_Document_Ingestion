# CivicGuard AI | Two bills, one question: what can the city trust?

**Recording script · DE-014 · 9 minutes 30 seconds.** Read only the blockquotes, at about 130 words per minute with short pauses. The bold **Show** lines are camera directions. Use the [21-slide deck](./civicguard-ai-demo-2026-12-19.pptx) as chapter markers and switch to the evidence when indicated. For the five-minute pitch, use the timed PowerPoint speaker notes instead.

## Before pressing record

- Open the [architecture](./architecture-and-data-flow-2026-12-19.md#1-end-to-end-data-flow), [job definitions](../databricks.yml), [measured checkpoints](./evidence/test-evidence-2026-12-19.md#measured-checkpoints) and [saved job runs and audit proof](./evidence/test-evidence-2026-12-19.md#retry-audit-and-replay-proof). Queue the fault ingestion, retry and two replay runs in separate tabs. Cut out loading time.
- The [seven dashboard captures and expanded case](./evidence/dashboard-2026-12-19/) show the **completed run**, not the first fault attempt. Use the checkpoint rows for earlier states. For 16:9 video, fit each PNG to the frame **width**, then pan to the named panel. Hold on a key number for a beat before moving.
- Use only synthetic records. Crop account names, browser chrome, workspace paths and private audit details. Use the masked review result. If offline, show the linked notebook cells alongside the saved evidence and describe it as a recorded run.
- For a fresh deployment, follow the [run order](../README.md#notebook-run-order). Set `simulate_failure=DOC-042` **only on the first full fault run**. A completed cache will skip it. Don't reset tables or submit a new review to recreate the recording.

## 00:00–00:25 | Slides 1–3 · The decision

**Show** the title and problem statement briefly. On slide 3, point to the two identical approval limits before revealing the two bills.

> Imagine you're closing the city's monthly streetlight report. ABC Electricals sends two bills. The city approved ten thousand rupees for each repair. Lake Road comes in at eight thousand. Clock Tower comes in at ninety thousand. Both invoices look complete. Which one belongs in the report, and how would you prove it?

## 00:25–00:55 | Slides 4–7 · The Forward Deployed Engineering mindset

**Show** the stakeholder rows, then point to `owner_team`, `next_action` and `sla_hours` in the [rule catalogue](../notebooks/10_operating_model.sql#L22).

> We built CivicGuard AI by working backwards from the people making that decision. A clerk needs the approval. An engineer needs to know whether to retry. A supervisor needs to know which case comes first. That's our Forward Deployed Engineering approach. We turned those questions into a rule catalogue with owners, next steps and deadlines.

## 00:55–01:20 | Slide 8 · Preview the result

**Show** [Invoice overview](./evidence/dashboard-2026-12-19/02-invoice-overview.png), top two rows, then both bar charts. Label this **After retry**. Point to the long blue bar and the much shorter approval bar.

> Of 600 receipts, 590 reached Gold, our trusted report. That's 98.33 percent. Eight are held, including two high-risk bills. On the left, compare the largest bills with their approvals. On the right, contractor totals exclude holds and duplicates. Refreshing reads saved results without calling AI.

## 01:20–02:05 | Slides 9–10 · Load both feeds into Bronze

**Show** the [run order](../README.md#notebook-run-order) and the two job graphs. Follow `stage_to_volume` → `ingest_bronze`. Zoom in on the [copy check](../notebooks/01_stage_to_volume.py) and the [insert-only merge](../notebooks/02_bronze_ingestion.sql#L121). Keep the diagram visible beside them.

> Let's rewind. We assumed one department, streetlight repairs, rupees only, one invoice per approved order and no instalments. Both feeds are synthetic: free-text bills in a pipe-delimited file and one JSON work order per line.
>
> Databricks setup creates four schemas and a run log. The Bronze job verifies both files byte for byte in a managed volume. Append-only Delta tables preserve the originals, source file, event and arrival times, and first run ID. The merge checks feed, receipt ID and content hash. It skips identical versions but preserves a resubmission under a new ID.

## 02:05–02:55 | Slide 11 · Follow Lake Road through Silver to Gold

**Show** Bronze then Silver and Gold (`mode=batch`) for `history`, then `clean` in [checkpoints](./evidence/test-evidence-2026-12-19.md#measured-checkpoints). Pair [DOC-031](../dataset/inputs/invoices_initial.txt#L202) with [ORD-031](../dataset/inputs/work_orders_initial.jsonl#L201). Trace [extract](../notebooks/03_ai_extraction.sql#L89) → [validate](../notebooks/04_silver_validation.sql#L130) → [score](../notebooks/05_anomaly_detection.sql#L82) → [publish](../notebooks/06_gold_publish.sql#L84). End on **Published invoice register**, [page 15, second row](./evidence/dashboard-2026-12-19/02-invoice-overview.png). Zoom into `INV-431` and both source IDs.

> We test one document before the full Silver and Gold run. Two hundred history bills establish the benchmark. We install reporting and routing views, then load a hundred clean bills.
>
> For Lake Road, Databricks AI Extract reads the invoice and order numbers, contractor, date, currency and final total. Eight thousand, not either line item. SQL verifies the text. A left join to the latest orders keeps even unmatched bills visible.
>
> Contractor, currency, timing, limit and anomaly checks pass. Gold publishes each contractor and invoice number combination once. This row links to both originals by ID and hash. All 300 bills passed.

## 02:55–03:25 | Slide 12 · Verify the AI output

**Show** [Row fixes & review](./evidence/dashboard-2026-12-19/06-row-fixes-review.png) → **What Silver corrected**. Point to both `DOC-308` rows, then `DOC-345`. Contrast with [the malformed source](../dataset/inputs/invoices_fault.txt#L5). Use the [extraction comparison](./evidence/test-evidence-2026-12-19.md#measured-checkpoints) for the full-run figures.

> Across both files, AI read every invoice ID correctly but copied only 590 totals exactly. Here, Silver restores spaces from the bill. Here, it separates the amount from payment terms. But when the source uses the letter O instead of zero, we won't guess. All 600 verified totals match, including missing and malformed values.

## 03:25–04:15 | Slide 13 · Introduce the fault and recover

**Show** [fault ingestion](https://dbc-a1adf718-02a7.cloud.databricks.com/jobs/780850405745361/runs/565904950629116?o=7474644116043573) → [WO-108](../dataset/inputs/work_orders_fault.jsonl#L8) → [the linked invoice](../dataset/inputs/invoices_fault.txt#L9). In **What was kept out of Gold** on [Row fixes & review](./evidence/dashboard-2026-12-19/06-row-fixes-review.png), highlight `DOC-048`. Cut to the [timeout checkpoint](./evidence/test-evidence-2026-12-19.md#measured-checkpoints), then the [retry](https://dbc-a1adf718-02a7.cloud.databricks.com/jobs/945472708657134/runs/283481902986066?o=7474644116043573) and **What the retry resolved**.

> Now load the fault files: 300 more invoices and 300 orders. Here the feed changed approved amount to sanctioned amount. Silver flags schema drift and holds invoice 508. The feed team has 24 hours to confirm the change. We don't assume the fields mean the same thing.
>
> We also simulated an extraction timeout on document 042. Publication reported failure: seven holds, two duplicates, one retry pending. We reran the job without the simulation. One extraction call, 299 results reused. Attempt two succeeded, but the recovered Hill Road bill became our eighth hold.

## 04:15–04:45 | Slide 14 · Explain one hold, not two

**Show** [Clock Tower invoice](../dataset/inputs/invoices_fault.txt#L2) beside [its approval](../dataset/inputs/work_orders_fault.jsonl#L1). In [Exceptions and next actions](./evidence/dashboard-2026-12-19/02-invoice-overview.png), compare the first two rows. Pause on **80,000** and **0**.

> Compare these two holds. Clock Tower claims thirty thousand for labour and sixty thousand for materials. SQL confirms the contractor and currency match, then subtracts the ten thousand approved. Two rules fired, but we quarantine one invoice and count eighty thousand rupees of excess once. The second bill has zero excess. Why is it here?

## 04:45–05:45 | Slide 15 · Show the calculation and test it

**Show** [Anomaly & risk score](./evidence/dashboard-2026-12-19/03-anomaly-risk-score.png) from the formula and six cards to the distribution, top ten and calculation table. Point to [Hill Road](../dataset/inputs/invoices_fault.txt#L3) and [WO-102](../dataset/inputs/work_orders_fault.jsonl#L2). Hold this calculation on screen: `0.6745 × (15,000 − 9,000) / 500 = 8.09`. Pan to the evaluation cards, matrix and limits.

> Approval tells us what's allowed. History tells us what's unusual. We froze the median of 200 repairs at nine thousand rupees. The median absolute deviation, the typical distance from that midpoint, is five hundred.
>
> Subtract the median, divide by that distance and apply the scaling factor shown. Absolute scores above 3.5 trigger review. We scored 398 bills. Two lacked valid totals. Most scores cluster near zero. Clock Tower scores 109.27. Hill Road scores 8.09 despite billing fifteen thousand against a twenty thousand limit.
>
> On 392 labelled cases, the matrix shows two true positives, 390 true negatives and no errors. That's perfect precision and recall here, but two positives can't establish production accuracy.

## 05:45–06:25 | Slide 16 · Give the work to the right people

**Show** the stacked **Exception priority** bars at the bottom of [Anomaly & risk score](./evidence/dashboard-2026-12-19/03-anomaly-risk-score.png). Then show the five counters, **Before and after by batch**, owner bars and due dates in [Row fixes & review](./evidence/dashboard-2026-12-19/06-row-fixes-review.png). Point to `DOC-041`, `DOC-046`, `DOC-048` and `DOC-044`.

> Which case comes first? Clock Tower gets 40 points for severity, 30 for unusualness and 20 for excess. That's 90. Overdue cases get ten more.
>
> The batch table counts each affected receipt once. Of 21, eleven reached Gold after twelve source-backed field corrections. Ten stayed out. Two were repeats, leaving eight needing people. Finance owns four, the order team owns two, and accounts payable requests two corrected bills. Each row shows evidence, the next step and when it's due.

## 06:25–07:10 | Slide 17 · Investigate and simulate a decision

**Show** [08_review.sql](../notebooks/08_review.sql) with `source_id=DOC-041`, `action=INSPECT`. Walk the first three results: originals → extraction attempt → rules, score and explanation. Show the [evidence-only prompt](../notebooks/07_ai_investigation.sql#L81) and [actual AI response](./evidence/dashboard-2026-12-19/08-inv-501-explanation.png). On a fresh run only: `action=SIMULATE_HOLD`, `confirm_source_id=DOC-041`, example reason `Verify amendment to WO-101`, then run the final cell. Otherwise run it in `INSPECT` mode to show the existing masked result. Highlight `projected_affected_rows=1`, `dry_run=true` and [audit count 0 → 1](./evidence/test-evidence-2026-12-19.md#retry-audit-and-replay-proof).

> In the review notebook I compare both originals, the extracted total and the failed checks. Only the eight holds go to Claude Haiku for explanation. It receives SQL evidence and suggests one next step: here, request an approved amendment. We store the evidence, model and prompt version. If AI fails, the reviewer still sees the facts.
>
> We confirmed a simulated hold by repeating the receipt ID and giving a reason. One audit entry records who, when, why and which run. No release, payment or change to Gold.

## 07:10–07:50 | Slide 18 · Prove replay is different from retry

**Show** [Pipeline health](./evidence/dashboard-2026-12-19/07-pipeline-health.png): counters → feed table → rule IDs → last two Bronze bars → six `fault` rows. Point to **New**, **Replayed** and **Rows in**. Compare the [linked retry and replay outputs](../notebooks/09_test_evidence.sql#L60) against the [recorded runs](./evidence/test-evidence-2026-12-19.md#retry-audit-and-replay-proof).

> A retry finishes missing work. A replay tests whether completed work happens twice. The feed and rule tables identify two resubmissions. The intake bars show 600 records across both feeds, then those same records replayed.
>
> The log shows status, duration and run ID. All six stages succeeded with zero new output rows. We cache by content hash and extraction version. The replay reused 300 extractions and eight explanations. No new AI calls, no extra Gold rows, still one simulated hold.

## 07:50–08:20 | Slide 19 · Reconcile against actual destinations

**Show** [Quality & reconciliation](./evidence/dashboard-2026-12-19/04-quality-reconciliation.png). Sweep the six counters, then **Reconciliation by batch**, **Quality checks by dimension**, **Work-order feed** and **Freshness**. Point to the 50-hour maximum versus the 24-hour rule. Finish on the [acceptance results](./evidence/test-evidence-2026-12-19.md#measured-checkpoints).

> We compared Bronze with actual Gold and quarantine rows. Six hundred received: 590 published, eight held, two duplicates. Zero pending or missing. Certification means every receipt is accounted for, not that every bill passed.
>
> Of 600 orders, 599 conformed. Source timestamps reveal one fifty-hour delay. Only the final tests read the answer key. All outcomes, rules, amounts and duplicate links matched.

## 08:20–08:45 | Dashboard cutaway · Read the trends

**Show** [Visual insights](./evidence/dashboard-2026-12-19/05-visual-insights.png), top to bottom. Point to the two different populations, then the high dot at `10K` approved and `90K` billed.

> The first ring covers all receipts. The second splits the ten exclusions. Three are source defects. Bars compare trusted totals by contractor. On the scatter plot, approval runs across and billing runs up. There's Clock Tower. Daily arrivals spike together. The area chart adds up published value by arrival date.

## 08:45–09:10 | Dashboard cutaway · Brief the finance lead

**Show** [Executive summary](./evidence/dashboard-2026-12-19/01-executive-summary.png). Pan down its four sections: **Pipeline health** (17 latest successes, zero current failures, five recovered attempts, 13 no-change stage runs, three certified batches, zero missing) → **Data quality** → **Affected records** → **Business impact**. Point to `141.55K` held versus `80K` excess.

> The stage bars show five recovered failures. None are failing now. Twelve checks failed across ten excluded invoices and their orders. The table names owners. Gold totals about 5.38 million rupees. Held value includes all readable claims on hold, not just excess. Repeats worth 17,850 stayed out.

## 09:10–09:30 | Slides 20–21 · Return to the customer

**Show** **592 decided without manual review** and **Open work by owner**, then the pilot proposal on slide 20. Close on the thank-you slide.

> That's 592 receipts handled without manual review, eight assigned cases and nothing missing. Next we'd spend two to four weeks comparing decisions and review times alongside finance. Eighty thousand is under review, not money saved.

---

**Presenter note, not narration:** The cache key is payload hash plus extraction version. Two repeated texts mean 598 successful extractions. The simulated timeout adds one failed attempt, so the log has 599 attempts, not 599 receipts. The retry is already included in the 598 successes. Explanations are reused only for unchanged receipt evidence and prompt version. Dashboard refreshes call neither model. The 11 corrected invoices reflect this run; a fresh model run may differ.
