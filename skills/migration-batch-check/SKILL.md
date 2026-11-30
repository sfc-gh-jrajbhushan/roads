---
name: migration-batch-check
description: Validate an account-migration cutover batch end to end and produce a timestamped, shareable HTML report (Exec, Ops, Review Notes tabs) with a batch-over-batch trend. Triggers - batch check, cutover batch, migration report, conversion report, validate batch, reconcile batch, how did yesterday's batch go, last week's batch, PROD, UAT.
---

# Migration Batch Check

Validates one cutover batch in `ROADS_DB.BANKMOD_SCHEMA`, shows how conversion has trended across batches, and writes a timestamped HTML report that the team can reuse.

**Paths** are relative to the repo root, i.e. the folder that contains `README.md`. **Read these first:** `README.md` (the folder map, flow, rules, and contacts) and every file in `kb/incidents/`.

## Parameters (same names everywhere)
`:batch_date` (DATE), `:data_zone` ('PROD' | 'UAT'), `:purpose` ('standup' | 'audit' | 'adhoc').

## Guardrails
- **Read-only** on all pipeline tables. The only write is one `INSERT` into `REPORT_REGISTRY`, and only after the user approves it (Stopping Point 4).
- **Aggregates only.** Never print or embed account-level rows or account IDs.
- Label every root cause **"Likely cause (AI-assessed): confirm with owner."** Base causes only on query results, `README.md`, and `kb/incidents/`.
- If a query fails, stop and report the error. Never estimate a number.
- Timestamps use the user's local time (America/New_York unless they say otherwise), both in the filename and in the registry.

## Step 0: Context and parameters
```sql
USE SCHEMA ROADS_DB.BANKMOD_SCHEMA;
```
Read the parameters from the request. Ask **only** for what is missing, in one line, and offer the defaults.

| Parameter | Resolution | Default |
|---|---|---|
| `batch_date` | **yesterday** = latest `batch_date` ≤ CURRENT_DATE − 1 in the chosen zone. **last week** = latest `batch_date` ≤ CURRENT_DATE − 7. An explicit date is used as given and must exist in `BATCH_MANIFEST`. | latest batch with all 4 steps logged |
| `data_zone` | PROD or UAT | PROD |
| `purpose` | standup, audit, adhoc | standup |
| `requested_by` | `CURRENT_USER()` | auto |

```sql
SELECT MAX(batch_date) AS resolved_batch
FROM ROADS_DB.BANKMOD_SCHEMA.BATCH_MANIFEST
WHERE data_zone = :data_zone AND batch_date <= DATEADD(day, -1, CURRENT_DATE());   -- use -7 for "last week"
```
⚠️ **STOP 1:** confirm the **resolved** date in one line, e.g. *"You said yesterday → latest PROD batch is 2026-11-29 · purpose standup. Proceed?"* If the user says "defaults" or "yes", continue.

## Step 1: Reuse check
```sql
SELECT r.report_path, r.requested_by, r.generated_at, r.overall_status
FROM ROADS_DB.BANKMOD_SCHEMA.REPORT_REGISTRY r
WHERE r.batch_date = :batch_date AND r.data_zone = :data_zone
  AND r.generated_at >= (SELECT MAX(ended_ts) FROM ROADS_DB.BANKMOD_SCHEMA.PIPELINE_RUN_LOG
                         WHERE batch_date = :batch_date AND data_zone = :data_zone)
ORDER BY r.generated_at DESC LIMIT 1;
```
⚠️ **STOP 2 (only if a row is returned):** *"A report for this batch already exists: <path>, generated <time> by <user>, status <status>. Open it, or regenerate?"* If the user chooses open, show the path and end.

