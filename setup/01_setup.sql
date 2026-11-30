/* =====================================================================
   ROADS demo: Account Migration Cutover Batch pipeline (SYNTHETIC DATA)
   Run top-to-bottom in a worksheet on the DEMO account.
   Creates:  ROADS_DB.BANKMOD_SCHEMA  + tables, seed data, pipeline proc,
             and runs the pipeline for 13 weekly PROD batches + 1 UAT batch.
   All data is synthetic. No real accounts, products, or people.
   ===================================================================== */

CREATE WAREHOUSE IF NOT EXISTS ROADS_DEMO_WH
  WAREHOUSE_SIZE = XSMALL AUTO_SUSPEND = 60 AUTO_RESUME = TRUE INITIALLY_SUSPENDED = TRUE;
USE WAREHOUSE ROADS_DEMO_WH;

CREATE DATABASE IF NOT EXISTS ROADS_DB;
CREATE SCHEMA  IF NOT EXISTS ROADS_DB.BANKMOD_SCHEMA;
USE SCHEMA ROADS_DB.BANKMOD_SCHEMA;

/* ---------------------------------------------------------------------
   1. TABLES
   --------------------------------------------------------------------- */

-- Seed control: what each cutover batch looks like (drives synthetic data)
CREATE OR REPLACE TABLE BATCH_SEED_CONFIG (
  batch_date     DATE,
  data_zone      STRING,      -- PROD | UAT
  n_source       INT,         -- accounts in source extract
  n_new_code     INT,         -- accounts on the new product code PC_X9
  n_pending      INT,         -- accounts with zero/negative balance (held for review)
  n_lost         INT,         -- accounts that never arrive in landing
  landed_ts      TIMESTAMP_NTZ
);

INSERT INTO BATCH_SEED_CONFIG VALUES
  -- ramp-up
  ('2026-09-06','PROD',  500, 0, 1,  0,'2026-09-06 21:05:00'),   -- pilot batch
  ('2026-09-13','PROD', 1500, 0, 3,  0,'2026-09-13 21:20:00'),
  ('2026-09-20','PROD', 3200, 0, 6,  0,'2026-09-20 21:48:00'),
  ('2026-09-27','PROD', 5800, 0,11,  0,'2026-09-27 22:02:00'),
  ('2026-10-04','PROD', 8400, 0,16,  0,'2026-10-04 22:15:00'),
  ('2026-10-11','PROD', 9100, 0,18,640,'2026-10-12 01:15:00'),   -- CLIFF: landing outage, partial load
  ('2026-10-18','PROD',10900, 0,21,  0,'2026-10-18 22:30:00'),
  ('2026-10-25','PROD',12600, 0,24,  0,'2026-10-25 22:38:00'),
  ('2026-11-01','PROD',14250, 0,27,  0,'2026-11-01 23:05:00'),   -- PEAK volume
  -- steady state (backbook tapering)
  ('2026-11-08','PROD',11950, 6,22,  0,'2026-11-08 22:41:00'),   -- new code PC_X9 first seen
  ('2026-11-15','PROD',12210,18,25,  1,'2026-11-15 22:37:00'),
  ('2026-11-22','PROD',12305,22,27,  0,'2026-11-22 22:44:00'),
  ('2026-11-29','PROD',12480,37,30, 12,'2026-11-29 23:52:00'),   -- "yesterday" (AMBER): temp mapping expired
  ('2026-11-29','UAT',   500, 0, 2,  0,'2026-11-29 20:10:00');

-- Dates that matter (synthetic). Swap in the team's real cutover calendar if they share it.
CREATE OR REPLACE TABLE BATCH_MILESTONES (
  milestone_date DATE,
  label          STRING,
  kind           STRING     -- PLAN | INCIDENT | FREEZE | ISSUE | HOLIDAY
);
INSERT INTO BATCH_MILESTONES VALUES
  ('2026-09-06','Pilot batch','PLAN'),
  ('2026-10-11','Landing outage (partial load)','INCIDENT'),
  ('2026-11-01','Peak batch volume','PLAN'),
  ('2026-11-08','New legacy code PC_X9 first seen','ISSUE'),
  ('2026-11-25','Temporary PC_X9 mapping expired','ISSUE'),
  ('2026-11-26','Thanksgiving (holiday staffing)','HOLIDAY');

