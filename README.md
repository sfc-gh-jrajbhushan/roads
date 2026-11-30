# ROADS Account Migration: Cutover Batch Pipeline (demo)

> Synthetic demo data in `ROADS_DB.BANKMOD_SCHEMA`. It is inspired by account-migration validation work and contains no real accounts, products, or people.

## Repo map: what's here and where to look
```
roads/                                  ← repo root (all skill paths are relative to here)
├── README.md                           ← this file: folder map, flow, rules, contacts
├── RUN_OF_SHOW.md                      ← presenter script (demo only)
├── setup/
│   └── 01_setup.sql                    ← builds ROADS_DB.BANKMOD_SCHEMA, seeds 13 weekly batches + UAT, runs the pipeline
├── worksheets/
│   └── 02_review_worksheet.sql         ← ad-hoc analyst queries; the skill reviews them for the Review Notes tab
├── skills/
│   └── migration-batch-check/
│       └── SKILL.md                    ← the reusable batch check (parameters, stopping points, SQL, output)
├── templates/
│   └── batch_report_template.html      ← fixed report layout; the skill only swaps the report-data JSON
├── kb/
│   └── incidents/                      ← past incidents (one .md each); the skill matches recurring issues here
│       └── 2026-11-08-unmapped-product-code.md
└── reports/                            ← generated reports: migration_batch_check_<batch>_<zone>_<YYYYMMDD_HHMMSS>.html
```
**Where to look:**
- **To run a check:** use the `migration-batch-check` skill.
- **Before regenerating:** look in `reports/` and the `REPORT_REGISTRY` table first.
- **To understand a failure:** read `kb/incidents/` and the contacts below.
- **To add a new incident:** copy the format of the existing note into `kb/incidents/YYYY-MM-DD-<slug>.md`.

## Data objects (`ROADS_DB.BANKMOD_SCHEMA`)
| Object | Purpose |
|---|---|
| `BATCH_MANIFEST` | What the source said it sent: expected counts/balance, publish time, landing SLA |
| `SRC_ACCOUNT_EXTRACT` | Legacy source extract (step 1 input) |
| `LANDING_ACCOUNTS` | What actually arrived |
| `PRODUCT_XREF` | Legacy to target product mapping, **effective-dated** |
| `CONVERTED_ACCOUNTS` | Output: CONVERTED or PENDING_REVIEW |
| `CONVERSION_EXCEPTIONS` | Account-level failures with step + reason |
| `PIPELINE_RUN_LOG` | Step status, rows in/out, timings, query IDs |
| `BATCH_MILESTONES` | Dates that matter (pilot, outages, freezes, holidays), used to annotate trends |
| `REPORT_REGISTRY` | Every generated report, so the team can reuse it instead of regenerating |
| `BATCH_SEED_CONFIG` | Demo only: drives the synthetic data |

## What this pipeline does
Each **cutover batch** (`batch_date`) moves a set of legacy accounts into the target platform for one **data zone** (`PROD` or `UAT`). Our team does not produce the source data. We **validate** it before finance teams consume it.

> If the source says N accounts moved, we prove N landed, show where every account ended up, and say why any of them didn't make it.

## Flow
| # | Step | Object | Owner | What can go wrong |
|---|------|--------|-------|-------------------|
| 0 | Upstream publish | `BATCH_MANIFEST` | Source Systems team | Late publish, wrong expected counts |
| 1 | Landing check | `SRC_ACCOUNT_EXTRACT` → `LANDING_ACCOUNTS` | Data Platform / ingestion | Accounts lost in transit (`MISSING_ON_ARRIVAL`) |
| 2 | Product mapping | `PRODUCT_XREF` | Reference Data team | New or expired legacy code (`UNMAPPED_PRODUCT`) |
| 3 | Convert | `CONVERTED_ACCOUNTS` | ROADS (us) | Zero/negative balances held as `PENDING_REVIEW` |
| 4 | Publish to finance | `CONVERTED_ACCOUNTS` (status = CONVERTED) | ROADS (us) | Publishing before validation is complete |


## Rules
- **Funnel identity:** `source = arrived + lost_in_transit` and `arrived = converted + pending + failed`.
- **Balances:** reconcile within **$1.00** after accounting for pending, failed, and lost accounts.
- **Product mapping must be effective-dated:** join on `batch_date BETWEEN effective_from AND effective_to`. Never join on code alone.
- **Pending accounts are not failures.** They are held for review and must not be published.
- **Landing SLA:** 23:30 on `batch_date`.

## Who to contact
| Issue | Contact (role) | Channel |
|------|----------------|---------|
| Missing on arrival / late landing | Data Platform on-call | #roads-ingestion |
| Unmapped or expired product code | Reference Data owner | #roads-refdata |
| Expected counts look wrong | Source Systems liaison | #roads-source |
| Report or validation questions | ROADS validation lead | #roads-team |
| Go / no-go for finance | ROADS PM | Daily standup |

## Status definitions
- **GREEN:** every check passes.
- **AMBER:** all accounts are accounted for, some are held or failed with a known reason, and there is a fix path.
- **RED:** accounts or balance can't be explained, or there is a duplicate or publish integrity failure.

## History
Past incidents live in `kb/incidents/`. The `migration-batch-check` skill reads them to match recurring issues.