## Step 2: Readiness
```sql
SELECT m.expected_accounts, m.expected_balance, m.upstream_published_ts, m.landing_sla_ts, m.landed_ts,
       IFF(m.landed_ts <= m.landing_sla_ts, 'ON_TIME', 'LATE') AS landing_sla,
       (SELECT COUNT(DISTINCT step_no) FROM ROADS_DB.BANKMOD_SCHEMA.PIPELINE_RUN_LOG r
         WHERE r.batch_date = m.batch_date AND r.data_zone = m.data_zone) AS steps_logged
FROM ROADS_DB.BANKMOD_SCHEMA.BATCH_MANIFEST m
WHERE m.batch_date = :batch_date AND m.data_zone = :data_zone;
```
⚠️ **STOP 3:** if no row is returned, or `steps_logged < 4`, report **NOT READY** with the reason and end. Do not generate a report.

## Step 3: Funnel
```sql
WITH ex AS (
  SELECT e.reason_cd, s.balance_amt
  FROM ROADS_DB.BANKMOD_SCHEMA.CONVERSION_EXCEPTIONS e
  JOIN ROADS_DB.BANKMOD_SCHEMA.SRC_ACCOUNT_EXTRACT s
    ON s.src_acct_id = e.src_acct_id AND s.batch_date = e.batch_date AND s.data_zone = e.data_zone
  WHERE e.batch_date = :batch_date AND e.data_zone = :data_zone
)
SELECT
  (SELECT COUNT(*)         FROM ROADS_DB.BANKMOD_SCHEMA.SRC_ACCOUNT_EXTRACT WHERE batch_date=:batch_date AND data_zone=:data_zone) AS source_accts,
  (SELECT SUM(balance_amt) FROM ROADS_DB.BANKMOD_SCHEMA.SRC_ACCOUNT_EXTRACT WHERE batch_date=:batch_date AND data_zone=:data_zone) AS source_bal,
  (SELECT COUNT(*)         FROM ROADS_DB.BANKMOD_SCHEMA.LANDING_ACCOUNTS    WHERE batch_date=:batch_date AND data_zone=:data_zone) AS arrived_accts,
  (SELECT SUM(balance_amt) FROM ROADS_DB.BANKMOD_SCHEMA.LANDING_ACCOUNTS    WHERE batch_date=:batch_date AND data_zone=:data_zone) AS arrived_bal,
  (SELECT COUNT_IF(conversion_status='CONVERTED')                      FROM ROADS_DB.BANKMOD_SCHEMA.CONVERTED_ACCOUNTS WHERE batch_date=:batch_date AND data_zone=:data_zone) AS converted_accts,
  (SELECT SUM(IFF(conversion_status='CONVERTED', balance_amt, 0))      FROM ROADS_DB.BANKMOD_SCHEMA.CONVERTED_ACCOUNTS WHERE batch_date=:batch_date AND data_zone=:data_zone) AS converted_bal,
  (SELECT COUNT_IF(conversion_status='PENDING_REVIEW')                 FROM ROADS_DB.BANKMOD_SCHEMA.CONVERTED_ACCOUNTS WHERE batch_date=:batch_date AND data_zone=:data_zone) AS pending_accts,
  (SELECT SUM(IFF(conversion_status='PENDING_REVIEW', balance_amt, 0)) FROM ROADS_DB.BANKMOD_SCHEMA.CONVERTED_ACCOUNTS WHERE batch_date=:batch_date AND data_zone=:data_zone) AS pending_bal,
  (SELECT COUNT_IF(reason_cd <> 'MISSING_ON_ARRIVAL')                  FROM ex) AS failed_accts,
  (SELECT SUM(IFF(reason_cd <> 'MISSING_ON_ARRIVAL', balance_amt, 0))  FROM ex) AS failed_bal,
  (SELECT COUNT_IF(reason_cd = 'MISSING_ON_ARRIVAL')                   FROM ex) AS lost_accts,
  (SELECT SUM(IFF(reason_cd = 'MISSING_ON_ARRIVAL', balance_amt, 0))   FROM ex) AS lost_bal;
```
Treat NULL sums as 0.