-- Upstream contract: what the source team says they sent
CREATE OR REPLACE TABLE BATCH_MANIFEST (
  batch_date            DATE,
  data_zone             STRING,
  expected_accounts     INT,
  expected_balance      NUMBER(18,2),
  upstream_published_ts TIMESTAMP_NTZ,
  landing_sla_ts        TIMESTAMP_NTZ,
  landed_ts             TIMESTAMP_NTZ
);

-- Step 1 input: legacy source extract
CREATE OR REPLACE TABLE SRC_ACCOUNT_EXTRACT (
  batch_date        DATE,
  data_zone         STRING,
  extract_seq       INT,
  src_acct_id       STRING,
  legacy_product_cd STRING,
  balance_amt       NUMBER(18,2),
  open_dt           DATE
);

-- Step 2: what actually arrived in the landing zone
CREATE OR REPLACE TABLE LANDING_ACCOUNTS (
  batch_date        DATE,
  data_zone         STRING,
  src_acct_id       STRING,
  legacy_product_cd STRING,
  balance_amt       NUMBER(18,2),
  open_dt           DATE,
  landed_ts         TIMESTAMP_NTZ
);

-- Reference data: legacy -> target product mapping (effective-dated)
CREATE OR REPLACE TABLE PRODUCT_XREF (
  legacy_product_cd STRING,
  target_product_cd STRING,
  target_product_desc STRING,
  effective_from    DATE,
  effective_to      DATE
);

INSERT INTO PRODUCT_XREF VALUES
  ('LP_CHK1','DDA_CHK_STD','Standard Checking',                 '2020-01-01','2026-06-30'),  -- historical row (fan-out trap)
  ('LP_CHK1','DDA_CHK_PLS','Checking Plus',                     '2026-07-01','9999-12-31'),
  ('LP_SAV1','SAV_STD',    'Standard Savings',                  '2020-01-01','9999-12-31'),
  ('LP_MMA1','MMA_STD',    'Money Market',                      '2020-01-01','9999-12-31'),
  ('LP_CD12','CD_12M',     '12-Month CD',                       '2020-01-01','9999-12-31'),
  ('PC_X9',  'SAV_HYB_TMP','Hybrid Savings (temporary mapping)','2026-11-09','2026-11-25');  -- expired before 11/29

-- Step 3 output: converted accounts (finance-ready)
CREATE OR REPLACE TABLE CONVERTED_ACCOUNTS (
  batch_date        DATE,
  data_zone         STRING,
  src_acct_id       STRING,
  target_acct_id    STRING,
  target_product_cd STRING,
  balance_amt       NUMBER(18,2),
  conversion_status STRING,   -- CONVERTED | PENDING_REVIEW
  pending_reason    STRING,
  converted_ts      TIMESTAMP_NTZ
);

-- Accounts that failed a pipeline step, with a reason
CREATE OR REPLACE TABLE CONVERSION_EXCEPTIONS (
  batch_date   DATE,
  data_zone    STRING,
  src_acct_id  STRING,
  failed_step  STRING,
  reason_cd    STRING,
  reason_desc  STRING,
  detected_ts  TIMESTAMP_NTZ
);

-- Operational log for every pipeline step
CREATE OR REPLACE TABLE PIPELINE_RUN_LOG (
  run_id       STRING,
  batch_date   DATE,
  data_zone    STRING,
  step_no      INT,
  step_name    STRING,
  step_status  STRING,        -- SUCCESS | WARN | FAIL
  rows_in      INT,
  rows_out     INT,
  started_ts   TIMESTAMP_NTZ,
  ended_ts     TIMESTAMP_NTZ,
  query_id     STRING
);

