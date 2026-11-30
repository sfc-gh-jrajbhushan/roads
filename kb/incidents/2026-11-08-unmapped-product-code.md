# Incident 2026-11-08: Unmapped product code PC_X9

**Batch:** 2026-11-08 · **Zone:** PROD · **Status:** Resolved (temporary fix) · **Severity:** AMBER

## Symptom
6 accounts failed at step `2_PRODUCT_MAPPING` with `UNMAPPED_PRODUCT`. They were legacy code `PC_X9`, a new hybrid savings product that the source started sending without notice.

## Confirmation
- `CONVERSION_EXCEPTIONS` where `reason_cd = 'UNMAPPED_PRODUCT'` returned 6 rows, all `PC_X9`.
- `PRODUCT_XREF` had no row for `PC_X9`.

## Fix applied
- Reference Data added a **temporary** mapping `PC_X9 → SAV_HYB_TMP`, effective **2026-11-09 → 2026-11-25**, while the permanent target product was finalized.
- The 6 accounts were reprocessed in the next batch.

## Follow-up (OPEN)
- Permanent mapping for `PC_X9` to be added **before 2026-11-25**. Owner: Reference Data.
- Ask the source team for advance notice of new product codes.

## Lesson
Temporary reference-data mappings need an expiry alert. If the permanent row isn't in place by the end date, the next batch will fail the same way.
