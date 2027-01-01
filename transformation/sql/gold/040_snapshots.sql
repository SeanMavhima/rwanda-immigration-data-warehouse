-- =============================================================================
-- GOLD 040: PERIODIC SNAPSHOTS, FACTLESS COVERAGE AND REFERENCE BRIDGES
-- Rebuilt in full on every run that transforms data: they are derived, small relative to
-- the transaction facts, and a full rebuild is idempotent by construction.
-- Month ends are Africa/Kigali month ends.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- fact_application_backlog_monthly: work in progress at each month end.
-- An application is open at month end E when submitted <= E and (not decided, or
-- decided after E). Instead of a months x applications cross join, each application
-- expands only to the months it stayed open (most visas are decided within hours).
-- ---------------------------------------------------------------------------
TRUNCATE gold.fact_application_backlog_monthly;

CREATE TEMP TABLE _f ON COMMIT DROP AS
SELECT f.organisation_sk, f.service_sk, s.charter_target_days,
       f.submitted_at, CASE WHEN f.is_decided THEN coalesce(f.decision_at, f.submitted_at) END AS closed_at,
       date_trunc('month', f.submitted_at AT TIME ZONE 'Africa/Kigali')::date AS submit_month
FROM gold.fact_application f JOIN gold.dim_service s ON s.service_sk = f.service_sk;

-- The data horizon is the month of the latest submission. Sources occasionally carry decisions
-- dated after it (scheduled or back-office dates); as at the horizon month end those
-- applications are still open, so they count in the backlog and no snapshot runs past it.
CREATE TEMP TABLE _bounds ON COMMIT DROP AS
SELECT min(submit_month) AS first_month, max(submit_month) AS last_month
FROM _f;

INSERT INTO gold.fact_application_backlog_monthly (snapshot_month, snapshot_date_key, organisation_sk, service_sk,
       received_in_month, decided_in_month, backlog_open, backlog_over_target, open_age_days_sum, oldest_open_days, etl_run_id)
WITH open_rows AS (
  SELECT f.organisation_sk, f.service_sk, gs.m::date AS m, f.charter_target_days,
         extract(epoch FROM (((gs.m + interval '1 month')::timestamp AT TIME ZONE 'Africa/Kigali') - f.submitted_at)) / 86400 AS age_days
  FROM _f f CROSS JOIN _bounds b
  CROSS JOIN LATERAL generate_series(
      f.submit_month,
      CASE WHEN f.closed_at IS NULL THEN b.last_month
           ELSE (date_trunc('month', f.closed_at AT TIME ZONE 'Africa/Kigali') - interval '1 month')::date END,
      interval '1 month') AS gs(m)
), flows AS (
  SELECT organisation_sk, service_sk, submit_month AS m, count(*) AS received, 0 AS decided FROM _f GROUP BY 1,2,3
  UNION ALL
  SELECT organisation_sk, service_sk, date_trunc('month', closed_at AT TIME ZONE 'Africa/Kigali')::date, 0, count(*)
  FROM _f WHERE closed_at IS NOT NULL GROUP BY 1,2,3
), levels AS (
  SELECT organisation_sk, service_sk, m, count(*) AS open_n,
         count(*) FILTER (WHERE age_days > charter_target_days) AS over_n,
         sum(age_days) AS age_sum, max(age_days) AS age_max
  FROM open_rows GROUP BY 1,2,3
), flows_agg AS (
  SELECT organisation_sk, service_sk, m, sum(received) AS received, sum(decided) AS decided FROM flows GROUP BY 1,2,3
)
SELECT m, to_char((m + interval '1 month - 1 day')::date, 'YYYYMMDD')::int, organisation_sk, service_sk,
       coalesce(fa.received, 0), coalesce(fa.decided, 0),
       coalesce(l.open_n, 0), coalesce(l.over_n, 0), round(coalesce(l.age_sum, 0)::numeric, 2), round(l.age_max::numeric, 2),
       current_setting('ridwip.run_id')::bigint
FROM flows_agg fa
FULL JOIN levels l USING (organisation_sk, service_sk, m)
WHERE m <= (SELECT last_month FROM _bounds);

-- ---------------------------------------------------------------------------
-- fact_permit_stock_monthly: approved permits valid at each month end (E):
-- valid_from <= E < valid_to. Inverted ranges (a known source defect) are excluded.
-- ---------------------------------------------------------------------------
TRUNCATE gold.fact_permit_stock_monthly;

INSERT INTO gold.fact_permit_stock_monthly (snapshot_month, snapshot_date_key, service_category_sk, nationality_sk,
       permits_in_force, expiring_within_90d, issued_in_month, etl_run_id)
WITH p AS (
  SELECT f.service_category_sk, f.nationality_sk, f.valid_from_date AS vf, f.valid_to_date AS vt
  FROM gold.fact_application f
  WHERE f.source_system = 'permit_sys' AND f.is_approved AND f.valid_from_date IS NOT NULL
    AND f.valid_to_date > f.valid_from_date
), last_m AS (SELECT last_month FROM _bounds), stock AS (
  SELECT p.service_category_sk, p.nationality_sk, gs.m::date AS m,
         count(*) FILTER (WHERE p.vf <= (gs.m + interval '1 month - 1 day')::date AND p.vt > (gs.m + interval '1 month - 1 day')::date) AS in_force,
         count(*) FILTER (WHERE p.vf <= (gs.m + interval '1 month - 1 day')::date AND p.vt > (gs.m + interval '1 month - 1 day')::date
                            AND p.vt <= (gs.m + interval '1 month - 1 day')::date + 90) AS expiring,
         count(*) FILTER (WHERE date_trunc('month', p.vf)::date = gs.m) AS issued
  FROM p CROSS JOIN last_m
  CROSS JOIN LATERAL generate_series(date_trunc('month', p.vf)::date,
                                     least(date_trunc('month', p.vt - 1)::date, last_m.last_month), interval '1 month') AS gs(m)
  GROUP BY 1,2,3
)
SELECT m, to_char((m + interval '1 month - 1 day')::date, 'YYYYMMDD')::int, service_category_sk, nationality_sk,
       in_force, expiring, issued, current_setting('ridwip.run_id')::bigint
FROM stock;

-- ---------------------------------------------------------------------------
-- fact_service_coverage (factless) and bridge_mission_country, from reference data.
-- ---------------------------------------------------------------------------
TRUNCATE gold.fact_service_coverage;
INSERT INTO gold.fact_service_coverage (organisation_sk, service_sk, valid_from_date_key, valid_to_date_key, capability, etl_run_id)
SELECT o.organisation_sk, s.service_sk, to_char(c.effective_from, 'YYYYMMDD')::int, to_char(c.effective_to, 'YYYYMMDD')::int,
       c.capability, current_setting('ridwip.run_id')::bigint
FROM ref.org_service_capability c
JOIN gold.dim_organisation o ON o.org_code = c.org_code
JOIN gold.dim_service s ON s.service_code = c.service_code;

TRUNCATE gold.bridge_mission_country;
INSERT INTO gold.bridge_mission_country (organisation_sk, country_sk, is_resident, basis, valid_from, valid_to, source_code)
SELECT o.organisation_sk, c.country_sk, a.is_resident, a.basis, a.effective_from, a.effective_to, a.source_code
FROM ref.mission_accreditation a
JOIN gold.dim_organisation o ON o.org_code = a.mission_code
JOIN gold.dim_country c ON c.iso3 = a.country_iso3;