-- Shared index of generated reports so the team can reuse instead of regenerate
CREATE TABLE IF NOT EXISTS REPORT_REGISTRY (
  report_id       STRING,
  batch_date      DATE,
  data_zone       STRING,
  purpose         STRING,
  requested_by    STRING,
  generated_at    TIMESTAMP_NTZ,
  overall_status  STRING,
  report_path     STRING,
  pipeline_run_id STRING
);

/* ---------------------------------------------------------------------
   2. SEED DATA (deterministic, so every rehearsal gives the same numbers)
   --------------------------------------------------------------------- */

INSERT INTO SRC_ACCOUNT_EXTRACT
WITH g AS (
  SELECT ROW_NUMBER() OVER (ORDER BY SEQ4()) AS seq
  FROM TABLE(GENERATOR(ROWCOUNT => 15000))
)
SELECT
  c.batch_date,
  c.data_zone,
  g.seq,
  'SRC-' || TO_CHAR(c.batch_date,'YYYYMMDD') || '-' || LEFT(c.data_zone,1) || LPAD(g.seq::STRING,6,'0'),
  CASE WHEN g.seq <= c.n_new_code THEN 'PC_X9'
       ELSE DECODE(MOD(g.seq,4),0,'LP_CHK1',1,'LP_SAV1',2,'LP_MMA1','LP_CD12') END,
  CASE WHEN g.seq <= c.n_new_code               THEN 30000 + MOD(g.seq*7919, 5000)
       WHEN g.seq <= c.n_new_code + c.n_pending THEN -MOD(g.seq, 50)
       ELSE 100 + MOD(g.seq*104729 + DAYOFYEAR(c.batch_date)*7, 59900) + MOD(g.seq*31,100)/100 END,
  DATEADD(day, -MOD(g.seq*13, 3650), c.batch_date)
FROM BATCH_SEED_CONFIG c
JOIN g ON g.seq <= c.n_source;

-- Landing: the last n_lost accounts of each batch never arrive
INSERT INTO LANDING_ACCOUNTS
SELECT s.batch_date, s.data_zone, s.src_acct_id, s.legacy_product_cd, s.balance_amt, s.open_dt, c.landed_ts
FROM SRC_ACCOUNT_EXTRACT s
JOIN BATCH_SEED_CONFIG c ON c.batch_date = s.batch_date AND c.data_zone = s.data_zone
WHERE s.extract_seq <= c.n_source - c.n_lost;

INSERT INTO BATCH_MANIFEST
SELECT s.batch_date, s.data_zone, COUNT(*), SUM(s.balance_amt),
       DATEADD(minute,-75, c.landed_ts),
       TIMESTAMP_NTZ_FROM_PARTS(s.batch_date, TIME '23:30:00'),
       c.landed_ts
FROM SRC_ACCOUNT_EXTRACT s
JOIN BATCH_SEED_CONFIG c ON c.batch_date = s.batch_date AND c.data_zone = s.data_zone
GROUP BY s.batch_date, s.data_zone, c.landed_ts;

/* ---------------------------------------------------------------------
   3. THE PIPELINE (stored procedure, one call per batch + zone)
   Steps: 1_LANDING_CHECK -> 2_PRODUCT_MAPPING -> 3_CONVERT -> 4_PUBLISH
   --------------------------------------------------------------------- */

CREATE OR REPLACE PROCEDURE SP_RUN_CONVERSION(P_BATCH DATE, P_ZONE STRING)
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
  v_run   STRING DEFAULT UUID_STRING();
  v_t0    TIMESTAMP_NTZ;
  v_in    INT;
  v_out   INT;
  v_qid   STRING;
  v_land  INT;
  v_conv  INT;
