-- =============================================================================
-- RIDWIP: DATA MARTS
-- -----------------------------------------------------------------------------
--   mart_ops        Immigration Operations Data Mart
--   mart_border     Border Movement Analytics Data Mart
--   mart_revenue    Revenue Data Mart
--   mart_strategic  Management and Strategic Reporting Data Mart
-- Pattern
--   mv_*  materialised aggregates, owned by ridwip_owner, NOT granted to users
--   views without the mv_ prefix are what roles query. They apply
--         (a) organisational scope (ridwip.org_scope session setting) and
--         (b) small-cell suppression (counts < 10 hidden) where cells are fine-grained.
-- No mart exposes a person-level row.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Organisational scope helpers (fail closed when the scope is unset)
-- ---------------------------------------------------------------------------
-- PARALLEL SAFE: these scope functions only read session settings and dim_organisation. If
-- they were left PARALLEL UNSAFE (the default), no query on an RLS-protected fact could use
-- parallel workers: measured at 10M rows, Q2 took 11.4 s serial vs 3.6 s parallel
-- (docs/testing/performance-results.md §4).
CREATE OR REPLACE FUNCTION gold.org_scope_allows(p_org_code text) RETURNS boolean
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT CASE
           WHEN coalesce(current_setting('ridwip.org_scope', true), '') = '' THEN false
           WHEN current_setting('ridwip.org_scope', true) = 'ALL' THEN true
           ELSE p_org_code = ANY (string_to_array(current_setting('ridwip.org_scope', true), ','))
         END
$$;

CREATE OR REPLACE FUNCTION gold.allowed_org_sks() RETURNS integer[]
LANGUAGE sql STABLE PARALLEL SAFE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT CASE WHEN current_setting('ridwip.org_scope', true) = 'ALL'
              THEN NULL::integer[]     -- NULL means "all" (see policies)
              ELSE coalesce((SELECT array_agg(organisation_sk) FROM gold.dim_organisation
                              WHERE gold.org_scope_allows(org_code)), '{}') END
$$;

CREATE OR REPLACE FUNCTION gold.suppress(p_count bigint, p_threshold int DEFAULT 10) RETURNS bigint
LANGUAGE sql IMMUTABLE AS $$ SELECT CASE WHEN p_count < p_threshold THEN NULL ELSE p_count END $$;

-- ===========================================================================
-- 1. IMMIGRATION OPERATIONS MART
-- ===========================================================================
CREATE MATERIALIZED VIEW mart_ops.mv_application_monthly AS
SELECT d.month_start,
       s.service_code, s.service_name,
       sc.category_code, sc.category_name,
       ch.channel_code,
       o.org_code, o.org_name,
       count(*)                                         AS received,
       count(*) FILTER (WHERE f.is_decided)             AS decided,
       count(*) FILTER (WHERE f.is_approved)            AS approved,
       count(*) FILTER (WHERE f.is_rejected)            AS rejected,
       count(*) FILTER (WHERE NOT f.is_decided)         AS pending,
       sum(f.processing_days) FILTER (WHERE f.is_decided) AS total_processing_days,
       count(*) FILTER (WHERE f.within_charter_target)  AS within_target,
       sum(f.fee_amount_usd)                            AS fees_usd
FROM gold.fact_application f
JOIN gold.dim_date d              ON d.date_key = f.submitted_date_key
JOIN gold.dim_service s           ON s.service_sk = f.service_sk
JOIN gold.dim_service_category sc ON sc.service_category_sk = f.service_category_sk
JOIN gold.dim_channel ch          ON ch.channel_sk = f.channel_sk
JOIN gold.dim_organisation o      ON o.organisation_sk = f.organisation_sk
GROUP BY 1,2,3,4,5,6,7,8
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_ops.mv_application_monthly (month_start, service_code, category_code, channel_code, org_code);

-- Percentiles cannot be summed, so they are pre-computed at service × month grain.
CREATE MATERIALIZED VIEW mart_ops.mv_processing_time_monthly AS
SELECT dd.month_start, s.service_code, s.service_name, s.charter_target_days,
       count(*)                                                        AS decided,
       round(avg(f.processing_days), 2)                                AS avg_days,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY f.processing_days)::numeric, 2) AS p50_days,
       round(percentile_cont(0.9) WITHIN GROUP (ORDER BY f.processing_days)::numeric, 2) AS p90_days,
       round(100.0 * count(*) FILTER (WHERE f.within_charter_target) / count(*), 1)      AS pct_within_target
FROM gold.fact_application f
JOIN gold.dim_date dd   ON dd.date_key = f.decision_date_key
JOIN gold.dim_service s ON s.service_sk = f.service_sk
WHERE f.is_decided
GROUP BY 1,2,3,4
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_ops.mv_processing_time_monthly (month_start, service_code);

CREATE VIEW mart_ops.application_monthly WITH (security_barrier) AS
SELECT month_start, service_code, service_name, category_code, category_name, channel_code, org_code, org_name,
       received, decided, approved, rejected, pending, total_processing_days, within_target, fees_usd