## Step 4: Checks
| Check | Logic | Status |
|---|---|---|
| Landing completeness | `source_accts = arrived_accts` | PASS / WARN if any lost |
| Funnel identity | `arrived = converted + pending + failed` | PASS / **RED-FAIL** if it doesn't hold |
| Balance reconciliation | gross gap = `source_bal − converted_bal`. Residual = gross gap − `pending_bal` − `failed_bal` − `lost_bal` | **PASS** if the gross gap ≤ $1. **WARN** if the residual ≤ $1. **FAIL** otherwise |
| Product mapping | `failed_accts` with reason `UNMAPPED_PRODUCT` | PASS if 0, else FAIL |
| Duplicate accounts | `COUNT(*) − COUNT(DISTINCT src_acct_id)` in `CONVERTED_ACCOUNTS` for the batch | PASS if 0, else **RED-FAIL** |
| ≤0 balance publish | count of `CONVERTED` rows with `balance_amt <= 0` | PASS if 0, else **RED-FAIL** |
| Landing SLA | from Step 2 | PASS if ON_TIME, WARN if LATE |
| vs prior batch | the Step 5 trend row for the previous batch | WARN if this batch's failure rate > 2× the prior rate **and** > 0.1% |

**Overall status:**
- **RED** if any RED-FAIL, or a FAIL with no explanation.
- Otherwise **AMBER** if any FAIL or WARN.
- Otherwise **GREEN**.

## Step 5: Trend (how conversion is scaling)
```sql
WITH conv AS (
  SELECT batch_date,
         COUNT_IF(conversion_status = 'CONVERTED')      AS converted_accts,
         COUNT_IF(conversion_status = 'PENDING_REVIEW') AS pending_accts
  FROM ROADS_DB.BANKMOD_SCHEMA.CONVERTED_ACCOUNTS
  WHERE data_zone = :data_zone GROUP BY batch_date
), ex AS (
  SELECT batch_date, COUNT(*) AS exception_accts
  FROM ROADS_DB.BANKMOD_SCHEMA.CONVERSION_EXCEPTIONS
  WHERE data_zone = :data_zone GROUP BY batch_date
)
SELECT m.batch_date,
       m.expected_accounts                     AS source_accts,
       COALESCE(c.converted_accts, 0)          AS converted_accts,
       COALESCE(c.pending_accts, 0)            AS pending_accts,
       COALESCE(e.exception_accts, 0)          AS exception_accts,
       ROUND(100 * COALESCE(e.exception_accts, 0) / NULLIF(m.expected_accounts, 0), 2) AS failure_rate_pct,
       IFF(m.landed_ts <= m.landing_sla_ts, 'ON_TIME', 'LATE') AS landing_sla
FROM ROADS_DB.BANKMOD_SCHEMA.BATCH_MANIFEST m
LEFT JOIN conv c ON c.batch_date = m.batch_date
LEFT JOIN ex   e ON e.batch_date = m.batch_date
WHERE m.data_zone = :data_zone AND m.batch_date <= :batch_date
ORDER BY m.batch_date;

SELECT milestone_date, label, kind
FROM ROADS_DB.BANKMOD_SCHEMA.BATCH_MILESTONES
WHERE milestone_date <= :batch_date
ORDER BY milestone_date;
```
From the results, write a 1–2 sentence **trend summary**. Cover where it started, the peak, any cliffs, and how this batch compares. Tie each change to a milestone **only** when the dates line up.

## Step 6: Failure reasons and likely cause
```sql
SELECT e.failed_step, e.reason_cd, e.reason_desc, COUNT(*) AS accts, SUM(s.balance_amt) AS bal
FROM ROADS_DB.BANKMOD_SCHEMA.CONVERSION_EXCEPTIONS e
JOIN ROADS_DB.BANKMOD_SCHEMA.SRC_ACCOUNT_EXTRACT s
  ON s.src_acct_id = e.src_acct_id AND s.batch_date = e.batch_date AND s.data_zone = e.data_zone
WHERE e.batch_date = :batch_date AND e.data_zone = :data_zone
GROUP BY 1, 2, 3 ORDER BY accts DESC;
```
For `UNMAPPED_PRODUCT`, check `PRODUCT_XREF` for the affected codes. Is the mapping missing, or did it **expire**?