BEGIN
  DELETE FROM CONVERSION_EXCEPTIONS WHERE batch_date = :P_BATCH AND data_zone = :P_ZONE;
  DELETE FROM CONVERTED_ACCOUNTS    WHERE batch_date = :P_BATCH AND data_zone = :P_ZONE;

  -- STEP 1: did everything the source sent actually land?
  v_t0 := CURRENT_TIMESTAMP();
  SELECT COUNT(*) INTO :v_in  FROM SRC_ACCOUNT_EXTRACT WHERE batch_date = :P_BATCH AND data_zone = :P_ZONE;
  SELECT COUNT(*) INTO :v_out FROM LANDING_ACCOUNTS    WHERE batch_date = :P_BATCH AND data_zone = :P_ZONE;
  INSERT INTO CONVERSION_EXCEPTIONS
    SELECT s.batch_date, s.data_zone, s.src_acct_id, '1_LANDING_CHECK', 'MISSING_ON_ARRIVAL',
           'Present in source extract but not in landing zone', CURRENT_TIMESTAMP()
    FROM SRC_ACCOUNT_EXTRACT s
    LEFT JOIN LANDING_ACCOUNTS l
      ON l.src_acct_id = s.src_acct_id AND l.batch_date = s.batch_date AND l.data_zone = s.data_zone
    WHERE s.batch_date = :P_BATCH AND s.data_zone = :P_ZONE AND l.src_acct_id IS NULL;
  v_qid := LAST_QUERY_ID();
  INSERT INTO PIPELINE_RUN_LOG VALUES (:v_run, :P_BATCH, :P_ZONE, 1, '1_LANDING_CHECK',
    IFF(:v_in = :v_out, 'SUCCESS', 'WARN'), :v_in, :v_out, :v_t0, CURRENT_TIMESTAMP(), :v_qid);

  -- STEP 2: every landed account needs an effective product mapping
  v_t0 := CURRENT_TIMESTAMP();
  INSERT INTO CONVERSION_EXCEPTIONS
    SELECT l.batch_date, l.data_zone, l.src_acct_id, '2_PRODUCT_MAPPING', 'UNMAPPED_PRODUCT',
           'No effective PRODUCT_XREF row for legacy code ' || l.legacy_product_cd, CURRENT_TIMESTAMP()
    FROM LANDING_ACCOUNTS l
    WHERE l.batch_date = :P_BATCH AND l.data_zone = :P_ZONE
      AND NOT EXISTS (
        SELECT 1 FROM PRODUCT_XREF x
        WHERE x.legacy_product_cd = l.legacy_product_cd
          AND l.batch_date BETWEEN x.effective_from AND x.effective_to);
  v_qid := LAST_QUERY_ID();
  SELECT COUNT(*) INTO :v_out FROM CONVERSION_EXCEPTIONS
    WHERE batch_date = :P_BATCH AND data_zone = :P_ZONE AND reason_cd = 'UNMAPPED_PRODUCT';
  SELECT COUNT(*) INTO :v_land FROM LANDING_ACCOUNTS WHERE batch_date = :P_BATCH AND data_zone = :P_ZONE;
  INSERT INTO PIPELINE_RUN_LOG VALUES (:v_run, :P_BATCH, :P_ZONE, 2, '2_PRODUCT_MAPPING',
    IFF(:v_out = 0, 'SUCCESS', 'FAIL'), :v_land, :v_land - :v_out, :v_t0, CURRENT_TIMESTAMP(), :v_qid);

  -- STEP 3: convert mapped accounts; zero/negative balances are held for review
  v_t0 := CURRENT_TIMESTAMP();
  INSERT INTO CONVERTED_ACCOUNTS
    SELECT l.batch_date, l.data_zone, l.src_acct_id,
           'TGT-' || UPPER(LEFT(MD5(l.src_acct_id), 10)),
           x.target_product_cd, l.balance_amt,
           IFF(l.balance_amt > 0, 'CONVERTED', 'PENDING_REVIEW'),
           IFF(l.balance_amt > 0, NULL, 'ZERO_OR_NEGATIVE_BALANCE'),
           CURRENT_TIMESTAMP()
    FROM LANDING_ACCOUNTS l
    JOIN PRODUCT_XREF x
      ON x.legacy_product_cd = l.legacy_product_cd
     AND l.batch_date BETWEEN x.effective_from AND x.effective_to
    WHERE l.batch_date = :P_BATCH AND l.data_zone = :P_ZONE
    QUALIFY ROW_NUMBER() OVER (PARTITION BY l.src_acct_id ORDER BY x.effective_from DESC) = 1;
  v_qid := LAST_QUERY_ID();
  SELECT COUNT(*) INTO :v_out FROM CONVERTED_ACCOUNTS WHERE batch_date = :P_BATCH AND data_zone = :P_ZONE;
  INSERT INTO PIPELINE_RUN_LOG VALUES (:v_run, :P_BATCH, :P_ZONE, 3, '3_CONVERT', 'SUCCESS',
    :v_land, :v_out, :v_t0, CURRENT_TIMESTAMP(), :v_qid);
  v_conv := v_out;

  -- STEP 4: publish to finance (converted only; pending held back)
  v_t0 := CURRENT_TIMESTAMP();
  SELECT COUNT(*) INTO :v_out FROM CONVERTED_ACCOUNTS
    WHERE batch_date = :P_BATCH AND data_zone = :P_ZONE AND conversion_status = 'CONVERTED';
  INSERT INTO PIPELINE_RUN_LOG VALUES (:v_run, :P_BATCH, :P_ZONE, 4, '4_PUBLISH', 'SUCCESS',
    :v_conv, :v_out, :v_t0, CURRENT_TIMESTAMP(), NULL);

  RETURN 'run_id=' || v_run || ' batch=' || P_BATCH || ' zone=' || P_ZONE;