FROM mart_ops.mv_application_monthly
WHERE gold.org_scope_allows(org_code);

CREATE VIEW mart_ops.processing_time_monthly AS
SELECT * FROM mart_ops.mv_processing_time_monthly;

-- ===========================================================================
-- 2. BORDER MOVEMENT ANALYTICS MART
-- ===========================================================================
CREATE MATERIALIZED VIEW mart_border.mv_movement_daily AS
SELECT f.movement_date, d.month_start, d.day_of_week,
       bp.post_code, bp.post_name, bp.post_type, o.org_code,
       mp.direction, mp.transport_mode,
       c.nationality_group,
       sum(f.movement_count)                                 AS movements,
       sum(f.movement_count) FILTER (WHERE f.is_late_arrival) AS late_arrivals
FROM gold.fact_border_movement f
JOIN gold.dim_date d             ON d.date_key = f.date_key
JOIN gold.dim_border_post bp     ON bp.border_post_sk = f.border_post_sk
JOIN gold.dim_organisation o     ON o.organisation_sk = f.organisation_sk
JOIN gold.dim_movement_profile mp ON mp.movement_profile_sk = f.movement_profile_sk
JOIN gold.dim_country c          ON c.country_sk = f.nationality_sk
GROUP BY 1,2,3,4,5,6,7,8,9,10
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_border.mv_movement_daily (movement_date, post_code, direction, transport_mode, nationality_group);
CREATE INDEX ON mart_border.mv_movement_daily (month_start);

CREATE MATERIALIZED VIEW mart_border.mv_movement_monthly_nationality AS
SELECT d.month_start, o.org_code, bp.post_code, mp.direction,
       c.iso3 AS nationality_iso3, c.country_name AS nationality_name, c.region, c.nationality_group,
       sum(f.movement_count) AS movements
FROM gold.fact_border_movement f
JOIN gold.dim_date d              ON d.date_key = f.date_key
JOIN gold.dim_border_post bp      ON bp.border_post_sk = f.border_post_sk
JOIN gold.dim_organisation o      ON o.organisation_sk = f.organisation_sk
JOIN gold.dim_movement_profile mp ON mp.movement_profile_sk = f.movement_profile_sk
JOIN gold.dim_country c           ON c.country_sk = f.nationality_sk
GROUP BY 1,2,3,4,5,6,7,8
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_border.mv_movement_monthly_nationality (month_start, post_code, direction, nationality_iso3);

CREATE MATERIALIZED VIEW mart_border.mv_hourly_profile AS
SELECT bp.post_code, o.org_code, d.day_of_week, t.hour_of_day,
       sum(f.movement_count)                                   AS movements,
       count(DISTINCT f.movement_date)                         AS days_observed
FROM gold.fact_border_movement f
JOIN gold.dim_date d          ON d.date_key = f.date_key
JOIN gold.dim_time t          ON t.time_key = f.time_key
JOIN gold.dim_border_post bp  ON bp.border_post_sk = f.border_post_sk
JOIN gold.dim_organisation o  ON o.organisation_sk = f.organisation_sk
GROUP BY 1,2,3,4
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_border.mv_hourly_profile (post_code, day_of_week, hour_of_day);

CREATE MATERIALIZED VIEW mart_border.mv_flight_daily AS
SELECT d.full_date AS flight_date, d.month_start, f.direction,
       count(*) AS flights, sum(f.passengers_total) AS passengers, sum(f.crew_total) AS crew
FROM gold.fact_flight_movement f JOIN gold.dim_date d ON d.date_key = f.date_key
GROUP BY 1,2,3
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_border.mv_flight_daily (flight_date, direction);

CREATE VIEW mart_border.movement_daily WITH (security_barrier) AS
SELECT movement_date, month_start, day_of_week, post_code, post_name, post_type, direction, transport_mode,
       nationality_group, movements, late_arrivals
FROM mart_border.mv_movement_daily WHERE gold.org_scope_allows(org_code);

-- Fine-grained cells (post × nationality × month) are suppressed below 10.
CREATE VIEW mart_border.movement_by_nationality WITH (security_barrier) AS
SELECT month_start, post_code, direction, nationality_iso3, nationality_name, region, nationality_group,
       gold.suppress(movements) AS movements,
       (movements < 10)         AS is_suppressed
FROM mart_border.mv_movement_monthly_nationality WHERE gold.org_scope_allows(org_code);

CREATE VIEW mart_border.hourly_profile WITH (security_barrier) AS
SELECT post_code, day_of_week, hour_of_day, movements, days_observed,
       round(movements::numeric / NULLIF(days_observed,0), 1) AS avg_movements_per_day
FROM mart_border.mv_hourly_profile WHERE gold.org_scope_allows(org_code);

CREATE VIEW mart_border.flight_daily AS SELECT * FROM mart_border.mv_flight_daily;