Then match each reason to `kb/incidents/` and the README contacts. That gives you the likely cause, the owner, and the next step.

## Step 7: Ops detail
- Steps come from the latest `run_id` in `PIPELINE_RUN_LOG` for this batch and zone: status, rows in/out, seconds (`DATEDIFF(millisecond, started_ts, ended_ts)/1000`), and query_id.
- Recommend 1–3 improvements, grounded only in what you observed.

## Step 8: Review Notes
Review each query in `worksheets/02_review_worksheet.sql`. For each one, cover:
- intent
- what can be **missed or miscounted**, and why it matters for finance
- a fix
- runtime: compare the latest and previous runs by query tag

```sql
SELECT query_tag, start_time, total_elapsed_time/1000 AS secs
FROM TABLE(ROADS_DB.INFORMATION_SCHEMA.QUERY_HISTORY_BY_USER(RESULT_LIMIT => 1000))
WHERE query_tag LIKE 'roads_review:%'
QUALIFY ROW_NUMBER() OVER (PARTITION BY query_tag ORDER BY start_time DESC) <= 2;
```
Only flag a slowdown when the latest run is more than 1.5× the previous one. History only covers 7 days. If there's no prior run, write "No prior run".

If a query has no issue, write **"No issues"**. Hardcoded dates are fine in an ad-hoc query. Only flag them when the query is meant to be reused (for example a "latest batch" query).

## Step 9: Render the report
1. Copy `templates/batch_report_template.html`.
2. Replace **only** the JSON inside `<script type="application/json" id="report-data">`. Keep every key in the template. That includes `trend` (one object per batch) and `milestones`.
   - `headline` is a **JSON array of 3–5 short bullet strings** (one fact each: conversion %, failures + cause, pending/lost, balance result). The template renders it as a bulleted list.
   - Trend bars are coloured automatically by `failure_rate_pct` (green 0%, blue ≤0.1%, amber ≤1%, red >1%), with the report batch in purple. Just keep `trend[].failure_rate_pct` and `batch_date` accurate.
3. Update `generated` and `intent` in the metadata block.
4. Don't change the HTML, CSS, or JS.
5. Filename: `reports/migration_batch_check_<batch_date>_<data_zone>_<YYYYMMDD_HHMMSS>.html`, using local time.

⚠️ **STOP 4:** show the overall status, the headline, and the report path, then ask: *"Save and register this report so the team can reuse it?"* Only on yes: save the file and run:
```sql
INSERT INTO ROADS_DB.BANKMOD_SCHEMA.REPORT_REGISTRY
  (report_id, batch_date, data_zone, purpose, requested_by, generated_at, overall_status, report_path, pipeline_run_id)
SELECT UUID_STRING(), :batch_date, :data_zone, :purpose, CURRENT_USER(),
       CONVERT_TIMEZONE('America/New_York', CURRENT_TIMESTAMP())::TIMESTAMP_NTZ,
       :overall_status, :report_path,
       (SELECT run_id FROM ROADS_DB.BANKMOD_SCHEMA.PIPELINE_RUN_LOG
         WHERE batch_date = :batch_date AND data_zone = :data_zone
         ORDER BY ended_ts DESC LIMIT 1);
```
On no: save the file locally only and say that it isn't registered.

## Stopping Points
1. **Step 0:** confirm the resolved batch date, zone, and purpose.
2. **Step 1:** a report already exists → open it, or regenerate.
3. **Step 2:** NOT READY → end.
4. **Step 9:** approve saving and registering before the `INSERT`.

## Output
- One HTML file in `reports/` with three tabs:
  - **Exec:** status, funnel, checks, trend chart with milestones, reasons, confirmations
  - **Ops:** steps, failure detail, history match, improvements
  - **Review Notes**
- One `REPORT_REGISTRY` row (only if approved).
- A chat reply of 3 lines: overall status, a one-sentence headline (condense the bullets), and the report path.