END;
$$;

/* ---------------------------------------------------------------------
   4. RUN THE PIPELINE
   --------------------------------------------------------------------- */
-- Runs every seeded batch in order
EXECUTE IMMEDIATE $$
DECLARE c CURSOR FOR SELECT batch_date, data_zone FROM BATCH_SEED_CONFIG ORDER BY data_zone, batch_date;
  v_b DATE;
  v_z STRING;
BEGIN
  FOR r IN c DO
    v_b := r.batch_date;
    v_z := r.data_zone;
    CALL SP_RUN_CONVERSION(:v_b, :v_z);
  END FOR;
  RETURN 'all batches processed';
END;
$$;

/* ---------------------------------------------------------------------
   5. SANITY CHECK  (expected for 2026-11-29 PROD:
      source 12,480 | arrived 12,468 | converted 12,401 | pending 30 | failed 37)
   --------------------------------------------------------------------- */
SELECT m.batch_date, m.data_zone,
       m.expected_accounts                                                   AS source_accts,
       (SELECT COUNT(*) FROM LANDING_ACCOUNTS l WHERE l.batch_date=m.batch_date AND l.data_zone=m.data_zone) AS arrived,
       (SELECT COUNT_IF(conversion_status='CONVERTED')      FROM CONVERTED_ACCOUNTS c WHERE c.batch_date=m.batch_date AND c.data_zone=m.data_zone) AS converted,
       (SELECT COUNT_IF(conversion_status='PENDING_REVIEW') FROM CONVERTED_ACCOUNTS c WHERE c.batch_date=m.batch_date AND c.data_zone=m.data_zone) AS pending,
       (SELECT COUNT_IF(reason_cd='UNMAPPED_PRODUCT')       FROM CONVERSION_EXCEPTIONS e WHERE e.batch_date=m.batch_date AND e.data_zone=m.data_zone) AS failed_mapping,
       (SELECT COUNT_IF(reason_cd='MISSING_ON_ARRIVAL')     FROM CONVERSION_EXCEPTIONS e WHERE e.batch_date=m.batch_date AND e.data_zone=m.data_zone) AS lost_in_transit
FROM BATCH_MANIFEST m
ORDER BY m.data_zone, m.batch_date;

/* OPTIONAL: stage the "someone already ran this" reuse moment before the demo
INSERT INTO REPORT_REGISTRY VALUES (UUID_STRING(),'2026-11-29','PROD','standup','ANALYST_A',
  '2026-11-30 07:42:00','AMBER','reports/migration_batch_check_2026-11-29_PROD_20261130_074200.html',NULL);
*/