-- ===========================================================================
-- 3. REVENUE MART
-- ===========================================================================
CREATE MATERIALIZED VIEW mart_revenue.mv_revenue_daily AS
SELECT d.full_date AS revenue_date, d.month_start, d.fiscal_year,
       s.service_code, s.service_name, ch.channel_code,
       count(*) FILTER (WHERE NOT f.is_reversal) AS transactions,
       count(*) FILTER (WHERE f.is_reversal)     AS reversals,
       sum(f.amount_usd)                          AS amount_usd,
       sum(f.amount_rwf)                          AS amount_rwf
FROM gold.fact_revenue f
JOIN gold.dim_date d    ON d.date_key = f.date_key
JOIN gold.dim_service s ON s.service_sk = f.service_sk
JOIN gold.dim_channel ch ON ch.channel_sk = f.channel_sk
GROUP BY 1,2,3,4,5,6
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_revenue.mv_revenue_daily (revenue_date, service_code, channel_code);

CREATE VIEW mart_revenue.revenue_daily AS SELECT * FROM mart_revenue.mv_revenue_daily;

-- ===========================================================================
-- 4. MANAGEMENT AND STRATEGIC REPORTING MART
-- ===========================================================================
-- Long-format monthly indicator series (also the forecasting input).
CREATE MATERIALIZED VIEW mart_strategic.mv_monthly_indicator AS
SELECT month_start, 'APPLICATIONS_' || service_code AS indicator_code, sum(received)::numeric AS value
  FROM mart_ops.mv_application_monthly GROUP BY 1,2
UNION ALL
SELECT month_start, 'APPROVALS_' || service_code, sum(approved)::numeric
  FROM mart_ops.mv_application_monthly GROUP BY 1,2
UNION ALL
SELECT month_start, 'MOVEMENTS_' || direction, sum(movements)::numeric
  FROM mart_border.mv_movement_daily GROUP BY 1,2
UNION ALL
SELECT month_start, 'REVENUE_USD', sum(amount_usd)
  FROM mart_revenue.mv_revenue_daily GROUP BY 1
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_strategic.mv_monthly_indicator (indicator_code, month_start);

CREATE VIEW mart_strategic.monthly_indicator AS SELECT * FROM mart_strategic.mv_monthly_indicator;

-- KPI summary: the latest 12 months against the prior 12 months, relative to the latest data month.
CREATE VIEW mart_strategic.kpi_summary AS
WITH bounds AS (
  SELECT max(month_start) AS last_month FROM mart_strategic.mv_monthly_indicator
), w AS (
  SELECT i.indicator_code,
         sum(i.value) FILTER (WHERE i.month_start >  b.last_month - interval '12 months') AS last_12m,
         sum(i.value) FILTER (WHERE i.month_start <= b.last_month - interval '12 months'
                                AND i.month_start >  b.last_month - interval '24 months') AS prior_12m,
         max(b.last_month) AS as_of_month
  FROM mart_strategic.mv_monthly_indicator i CROSS JOIN bounds b
  GROUP BY i.indicator_code
)
SELECT indicator_code, as_of_month, last_12m, prior_12m,
       round(100.0 * (last_12m - prior_12m) / NULLIF(prior_12m, 0), 1) AS change_pct
FROM w;

-- ---------------------------------------------------------------------------
-- Refresh: SECURITY DEFINER so ETL can refresh without owning the views.
-- Uses CONCURRENTLY once populated, so readers are never blocked.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION ops.refresh_marts() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  mv text; populated boolean; n int := 0;
BEGIN
  FOREACH mv IN ARRAY ARRAY[
    'mart_ops.mv_application_monthly', 'mart_ops.mv_processing_time_monthly',
    'mart_border.mv_movement_daily', 'mart_border.mv_movement_monthly_nationality',
    'mart_border.mv_hourly_profile', 'mart_border.mv_flight_daily',
    'mart_revenue.mv_revenue_daily',
    'mart_strategic.mv_monthly_indicator'      -- depends on the three above, so it must stay last
  ] LOOP
    SELECT c.relispopulated INTO populated FROM pg_class c WHERE c.oid = mv::regclass;
    IF populated THEN
      EXECUTE 'REFRESH MATERIALIZED VIEW CONCURRENTLY ' || mv;
    ELSE
      EXECUTE 'REFRESH MATERIALIZED VIEW ' || mv;
    END IF;
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

-- Refresh planner statistics after each load so plans (and catalogue row estimates) reflect
-- the new data. Autovacuum would do this eventually; doing it in the pipeline makes it deterministic.
CREATE OR REPLACE FUNCTION ops.analyze_warehouse() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  r record; n int := 0;
BEGIN
  FOR r IN SELECT n.nspname, c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname IN ('bronze','silver','ref','gold','mart_ops','mart_border','mart_revenue','mart_strategic','semantic','ops','gov','audit','app')
             AND c.relkind IN ('r','p','m') LOOP
    EXECUTE format('ANALYZE %I.%I', r.nspname, r.relname);
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

