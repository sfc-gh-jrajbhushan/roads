-- ============================================================
--  my_batch_checks.sql   (the "before" worksheet: messy on purpose)
--  Synthetic ROADS demo data. Each query is tagged so the skill can
--  compare how long it ran against the previous run.
-- ============================================================
USE WAREHOUSE ROADS_DEMO_WH;
USE SCHEMA ROADS_DB.BANKMOD_SCHEMA;

-- Change these to look at a different batch (e.g. '2026-11-22' for last week).
-- The skill doesn't use this worksheet to calculate anything; it only reviews these queries.
SET batch_date = '2026-11-29';
SET data_zone  = 'PROD';

-- ------------------------------------------------------------
-- Q1  converted accounts + balance by target product
-- ------------------------------------------------------------
ALTER SESSION SET QUERY_TAG = 'roads_review:Q1_product_totals';
select c.batch_date, x.target_product_desc,
       count(*) as accts, sum(c.balance_amt) as bal
 from CONVERTED_ACCOUNTS c
 join LANDING_ACCOUNTS l 
   on l.src_acct_id = c.src_acct_id
 left join PRODUCT_XREF x 
   on x.legacy_product_cd = l.legacy_product_cd   -- todo: dates??
where c.batch_date = $batch_date 
  and c.data_zone = $data_zone
group by 1,2
order by 1,2;

-- ------------------------------------------------------------
-- Q2  landed accounts by mapped product (for the PM deck)
-- ------------------------------------------------------------
ALTER SESSION SET QUERY_TAG = 'roads_review:Q2_landed_by_product';
select x.target_product_cd, count(*) accts, sum(l.balance_amt) bal
  from LANDING_ACCOUNTS l
  left join PRODUCT_XREF x
    on x.legacy_product_cd = l.legacy_product_cd
   and l.batch_date between x.effective_from and x.effective_to
 where l.batch_date = $batch_date 
   and l.data_zone = $data_zone
group by 1
order by 2 desc;

-- ------------------------------------------------------------
-- Q3  "reconciliation" (source vs converted)
-- ------------------------------------------------------------
ALTER SESSION SET QUERY_TAG = 'roads_review:Q3_recon';
select m.expected_accounts,
       (select count(*) from CONVERTED_ACCOUNTS
         where batch_date = m.batch_date and data_zone = m.data_zone) as converted,
       iff(converted >= m.expected_accounts * 0.99, 'RECONCILED', 'CHECK') as status
 from BATCH_MANIFEST m
where m.batch_date = $batch_date 
  and m.data_zone = $data_zone;

-- ------------------------------------------------------------
-- Q4  accounts per batch, parsed from the account id
-- ------------------------------------------------------------
ALTER SESSION SET QUERY_TAG = 'roads_review:Q4_batch_from_id';
with a as (
  select distinct *, regexp_substr(src_acct_id, 'SRC-([0-9]{8})', 1, 1, 'e') as id_batch
    from LANDING_ACCOUNTS
), b as (
  select distinct *, regexp_substr(src_acct_id, 'SRC-([0-9]{8})', 1, 1, 'e') as id_batch2
    from a
)
select distinct id_batch, count(*) as accts
  from b
 where regexp_substr(src_acct_id, 'SRC-([0-9]{8})', 1, 1, 'e') is not null
 group by id_batch
 order by 1;

-- ------------------------------------------------------------
-- Q5  latest batch summary (copy/paste every morning)
-- ------------------------------------------------------------
ALTER SESSION SET QUERY_TAG = 'roads_review:Q5_latest_batch';
select batch_date, count(*) accts, sum(balance_amt) bal
  from CONVERTED_ACCOUNTS
 where batch_date = (select max(batch_date) from CONVERTED_ACCOUNTS)
 group by 1;
-- select ... where batch_date = '2026-11-22'   -- last week's, keep for now

ALTER SESSION UROADS_DBNSET QUERY_TAG;
