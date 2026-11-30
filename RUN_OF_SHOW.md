# ROADS demo: run of show (~10 min + Q&A)

**Before the meeting**
1. Run `setup/01_setup.sql`. The sanity query should show 11/29 PROD as 12,480 / 12,468 / 12,401 / 30 / 37 failed / 12 lost.
2. Run `worksheets/02_review_worksheet.sql` twice, so runtime comparisons exist.
3. Optional: uncomment the registry insert at the end of setup to stage the "already ran" moment.
4. Rehearse 3 times. Count the approval clicks (target ≤ 4). Keep the backup report open in a tab.

| Time | Beat | On screen | Say |
|---|---|---|---|
| 0:00–1:30 | Why CoCo | Snowsight home | "The models are similar to what many of you use in Claude Code. The difference is the harness: CoCo starts inside your role, your data, and your governance." |
| 1:30–3:00 | Interfaces | Home, then worksheet | "Role, warehouse, and schema are already set. You're in your authorized environment before you type." |
| 3:00–4:00 | The problem | `README.md` repo map, then the worksheet | "Teams like Tina's prove every account in a cutover batch landed. Today: ad-hoc queries, every morning." |
| 4:00–4:45 | Build once | `SKILL.md` and the incident note | "Written once, shared. It knows the flow, the rules, the owners, and what broke last time." |
| 4:45–8:00 | Run it | **"Run the batch check for yesterday in PROD"** | **Stop 1:** "It tells me what 'yesterday' resolved to." **Stop 2** (if staged): "Someone already ran this. Reuse it instead of regenerating." While it runs: "Aggregates only, under my role." **Stop 4:** "Human in the loop. Nothing is written until I approve." |
| 8:00–9:00 | Output | Exec, then Ops, then Review Notes | **Trend:** "Pilot, then the peak, then the 10/11 outage cliff; this week's uptick lines up with the mapping expiry." **Exec:** "AMBER, 99.4% converted, every dollar explained." **Ops:** "Same root cause as 11/08." **Notes:** "Q3 said RECONCILED. It wasn't." |
| 9:00–9:45 | What's next | — | "Pending approval: tasks (this lands at 7am), CoCo automations, git (reports and incident notes checked in for the team)." |
| 9:45–10:00 | Close | Signup sheet | "Claude Code can do some of this. Here, the guardrails, Snowflake context, and your access controls come built in." |

**Fallback:** if a step stalls for more than 45 seconds, open `reports/migration_batch_check_2026-11-29_PROD_20261130_074500.html` and narrate from it.
