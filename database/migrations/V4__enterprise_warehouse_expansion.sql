-- =============================================================================
-- Migration V4: ENTERPRISE WAREHOUSE EXPANSION
-- -----------------------------------------------------------------------------
-- Turns the prototype from "a star schema per source" into an enterprise warehouse that
-- covers DGIE's whole service network (HQ, provinces, district offices, every entry point,
-- 50 missions abroad):
--   * two new source systems (consular case management at missions; queue management at
--     every service point) through the same contract -> Bronze -> Silver -> Gold path
--   * conformed organisation dimension with a flattened 4-level hierarchy AND a closure
--     (ancestor/descendant) bridge, so any fact rolls up HQ > network > region > office
--   * hierarchy-aware row-level security: a scope of 'CONT-EUR' covers every European mission
--   * enriched calendar (public holidays, Umuganda, working days, fiscal quarters)
--   * every Kimball fact type: transaction (partitioned), accumulating snapshot, periodic
--     snapshot, factless coverage, plus bridges for M:N consular jurisdiction
--   * an OLAP cube mart (GROUPING SETS aggregate navigation, drill-across five facts)
--   * fact registry + bus matrix metadata, semantic metrics with additivity rules, DQ rules
-- =============================================================================

-- =============================================================================
-- 1. SOURCE CONTRACTS AND BRONZE (allow-list ingestion; applicant_nid is never extracted)
-- =============================================================================
INSERT INTO ops.source_contract (source_entity, source_system, expected_columns, excluded_columns, primary_key, change_column) VALUES
 ('consular_request','consular_sys',
  '{request_id,mission_code,request_type,applicant_nationality,irembo_ref,requested_at,appointment_at,completed_at,status,fee_local,fee_currency,updated_at}',
  '{applicant_nid}','request_id','updated_at'),
 ('document_dispatch','consular_sys',
  '{dispatch_id,app_ref,mission_code,pouch_ref,printed_at,dispatched_at,received_at,collected_at,status,updated_at}',
  '{}','dispatch_id','updated_at'),
 ('service_ticket','queue_sys',
  '{ticket_id,office_code,service_code,issued_at,called_at,closed_at,outcome,counter_no,updated_at}',
  '{}','ticket_id','updated_at');

SELECT ops.create_bronze_entity(e) FROM unnest(ARRAY['consular_request','document_dispatch','service_ticket']) AS e;

-- =============================================================================
-- 2. SILVER: standardised network entities (UTC timestamps, conformed codes)
-- =============================================================================
CREATE TABLE silver.consular_request (
    request_id        bigint PRIMARY KEY,
    mission_code      varchar(10) NOT NULL,
    request_type      varchar(24) NOT NULL,
    service_code      varchar(20) NOT NULL REFERENCES ref.service(service_code),
    nationality_iso3  char(3) REFERENCES ref.country(iso3),
    irembo_ref        varchar(20),
    requested_at      timestamptz NOT NULL,          -- converted from the mission's local clock
    appointment_at    timestamptz,
    completed_at      timestamptz,
    status            varchar(12) NOT NULL,
    fee_local         numeric(14,2),
    fee_currency      char(3),
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);
CREATE INDEX ON silver.consular_request (etl_run_id);

CREATE TABLE silver.document_dispatch (
    dispatch_id       bigint PRIMARY KEY,
    app_ref           varchar(20) NOT NULL,
    mission_code      varchar(10) NOT NULL,
    pouch_ref         varchar(20) NOT NULL,
    printed_at        timestamptz NOT NULL,
    dispatched_at     timestamptz,
    received_at       timestamptz,
    collected_at      timestamptz,
    status            varchar(12) NOT NULL,
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);
CREATE INDEX ON silver.document_dispatch (etl_run_id);

CREATE TABLE silver.service_ticket (
    ticket_id         bigint PRIMARY KEY,
    office_code       varchar(10) NOT NULL,
    service_code      varchar(20),
    issued_at         timestamptz NOT NULL,
    issued_local_date date NOT NULL,                 -- in the office's own time zone
    issued_local_minute smallint NOT NULL,
    called_at         timestamptz,
    closed_at         timestamptz,
    outcome           varchar(12) NOT NULL,
    counter_no        smallint,
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);
CREATE INDEX ON silver.service_ticket (etl_run_id);

-- =============================================================================
-- 3. CONFORMED DIMENSIONS: calendar, organisation hierarchy, border posts, channels
-- =============================================================================
-- dim_date (SCD 0): Rwanda-specific calendar attributes.
ALTER TABLE gold.dim_date
  ADD COLUMN is_public_holiday boolean NOT NULL DEFAULT false,
  ADD COLUMN holiday_name      varchar(80),
  ADD COLUMN is_umuganda       boolean NOT NULL DEFAULT false,     -- last Saturday: monthly community work
  ADD COLUMN is_working_day    boolean NOT NULL DEFAULT false,
  ADD COLUMN fiscal_quarter    varchar(12),                        -- e.g. 2025/2026 Q1 (Jul-Sep)
  ADD COLUMN week_start        date,
  ADD COLUMN iso_year_week     char(8),                            -- e.g. 2026-W07
  ADD COLUMN month_end         date,
  ADD COLUMN is_month_end      boolean NOT NULL DEFAULT false;
UPDATE gold.dim_date d SET
  is_public_holiday = h.holiday_date IS NOT NULL,
  holiday_name      = h.holiday_name,
  is_umuganda       = (d.day_of_week = 6 AND extract(month FROM d.full_date + 7) <> d.month_num),
  is_working_day    = (d.day_of_week <= 5 AND h.holiday_date IS NULL),
  fiscal_quarter    = d.fiscal_year || ' Q' || (((d.month_num + 5) % 12) / 3 + 1),
  week_start        = d.full_date - (d.day_of_week - 1),
  iso_year_week     = to_char(d.full_date, 'IYYY') || '-W' || to_char(d.full_date, 'IW'),
  month_end         = (d.month_start + interval '1 month - 1 day')::date,
  is_month_end      = d.full_date = (d.month_start + interval '1 month - 1 day')::date
FROM gold.dim_date d2 LEFT JOIN ref.public_holiday h ON h.holiday_date = d2.full_date
WHERE d2.date_key = d.date_key AND d.date_key > 0;
COMMENT ON TABLE gold.dim_date IS 'Calendar dimension (2015–2030): Rwanda fiscal year (July–June), public holidays, Umuganda (last Saturday), working days.';

-- dim_organisation (SCD 1): flattened, fixed-depth view of the ragged hierarchy.
ALTER TABLE gold.dim_organisation
  ADD COLUMN level_num      smallint NOT NULL DEFAULT 0,      -- 1 HQ, 2 network, 3 region, 4 office/post/mission
  ADD COLUMN network_code   varchar(10) NOT NULL DEFAULT 'UNK',
  ADD COLUMN network_name   varchar(100) NOT NULL DEFAULT 'Unknown',
  ADD COLUMN region_code    varchar(10) NOT NULL DEFAULT 'UNK',
  ADD COLUMN region_name    varchar(100) NOT NULL DEFAULT 'Unknown',
  ADD COLUMN region_type    varchar(20),
  ADD COLUMN country_sk     integer NOT NULL DEFAULT -1 REFERENCES gold.dim_country(country_sk),
  ADD COLUMN city           varchar(60),
  ADD COLUMN latitude       numeric(7,4),
  ADD COLUMN longitude      numeric(7,4),
  ADD COLUMN timezone       varchar(40) NOT NULL DEFAULT 'Africa/Kigali',
  ADD COLUMN currency       char(3) NOT NULL DEFAULT 'RWF',
  ADD COLUMN mission_type   varchar(20),
  ADD COLUMN closed_on      date,
  ADD COLUMN is_active      boolean NOT NULL DEFAULT true,
  ADD COLUMN is_overseas    boolean NOT NULL DEFAULT false,
  ADD COLUMN hierarchy_path text,
  ADD COLUMN ancestor_codes text[] NOT NULL DEFAULT '{}';     -- self + every ancestor (drives RLS expansion)
CREATE INDEX dim_org_ancestors_gin ON gold.dim_organisation USING gin (ancestor_codes);
COMMENT ON TABLE gold.dim_organisation IS 'Conformed organisation dimension: HQ > network (domestic / border / overseas) > region (province, border sector, continent) > office, post or mission. Flattened levels plus ancestor list; see bridge_org_hierarchy for the closure table.';

-- Closure table (Kimball hierarchy bridge): one row per ancestor/descendant pair, distance 0 = self.
CREATE TABLE gold.bridge_org_hierarchy (
    ancestor_sk     integer NOT NULL REFERENCES gold.dim_organisation(organisation_sk),
    descendant_sk   integer NOT NULL REFERENCES gold.dim_organisation(organisation_sk),
    distance        smallint NOT NULL CHECK (distance >= 0),
    is_leaf         boolean  NOT NULL,
    PRIMARY KEY (ancestor_sk, descendant_sk)
);
CREATE INDEX bridge_org_desc_ix ON gold.bridge_org_hierarchy (descendant_sk);
COMMENT ON TABLE gold.bridge_org_hierarchy IS 'Organisation closure bridge: join facts on descendant_sk and filter/group on ancestor_sk to roll up any ragged level.';

ALTER TABLE gold.dim_border_post
  ADD COLUMN operational_status varchar(12) NOT NULL DEFAULT 'OPERATIONAL',
  ADD COLUMN sector_code        varchar(10),
  ADD COLUMN latitude           numeric(7,4),
  ADD COLUMN longitude          numeric(7,4);

INSERT INTO gold.dim_channel VALUES (7, 'MISSION', 'Rwanda mission abroad'), (8, 'WALK_IN', 'Walk-in at a service point');

-- Consular request types (SCD 0, small conformed dimension).
CREATE TABLE gold.dim_consular_request_type (
    request_type_sk  integer PRIMARY KEY,
    request_type     varchar(24) NOT NULL UNIQUE,
    request_name     varchar(80) NOT NULL,
    service_code     varchar(20) NOT NULL,
    is_fee_bearing   boolean NOT NULL
);
INSERT INTO gold.dim_consular_request_type VALUES
 (-1, 'UNK', 'Unknown', 'UNK', false),
 (1, 'PASSPORT_BIOMETRICS', 'e-Passport biometric enrolment (after the Irembo application)', 'PASSPORT', false),
 (2, 'PASSPORT_COLLECTION', 'e-Passport collection at the mission', 'PASSPORT', false),
 (3, 'ETD', 'Emergency travel document', 'ETD', true),
 (4, 'NID_ENROLMENT', 'National ID enrolment for Rwandans abroad', 'NID_DIASPORA', false);

-- Consular jurisdiction bridge (M:N mission <-> country, effective-dated).
CREATE TABLE gold.bridge_mission_country (
    organisation_sk integer NOT NULL REFERENCES gold.dim_organisation(organisation_sk),
    country_sk      integer NOT NULL REFERENCES gold.dim_country(country_sk),
    is_resident     boolean NOT NULL,
    basis           varchar(12) NOT NULL,
    valid_from      date NOT NULL,
    valid_to        date NOT NULL,
    PRIMARY KEY (organisation_sk, country_sk, valid_from)
);
COMMENT ON TABLE gold.bridge_mission_country IS 'Which mission serves Rwandans in which country, over time (consular jurisdiction).';

-- =============================================================================
-- 4. FACTS
-- =============================================================================
-- Permit validity on the application accumulating snapshot (feeds the permit-stock snapshot).
ALTER TABLE gold.fact_application ADD COLUMN valid_from_date date, ADD COLUMN valid_to_date date;

-- 4.1 ACCUMULATING SNAPSHOT: one row per consular request at a mission.
CREATE TABLE gold.fact_consular_service (
    consular_sk           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    request_nk            bigint NOT NULL UNIQUE,                       -- degenerate
    irembo_ref            varchar(20),                                  -- degenerate link to fact_application
    organisation_sk       integer NOT NULL REFERENCES gold.dim_organisation(organisation_sk),
    request_type_sk       integer NOT NULL REFERENCES gold.dim_consular_request_type(request_type_sk),
    service_sk            integer NOT NULL REFERENCES gold.dim_service(service_sk),
    nationality_sk        integer NOT NULL REFERENCES gold.dim_country(country_sk),
    channel_sk            integer NOT NULL REFERENCES gold.dim_channel(channel_sk),
    requested_date_key    integer NOT NULL REFERENCES gold.dim_date(date_key),
    appointment_date_key  integer NOT NULL REFERENCES gold.dim_date(date_key),
    completed_date_key    integer NOT NULL REFERENCES gold.dim_date(date_key),
    status                varchar(12) NOT NULL,
    request_count         smallint NOT NULL DEFAULT 1,
    is_completed          boolean NOT NULL,
    is_no_show            boolean NOT NULL,
    is_cancelled          boolean NOT NULL,
    lead_days             numeric(8,2),        -- request -> appointment
    turnaround_days       numeric(8,2),        -- request -> completion
    fee_local             numeric(14,2),
    fee_currency          char(3),
    fee_usd               numeric(12,2),
    etl_run_id            bigint NOT NULL,
    etl_updated_at        timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE gold.fact_consular_service IS 'Accumulating snapshot: consular requests at missions (no person key: data minimisation).';

-- 4.2 ACCUMULATING SNAPSHOT: printed passports shipped to missions (diplomatic pouch).
CREATE TABLE gold.fact_document_dispatch (
    dispatch_sk           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    dispatch_nk           bigint NOT NULL UNIQUE,
    application_nk        varchar(40) NOT NULL,                         -- degenerate link to fact_application
    pouch_ref             varchar(20) NOT NULL,                         -- degenerate
    organisation_sk       integer NOT NULL REFERENCES gold.dim_organisation(organisation_sk),
    printed_date_key      integer NOT NULL REFERENCES gold.dim_date(date_key),
    dispatched_date_key   integer NOT NULL REFERENCES gold.dim_date(date_key),
    received_date_key     integer NOT NULL REFERENCES gold.dim_date(date_key),
    collected_date_key    integer NOT NULL REFERENCES gold.dim_date(date_key),
    status                varchar(12) NOT NULL,
    document_count        smallint NOT NULL DEFAULT 1,
    is_received           boolean NOT NULL,
    is_collected          boolean NOT NULL,
    is_returned           boolean NOT NULL,
    transit_days          numeric(8,2),       -- dispatched -> received at mission
    dwell_days            numeric(8,2),       -- received -> collected
    end_to_end_days       numeric(8,2),       -- printed -> collected
    etl_run_id            bigint NOT NULL,
    etl_updated_at        timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE gold.fact_document_dispatch IS 'Accumulating snapshot: passport booklets from personalisation in Kigali to collection abroad.';

-- 4.3 TRANSACTION FACT, monthly partitions: one queue ticket at a service point.
CREATE TABLE gold.fact_office_visit (
    visit_sk              bigint GENERATED ALWAYS AS IDENTITY,
    ticket_nk             bigint NOT NULL,
    visit_date            date NOT NULL,                 -- office-local date (partition key)
    date_key              integer NOT NULL,
    time_key              smallint NOT NULL,             -- office-local minute of day
    organisation_sk       integer NOT NULL,
    service_sk            integer NOT NULL,
    channel_sk            integer NOT NULL,
    outcome               varchar(12) NOT NULL,
    visit_count           smallint NOT NULL DEFAULT 1,
    is_served             boolean NOT NULL,
    is_no_show            boolean NOT NULL,
    wait_minutes          numeric(8,2),                  -- issued -> called
    service_minutes       numeric(8,2),                  -- called -> closed
    etl_run_id            bigint NOT NULL,
    PRIMARY KEY (visit_date, visit_sk),
    UNIQUE (ticket_nk, visit_date)
) PARTITION BY RANGE (visit_date);
ALTER TABLE gold.fact_office_visit
  ADD CONSTRAINT fact_ov_date_fk    FOREIGN KEY (date_key)        REFERENCES gold.dim_date(date_key),
  ADD CONSTRAINT fact_ov_time_fk    FOREIGN KEY (time_key)        REFERENCES gold.dim_time(time_key),
  ADD CONSTRAINT fact_ov_org_fk     FOREIGN KEY (organisation_sk) REFERENCES gold.dim_organisation(organisation_sk),
  ADD CONSTRAINT fact_ov_service_fk FOREIGN KEY (service_sk)      REFERENCES gold.dim_service(service_sk),
  ADD CONSTRAINT fact_ov_channel_fk FOREIGN KEY (channel_sk)      REFERENCES gold.dim_channel(channel_sk);
CREATE INDEX fact_ov_org_date_ix ON gold.fact_office_visit (organisation_sk, date_key);
CREATE INDEX fact_ov_date_brin   ON gold.fact_office_visit USING brin (visit_date);
COMMENT ON TABLE gold.fact_office_visit IS 'Transaction fact: queue tickets at every service point (domestic and overseas), partitioned monthly.';

-- 4.4 PERIODIC SNAPSHOT: work in progress at each month end, per office and service.
CREATE TABLE gold.fact_application_backlog_monthly (
    snapshot_month        date    NOT NULL,
    snapshot_date_key     integer NOT NULL REFERENCES gold.dim_date(date_key),   -- month-end date
    organisation_sk       integer NOT NULL REFERENCES gold.dim_organisation(organisation_sk),
    service_sk            integer NOT NULL REFERENCES gold.dim_service(service_sk),
    received_in_month     integer NOT NULL,     -- flow (additive across time)
    decided_in_month      integer NOT NULL,     -- flow (additive across time)
    backlog_open          integer NOT NULL,     -- level (SEMI-ADDITIVE: never sum across months)
    backlog_over_target   integer NOT NULL,     -- level
    open_age_days_sum     numeric(14,2) NOT NULL,
    oldest_open_days      numeric(8,2),         -- non-additive
    etl_run_id            bigint NOT NULL,
    PRIMARY KEY (snapshot_month, organisation_sk, service_sk)
);
COMMENT ON TABLE gold.fact_application_backlog_monthly IS 'Periodic snapshot: applications open at each month end (semi-additive levels) plus the month''s flows.';

-- 4.5 PERIODIC SNAPSHOT: permits in force at each month end (foreign resident stock).
CREATE TABLE gold.fact_permit_stock_monthly (
    snapshot_month        date    NOT NULL,
    snapshot_date_key     integer NOT NULL REFERENCES gold.dim_date(date_key),
    service_category_sk   integer NOT NULL REFERENCES gold.dim_service_category(service_category_sk),
    nationality_sk        integer NOT NULL REFERENCES gold.dim_country(country_sk),
    permits_in_force      integer NOT NULL,     -- semi-additive
    expiring_within_90d   integer NOT NULL,     -- semi-additive
    issued_in_month       integer NOT NULL,     -- additive flow
    etl_run_id            bigint NOT NULL,
    PRIMARY KEY (snapshot_month, service_category_sk, nationality_sk)
);
COMMENT ON TABLE gold.fact_permit_stock_monthly IS 'Periodic snapshot: valid residence/work permits at each month end, by category and nationality.';

-- 4.6 FACTLESS COVERAGE FACT: which service each office is able to deliver, over time.
CREATE TABLE gold.fact_service_coverage (
    organisation_sk       integer NOT NULL REFERENCES gold.dim_organisation(organisation_sk),
    service_sk            integer NOT NULL REFERENCES gold.dim_service(service_sk),
    valid_from_date_key   integer NOT NULL REFERENCES gold.dim_date(date_key),
    valid_to_date_key     integer NOT NULL,       -- 99991231 = open-ended (outside dim_date)
    capability            varchar(12) NOT NULL,
    etl_run_id            bigint NOT NULL,
    PRIMARY KEY (organisation_sk, service_sk, valid_from_date_key)
);
COMMENT ON TABLE gold.fact_service_coverage IS 'Factless coverage fact: office x service capability. Answers "which offices offer X but recorded no activity".';

CREATE INDEX fact_cs_org_ix       ON gold.fact_consular_service (organisation_sk, requested_date_key);
CREATE INDEX fact_dd_org_ix       ON gold.fact_document_dispatch (organisation_sk, dispatched_date_key);
CREATE INDEX fact_dd_app_ix       ON gold.fact_document_dispatch (application_nk);
CREATE INDEX fact_app_nk_ix       ON gold.fact_application (application_nk);
CREATE INDEX fact_backlog_org_ix  ON gold.fact_application_backlog_monthly (organisation_sk);

-- =============================================================================
-- 5. HIERARCHY-AWARE ORGANISATIONAL SCOPE (row-level security attribute)
-- A user's ridwip.org_scope may name ANY node: 'NET-OVS', 'CONT-EUR', 'PRV-WST', 'RBG'.
-- Every descendant of a named node is in scope. Fails closed when the scope is unset.
-- =============================================================================
CREATE OR REPLACE FUNCTION gold.org_scope_allows(p_org_code text) RETURNS boolean
LANGUAGE sql STABLE PARALLEL SAFE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT CASE
           WHEN coalesce(current_setting('ridwip.org_scope', true), '') = '' THEN false
           WHEN current_setting('ridwip.org_scope', true) = 'ALL' THEN true
           ELSE p_org_code = ANY (string_to_array(current_setting('ridwip.org_scope', true), ','))
             OR EXISTS (SELECT 1 FROM gold.dim_organisation o
                        WHERE o.org_code = p_org_code
                          AND o.ancestor_codes && string_to_array(current_setting('ridwip.org_scope', true), ','))
         END
$$;

-- Evaluated once per query (InitPlan) by the mart views: NULL = everything, '{}' = nothing.
CREATE OR REPLACE FUNCTION gold.allowed_org_codes() RETURNS text[]
LANGUAGE sql STABLE PARALLEL SAFE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT CASE WHEN current_setting('ridwip.org_scope', true) = 'ALL' THEN NULL::text[]
              ELSE coalesce((SELECT array_agg(org_code) FROM gold.dim_organisation
                              WHERE gold.org_scope_allows(org_code)), '{}') END
$$;

-- Existing scoped mart views now use the once-per-query scope list (same columns, same order).
CREATE OR REPLACE VIEW mart_ops.application_monthly WITH (security_barrier) AS
SELECT month_start, service_code, service_name, category_code, category_name, channel_code, org_code, org_name,
       received, decided, approved, rejected, pending, total_processing_days, within_target, fees_usd
FROM mart_ops.mv_application_monthly
WHERE (SELECT gold.allowed_org_codes()) IS NULL OR org_code = ANY ((SELECT gold.allowed_org_codes())::text[]);

CREATE OR REPLACE VIEW mart_border.movement_daily WITH (security_barrier) AS
SELECT movement_date, month_start, day_of_week, post_code, post_name, post_type, direction, transport_mode,
       nationality_group, movements, late_arrivals
FROM mart_border.mv_movement_daily
WHERE (SELECT gold.allowed_org_codes()) IS NULL OR org_code = ANY ((SELECT gold.allowed_org_codes())::text[]);

CREATE OR REPLACE VIEW mart_border.movement_by_nationality WITH (security_barrier) AS
SELECT month_start, post_code, direction, nationality_iso3, nationality_name, region, nationality_group,
       gold.suppress(movements) AS movements, (movements < 10) AS is_suppressed
FROM mart_border.mv_movement_monthly_nationality
WHERE (SELECT gold.allowed_org_codes()) IS NULL OR org_code = ANY ((SELECT gold.allowed_org_codes())::text[]);

CREATE OR REPLACE VIEW mart_border.hourly_profile WITH (security_barrier) AS
SELECT post_code, day_of_week, hour_of_day, movements, days_observed,
       round(movements::numeric / NULLIF(days_observed,0), 1) AS avg_movements_per_day
FROM mart_border.mv_hourly_profile
WHERE (SELECT gold.allowed_org_codes()) IS NULL OR org_code = ANY ((SELECT gold.allowed_org_codes())::text[]);

-- =============================================================================
-- 6. MARTS
-- =============================================================================
CREATE SCHEMA mart_network;
COMMENT ON SCHEMA mart_network IS 'Service Network Performance mart: domestic offices, border posts and missions abroad.';

-- 6.1 Drill-across base: five fact tables conformed on (month, organisation, service).
CREATE MATERIALIZED VIEW mart_network.mv_network_base AS
WITH apps AS (
  SELECT d.month_start, f.organisation_sk, s.service_code,
         count(*) AS received, count(*) FILTER (WHERE f.is_decided) AS decided,
         count(*) FILTER (WHERE f.is_approved) AS approved, count(*) FILTER (WHERE f.is_rejected) AS rejected,
         coalesce(sum(f.processing_days) FILTER (WHERE f.is_decided), 0) AS processing_days_sum,
         count(*) FILTER (WHERE f.within_charter_target) AS within_target,
         coalesce(sum(f.fee_amount_usd), 0) AS fees_usd
  FROM gold.fact_application f JOIN gold.dim_date d ON d.date_key = f.submitted_date_key
  JOIN gold.dim_service s ON s.service_sk = f.service_sk GROUP BY 1,2,3
), visits AS (
  SELECT d.month_start, v.organisation_sk, s.service_code, count(*) AS tickets,
         count(*) FILTER (WHERE v.is_served) AS served, count(*) FILTER (WHERE v.is_no_show) AS no_shows,
         coalesce(sum(v.wait_minutes) FILTER (WHERE v.wait_minutes IS NOT NULL), 0) AS wait_minutes_sum,
         count(v.wait_minutes) AS waits_measured,
         coalesce(sum(v.service_minutes), 0) AS service_minutes_sum
  FROM gold.fact_office_visit v JOIN gold.dim_date d ON d.date_key = v.date_key
  JOIN gold.dim_service s ON s.service_sk = v.service_sk GROUP BY 1,2,3
), consular AS (
  SELECT d.month_start, c.organisation_sk, s.service_code, count(*) AS consular_requests,
         count(*) FILTER (WHERE c.is_completed) AS consular_completed,
         count(*) FILTER (WHERE c.is_no_show) AS consular_no_shows,
         coalesce(sum(c.turnaround_days) FILTER (WHERE c.is_completed), 0) AS turnaround_days_sum,
         coalesce(sum(c.fee_usd), 0) AS consular_fees_usd
  FROM gold.fact_consular_service c JOIN gold.dim_date d ON d.date_key = c.requested_date_key
  JOIN gold.dim_service s ON s.service_sk = c.service_sk GROUP BY 1,2,3
), dispatch AS (
  SELECT d.month_start, x.organisation_sk, 'PASSPORT'::varchar AS service_code, count(*) AS passports_dispatched,
         count(*) FILTER (WHERE x.is_collected) AS passports_collected,
         coalesce(sum(x.transit_days) FILTER (WHERE x.is_received), 0) AS transit_days_sum,
         count(*) FILTER (WHERE x.is_received) AS passports_received
  FROM gold.fact_document_dispatch x JOIN gold.dim_date d ON d.date_key = x.dispatched_date_key
  WHERE x.dispatched_date_key > 0 GROUP BY 1,2,3
), border AS (
  SELECT d.month_start, b.organisation_sk, '-'::varchar AS service_code,
         count(*) FILTER (WHERE mp.direction = 'IN') AS entries, count(*) FILTER (WHERE mp.direction = 'OUT') AS exits
  FROM gold.fact_border_movement b JOIN gold.dim_date d ON d.date_key = b.date_key
  JOIN gold.dim_movement_profile mp ON mp.movement_profile_sk = b.movement_profile_sk GROUP BY 1,2,3
), u AS (
  SELECT month_start, organisation_sk, service_code, received, decided, approved, rejected, processing_days_sum,
         within_target, fees_usd, 0::bigint tickets, 0::bigint served, 0::bigint no_shows, 0::numeric wait_minutes_sum,
         0::bigint waits_measured, 0::numeric service_minutes_sum, 0::bigint consular_requests, 0::bigint consular_completed,
         0::bigint consular_no_shows, 0::numeric turnaround_days_sum, 0::numeric consular_fees_usd,
         0::bigint passports_dispatched, 0::bigint passports_received, 0::bigint passports_collected, 0::numeric transit_days_sum,
         0::bigint entries, 0::bigint exits FROM apps
  UNION ALL SELECT month_start, organisation_sk, service_code, 0,0,0,0,0,0,0, tickets, served, no_shows, wait_minutes_sum,
         waits_measured, service_minutes_sum, 0,0,0,0,0, 0,0,0,0, 0,0 FROM visits
  UNION ALL SELECT month_start, organisation_sk, service_code, 0,0,0,0,0,0,0, 0,0,0,0,0,0, consular_requests,
         consular_completed, consular_no_shows, turnaround_days_sum, consular_fees_usd, 0,0,0,0, 0,0 FROM consular
  UNION ALL SELECT month_start, organisation_sk, service_code, 0,0,0,0,0,0,0, 0,0,0,0,0,0, 0,0,0,0,0,
         passports_dispatched, passports_received, passports_collected, transit_days_sum, 0,0 FROM dispatch
  UNION ALL SELECT month_start, organisation_sk, service_code, 0,0,0,0,0,0,0, 0,0,0,0,0,0, 0,0,0,0,0, 0,0,0,0,
         entries, exits FROM border
)
SELECT month_start, organisation_sk, service_code,
       sum(received) received, sum(decided) decided, sum(approved) approved, sum(rejected) rejected,
       sum(processing_days_sum) processing_days_sum, sum(within_target) within_target, sum(fees_usd) fees_usd,
       sum(tickets) tickets, sum(served) served, sum(no_shows) no_shows, sum(wait_minutes_sum) wait_minutes_sum,
       sum(waits_measured) waits_measured, sum(service_minutes_sum) service_minutes_sum,
       sum(consular_requests) consular_requests, sum(consular_completed) consular_completed,
       sum(consular_no_shows) consular_no_shows, sum(turnaround_days_sum) turnaround_days_sum,
       sum(consular_fees_usd) consular_fees_usd, sum(passports_dispatched) passports_dispatched,
       sum(passports_received) passports_received, sum(passports_collected) passports_collected,
       sum(transit_days_sum) transit_days_sum, sum(entries) entries, sum(exits) exits
FROM u GROUP BY 1,2,3
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_network.mv_network_base (month_start, organisation_sk, service_code);

-- 6.2 OLAP cube: pre-aggregated at every level of the organisation hierarchy, with and
-- without the service dimension (aggregate navigation). All measures are additive sums, so
-- any time grain is a further SUM and every ratio is derived from sums at query time.
CREATE MATERIALIZED VIEW mart_network.mv_network_cube AS
SELECT b.month_start,
       CASE WHEN grouping(o.org_code) = 0 THEN 'OFFICE' WHEN grouping(o.region_code) = 0 THEN 'REGION'
            WHEN grouping(o.network_code) = 0 THEN 'NETWORK' ELSE 'NATIONAL' END             AS org_level,
       CASE WHEN grouping(o.network_code) = 0 THEN o.network_code ELSE '*' END               AS network_code,
       CASE WHEN grouping(o.network_code) = 0 THEN o.network_name ELSE 'All networks' END    AS network_name,
       CASE WHEN grouping(o.region_code)  = 0 THEN o.region_code  ELSE '*' END               AS region_code,
       CASE WHEN grouping(o.region_code)  = 0 THEN o.region_name  ELSE 'All regions' END     AS region_name,
       CASE WHEN grouping(o.org_code)     = 0 THEN o.org_code     ELSE '*' END               AS org_code,
       CASE WHEN grouping(o.org_code)     = 0 THEN o.org_name     ELSE 'All offices' END     AS org_name,
       CASE WHEN grouping(o.org_code)     = 0 THEN o.org_type     ELSE NULL END              AS org_type,
       CASE WHEN grouping(b.service_code) = 0 THEN b.service_code ELSE '*' END               AS service_code,
       sum(b.received) received, sum(b.decided) decided, sum(b.approved) approved, sum(b.rejected) rejected,
       sum(b.processing_days_sum) processing_days_sum, sum(b.within_target) within_target, sum(b.fees_usd) fees_usd,
       sum(b.tickets) tickets, sum(b.served) served, sum(b.no_shows) no_shows, sum(b.wait_minutes_sum) wait_minutes_sum,
       sum(b.waits_measured) waits_measured, sum(b.service_minutes_sum) service_minutes_sum,
       sum(b.consular_requests) consular_requests, sum(b.consular_completed) consular_completed,
       sum(b.consular_no_shows) consular_no_shows, sum(b.turnaround_days_sum) turnaround_days_sum,
       sum(b.consular_fees_usd) consular_fees_usd, sum(b.passports_dispatched) passports_dispatched,
       sum(b.passports_received) passports_received, sum(b.passports_collected) passports_collected,
       sum(b.transit_days_sum) transit_days_sum, sum(b.entries) entries, sum(b.exits) exits,
       grouping(o.network_code, o.region_code, o.org_code, b.service_code)                   AS grouping_id
FROM mart_network.mv_network_base b
JOIN gold.dim_organisation o ON o.organisation_sk = b.organisation_sk
GROUP BY GROUPING SETS (
  (b.month_start), (b.month_start, b.service_code),
  (b.month_start, o.network_code, o.network_name), (b.month_start, o.network_code, o.network_name, b.service_code),
  (b.month_start, o.network_code, o.network_name, o.region_code, o.region_name),
  (b.month_start, o.network_code, o.network_name, o.region_code, o.region_name, b.service_code),
  (b.month_start, o.network_code, o.network_name, o.region_code, o.region_name, o.org_code, o.org_name, o.org_type),
  (b.month_start, o.network_code, o.network_name, o.region_code, o.region_name, o.org_code, o.org_name, o.org_type, b.service_code))
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_network.mv_network_cube (month_start, org_level, network_code, region_code, org_code, service_code);
CREATE INDEX ON mart_network.mv_network_cube (org_level, network_code, region_code);

-- A scoped user sees office rows in scope and only those aggregate rows whose node is itself
-- in scope (so totals never include out-of-scope offices). NATIONAL rows need scope ALL.
CREATE VIEW mart_network.network_cube WITH (security_barrier) AS
SELECT c.* FROM mart_network.mv_network_cube c
WHERE (SELECT gold.allowed_org_codes()) IS NULL
   OR (c.org_level = 'OFFICE'  AND c.org_code     = ANY ((SELECT gold.allowed_org_codes())::text[]))
   OR (c.org_level = 'REGION'  AND c.region_code  = ANY ((SELECT gold.allowed_org_codes())::text[]))
   OR (c.org_level = 'NETWORK' AND c.network_code = ANY ((SELECT gold.allowed_org_codes())::text[]));

-- 6.3 Queue performance (percentiles are not additive, so they are pre-computed per grain).
CREATE MATERIALIZED VIEW mart_network.mv_office_queue_monthly AS
SELECT d.month_start, o.org_code, o.org_name, o.org_type, o.network_code, o.region_code, s.service_code,
       count(*) AS tickets, count(*) FILTER (WHERE v.is_served) AS served, count(*) FILTER (WHERE v.is_no_show) AS no_shows,
       round(avg(v.wait_minutes), 1) AS avg_wait_minutes,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY v.wait_minutes)::numeric, 1) AS p50_wait_minutes,
       round(percentile_cont(0.9) WITHIN GROUP (ORDER BY v.wait_minutes)::numeric, 1) AS p90_wait_minutes,
       round(avg(v.service_minutes), 1) AS avg_service_minutes
FROM gold.fact_office_visit v
JOIN gold.dim_date d ON d.date_key = v.date_key
JOIN gold.dim_organisation o ON o.organisation_sk = v.organisation_sk
JOIN gold.dim_service s ON s.service_sk = v.service_sk
GROUP BY 1,2,3,4,5,6,7
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_network.mv_office_queue_monthly (month_start, org_code, service_code);

CREATE VIEW mart_network.office_queue_monthly WITH (security_barrier) AS
SELECT * FROM mart_network.mv_office_queue_monthly
WHERE (SELECT gold.allowed_org_codes()) IS NULL OR org_code = ANY ((SELECT gold.allowed_org_codes())::text[]);

CREATE MATERIALIZED VIEW mart_network.mv_office_hourly_load AS
SELECT o.org_code, d.day_of_week, t.hour_of_day, count(*) AS tickets, count(DISTINCT v.visit_date) AS days_observed
FROM gold.fact_office_visit v
JOIN gold.dim_date d ON d.date_key = v.date_key
JOIN gold.dim_time t ON t.time_key = v.time_key
JOIN gold.dim_organisation o ON o.organisation_sk = v.organisation_sk
GROUP BY 1,2,3
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_network.mv_office_hourly_load (org_code, day_of_week, hour_of_day);

CREATE VIEW mart_network.office_hourly_load WITH (security_barrier) AS
SELECT org_code, day_of_week, hour_of_day, tickets, days_observed,
       round(tickets::numeric / NULLIF(days_observed, 0), 1) AS avg_tickets_per_day
FROM mart_network.mv_office_hourly_load
WHERE (SELECT gold.allowed_org_codes()) IS NULL OR org_code = ANY ((SELECT gold.allowed_org_codes())::text[]);

-- 6.4 Mission logistics: diplomatic-pouch pipeline per mission and dispatch month.
CREATE MATERIALIZED VIEW mart_network.mv_mission_dispatch_monthly AS
SELECT d.month_start, o.org_code, o.org_name, o.region_code, o.region_name, c.country_name,
       count(*) AS dispatched, count(*) FILTER (WHERE x.is_received) AS received,
       count(*) FILTER (WHERE x.is_collected) AS collected, count(*) FILTER (WHERE x.is_returned) AS returned,
       count(*) FILTER (WHERE x.is_received AND NOT x.is_collected AND NOT x.is_returned) AS awaiting_collection,
       round(avg(x.transit_days), 1) AS avg_transit_days,
       round(percentile_cont(0.9) WITHIN GROUP (ORDER BY x.transit_days)::numeric, 1) AS p90_transit_days,
       round(avg(x.dwell_days), 1) AS avg_dwell_days, round(avg(x.end_to_end_days), 1) AS avg_end_to_end_days
FROM gold.fact_document_dispatch x
JOIN gold.dim_date d ON d.date_key = x.dispatched_date_key
JOIN gold.dim_organisation o ON o.organisation_sk = x.organisation_sk
JOIN gold.dim_country c ON c.country_sk = o.country_sk
WHERE x.dispatched_date_key > 0
GROUP BY 1,2,3,4,5,6
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_network.mv_mission_dispatch_monthly (month_start, org_code);

CREATE VIEW mart_network.mission_dispatch_monthly WITH (security_barrier) AS
SELECT * FROM mart_network.mv_mission_dispatch_monthly
WHERE (SELECT gold.allowed_org_codes()) IS NULL OR org_code = ANY ((SELECT gold.allowed_org_codes())::text[]);

-- 6.5 Reference views: network directory, coverage and consular jurisdiction (no personal data).
CREATE VIEW mart_network.office_directory AS
SELECT o.org_code, o.org_name, o.org_type, o.level_num, o.network_code, o.network_name, o.region_code, o.region_name,
       o.region_type, o.parent_org_code, c.iso3 AS country_iso3, c.country_name, o.city, g.district_name, g.province_name,
       o.latitude, o.longitude, o.timezone, o.currency, o.mission_type, o.closed_on, o.is_active, o.is_overseas,
       o.hierarchy_path,
       (SELECT array_agg(s.service_code ORDER BY s.service_code) FROM gold.fact_service_coverage f
          JOIN gold.dim_service s ON s.service_sk = f.service_sk
         WHERE f.organisation_sk = o.organisation_sk AND f.valid_to_date_key >= to_char(current_date, 'YYYYMMDD')::int) AS services,
       (SELECT count(*) FROM gold.bridge_mission_country b
         WHERE b.organisation_sk = o.organisation_sk AND current_date BETWEEN b.valid_from AND b.valid_to) AS countries_served,
       bp.post_type, bp.operational_status, bp.is_one_stop, nb.country_name AS neighbour_country
FROM gold.dim_organisation o
JOIN gold.dim_country c ON c.country_sk = o.country_sk
JOIN gold.dim_geography g ON g.geography_sk = o.geography_sk
LEFT JOIN gold.dim_border_post bp ON bp.organisation_sk = o.organisation_sk AND bp.is_current
LEFT JOIN gold.dim_country nb ON nb.country_sk = bp.neighbour_country_sk AND nb.country_sk > 0
WHERE o.organisation_sk > 0;

CREATE VIEW mart_network.mission_accreditation AS
SELECT o.org_code, o.org_name, o.region_name, c.iso3 AS country_iso3, c.country_name, c.region AS country_region,
       b.is_resident, b.basis, b.valid_from, b.valid_to
FROM gold.bridge_mission_country b
JOIN gold.dim_organisation o ON o.organisation_sk = b.organisation_sk
JOIN gold.dim_country c ON c.country_sk = b.country_sk;

-- 6.6 Snapshot views in the existing marts.
CREATE VIEW mart_ops.backlog_monthly WITH (security_barrier) AS
SELECT f.snapshot_month, o.org_code, o.org_name, o.network_code, o.region_code, s.service_code, s.service_name,
       s.charter_target_days, f.received_in_month, f.decided_in_month, f.backlog_open, f.backlog_over_target,
       round(f.open_age_days_sum / NULLIF(f.backlog_open, 0), 1) AS avg_open_age_days, f.oldest_open_days
FROM gold.fact_application_backlog_monthly f
JOIN gold.dim_organisation o ON o.organisation_sk = f.organisation_sk
JOIN gold.dim_service s ON s.service_sk = f.service_sk
WHERE (SELECT gold.allowed_org_codes()) IS NULL OR o.org_code = ANY ((SELECT gold.allowed_org_codes())::text[]);

CREATE VIEW mart_strategic.permit_stock_monthly AS
SELECT f.snapshot_month, sc.category_code, sc.category_name, sc.service_code, c.nationality_group,
       sum(f.permits_in_force) AS permits_in_force, sum(f.expiring_within_90d) AS expiring_within_90d,
       sum(f.issued_in_month) AS issued_in_month
FROM gold.fact_permit_stock_monthly f
JOIN gold.dim_service_category sc ON sc.service_category_sk = f.service_category_sk
JOIN gold.dim_country c ON c.country_sk = f.nationality_sk
GROUP BY 1,2,3,4,5;

-- The strategic indicator series gains network indicators (drives forecasting as well).
DROP VIEW mart_strategic.kpi_summary;
DROP VIEW mart_strategic.monthly_indicator;
DROP MATERIALIZED VIEW mart_strategic.mv_monthly_indicator;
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
UNION ALL
SELECT month_start, 'OFFICE_VISITS', sum(tickets)::numeric
  FROM mart_network.mv_network_base GROUP BY 1 HAVING sum(tickets) > 0
UNION ALL
SELECT month_start, 'CONSULAR_REQUESTS', sum(consular_requests)::numeric
  FROM mart_network.mv_network_base GROUP BY 1 HAVING sum(consular_requests) > 0
WITH NO DATA;
CREATE UNIQUE INDEX ON mart_strategic.mv_monthly_indicator (indicator_code, month_start);

CREATE VIEW mart_strategic.monthly_indicator AS SELECT * FROM mart_strategic.mv_monthly_indicator;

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

-- =============================================================================
-- 7. PIPELINE FUNCTIONS (redefined to cover the new schema and materialised views)
-- =============================================================================
CREATE OR REPLACE FUNCTION ops.refresh_marts() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  mv text; populated boolean; n int := 0;
BEGIN
  -- Dependency order: base MVs first, the strategic indicator last.
  FOREACH mv IN ARRAY ARRAY[
    'mart_ops.mv_application_monthly', 'mart_ops.mv_processing_time_monthly',
    'mart_border.mv_movement_daily', 'mart_border.mv_movement_monthly_nationality',
    'mart_border.mv_hourly_profile', 'mart_border.mv_flight_daily',
    'mart_revenue.mv_revenue_daily',
    'mart_network.mv_network_base', 'mart_network.mv_network_cube',
    'mart_network.mv_office_queue_monthly', 'mart_network.mv_office_hourly_load',
    'mart_network.mv_mission_dispatch_monthly',
    'mart_strategic.mv_monthly_indicator'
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

CREATE OR REPLACE FUNCTION ops.analyze_warehouse() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  r record; n int := 0;
BEGIN
  FOR r IN SELECT n.nspname, c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname IN ('bronze','silver','ref','gold','mart_ops','mart_border','mart_revenue','mart_strategic',
                               'mart_network','semantic','ops','gov','audit','app')
             AND c.relkind IN ('r','p','m') LOOP
    EXECUTE format('ANALYZE %I.%I', r.nspname, r.relname);
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION gov.sync_catalogue() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE n int;
BEGIN
  INSERT INTO gov.dataset (dataset_name, layer, object_type, description, classification, retention_code, row_estimate, last_synced_at)
  SELECT n.nspname || '.' || c.relname,
         CASE WHEN n.nspname LIKE 'mart_%' THEN 'mart' ELSE n.nspname END,
         CASE c.relkind WHEN 'r' THEN 'table' WHEN 'p' THEN 'partitioned table' WHEN 'v' THEN 'view' WHEN 'm' THEN 'materialized view' END,
         obj_description(c.oid, 'pg_class'),
         CASE WHEN n.nspname IN ('bronze') THEN 'HIGHLY_RESTRICTED'
              WHEN n.nspname IN ('silver') THEN 'RESTRICTED'
              WHEN n.nspname = 'gold' THEN 'CONFIDENTIAL'
              WHEN n.nspname LIKE 'mart_%' OR n.nspname = 'semantic' THEN 'INTERNAL'
              ELSE 'INTERNAL' END,
         CASE WHEN n.nspname = 'bronze' THEN 'RAW-90D' WHEN n.nspname = 'silver' THEN 'SILVER-7Y'
              WHEN n.nspname = 'gold' THEN 'GOLD-10Y' WHEN n.nspname LIKE 'mart_%' THEN 'AGG-INDEF'
              WHEN n.nspname = 'audit' THEN 'AUDIT-7Y' WHEN n.nspname IN ('ref', 'semantic') THEN 'REF-INDEF' ELSE 'OPS-2Y' END,
         greatest(c.reltuples, 0)::bigint, now()
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname IN ('bronze','silver','ref','gold','mart_ops','mart_border','mart_revenue','mart_strategic',
                      'mart_network','semantic','ops','audit')
    AND c.relkind IN ('r','p','v','m') AND NOT c.relispartition
  ON CONFLICT (dataset_name) DO UPDATE
    SET description = coalesce(EXCLUDED.description, gov.dataset.description),
        object_type = EXCLUDED.object_type, row_estimate = EXCLUDED.row_estimate, last_synced_at = now();

  -- Objects dropped by a migration (e.g. a re-created view keeps its name; a removed one does not).
  DELETE FROM gov.dataset d WHERE to_regclass(d.dataset_name) IS NULL;

  UPDATE gov.dataset d SET row_estimate = s.n
  FROM (SELECT pn.nspname || '.' || p.relname AS ds, sum(greatest(c.reltuples,0))::bigint AS n
        FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid JOIN pg_class p ON p.oid = i.inhparent
        JOIN pg_namespace pn ON pn.oid = p.relnamespace GROUP BY 1) s
  WHERE d.dataset_name = s.ds;

  DELETE FROM gov.column_catalog;
  INSERT INTO gov.column_catalog (dataset_name, column_name, ordinal, data_type, is_nullable, description, classification)
  SELECT d.dataset_name, a.attname, a.attnum, format_type(a.atttypid, a.atttypmod), NOT a.attnotnull,
         col_description(c.oid, a.attnum),
         coalesce((SELECT p.classification FROM gov.pii_column p WHERE a.attname ~ p.pattern
                   ORDER BY CASE p.classification WHEN 'HIGHLY_RESTRICTED' THEN 1 WHEN 'RESTRICTED' THEN 2 ELSE 3 END LIMIT 1),
                  d.classification)
  FROM gov.dataset d
  JOIN pg_class c ON c.oid = to_regclass(d.dataset_name)
  JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- =============================================================================
-- 8. SEMANTIC LAYER: additivity is now explicit and enforced by the query builder
-- =============================================================================
ALTER TABLE semantic.metric ADD COLUMN additivity varchar(14) NOT NULL DEFAULT 'ADDITIVE'
  CHECK (additivity IN ('ADDITIVE','SEMI_ADDITIVE','NON_ADDITIVE'));
UPDATE semantic.metric SET additivity = CASE WHEN is_additive THEN 'ADDITIVE' ELSE 'NON_ADDITIVE' END;
UPDATE semantic.metric SET additivity = 'SEMI_ADDITIVE' WHERE metric_code = 'applications_pending';

INSERT INTO semantic.metric (metric_code, label, description, unit, relation, measure_sql, time_column, dimensions,
                             owner_role, is_additive, certified, additivity) VALUES
 ('office_visits','Service-point visits','Queue tickets issued at domestic offices, border posts and missions.','count',
  'mart_network.network_cube','sum(tickets) FILTER (WHERE org_level = ''OFFICE'' AND service_code <> ''*'')','month_start',
  '{network_code,region_code,org_code,service_code}','Operations',true,true,'ADDITIVE'),
 ('avg_wait_minutes','Average waiting time','Minutes from ticket issue to call, served visitors.','minutes',
  'mart_network.network_cube','round(sum(wait_minutes_sum) FILTER (WHERE org_level = ''OFFICE'' AND service_code <> ''*'') / nullif(sum(waits_measured) FILTER (WHERE org_level = ''OFFICE'' AND service_code <> ''*''), 0), 1)','month_start',
  '{network_code,region_code,org_code,service_code}','Operations',false,true,'NON_ADDITIVE'),
 ('no_show_rate','No-show rate','Tickets and consular appointments where the visitor did not attend, %.','percent',
  'mart_network.network_cube','round(100.0 * sum(no_shows + consular_no_shows) FILTER (WHERE org_level = ''OFFICE'' AND service_code <> ''*'') / nullif(sum(tickets + consular_requests) FILTER (WHERE org_level = ''OFFICE'' AND service_code <> ''*''), 0), 1)','month_start',
  '{network_code,region_code,org_code,service_code}','Operations',false,false,'NON_ADDITIVE'),
 ('consular_requests','Consular requests abroad','Requests at missions: biometrics, collection, ETDs, ID enrolment.','count',
  'mart_network.network_cube','sum(consular_requests) FILTER (WHERE org_level = ''OFFICE'' AND service_code <> ''*'')','month_start',
  '{region_code,org_code,service_code}','Diaspora Services',true,true,'ADDITIVE'),
 ('passports_collected_abroad','Passports collected abroad','Booklets collected by applicants at missions (by dispatch month).','count',
  'mart_network.network_cube','sum(passports_collected) FILTER (WHERE org_level = ''OFFICE'' AND service_code <> ''*'')','month_start',
  '{region_code,org_code}','Diaspora Services',true,true,'ADDITIVE'),
 ('avg_pouch_transit_days','Diplomatic pouch transit','Mean days from dispatch in Kigali to receipt at the mission.','days',
  'mart_network.network_cube','round(sum(transit_days_sum) FILTER (WHERE org_level = ''OFFICE'' AND service_code <> ''*'') / nullif(sum(passports_received) FILTER (WHERE org_level = ''OFFICE'' AND service_code <> ''*''), 0), 1)','month_start',
  '{region_code,org_code}','Diaspora Services',false,false,'NON_ADDITIVE'),
 ('backlog_open','Applications open at month end','Work in progress at each month end (periodic snapshot). SEMI-ADDITIVE: valid across offices and services, never across months.','count',
  'mart_ops.backlog_monthly','sum(backlog_open)','snapshot_month','{network_code,region_code,org_code,service_code}','Operations',false,true,'SEMI_ADDITIVE'),
 ('backlog_over_target','Open beyond charter target','Open applications older than the service-charter target at month end. SEMI-ADDITIVE.','count',
  'mart_ops.backlog_monthly','sum(backlog_over_target)','snapshot_month','{network_code,region_code,org_code,service_code}','Operations',false,false,'SEMI_ADDITIVE'),
 ('permits_in_force','Permits in force','Valid residence and work permits at month end (periodic snapshot). SEMI-ADDITIVE.','count',
  'mart_strategic.permit_stock_monthly','sum(permits_in_force)','snapshot_month','{category_code,service_code,nationality_group}','Visa & Permits',false,true,'SEMI_ADDITIVE');

-- =============================================================================
-- 9. METADATA: fact registry and bus matrix (the enterprise "bus architecture")
-- =============================================================================
CREATE TABLE gov.fact_registry (
    fact_table        text PRIMARY KEY,
    fact_type         varchar(24) NOT NULL CHECK (fact_type IN
                      ('TRANSACTION','PERIODIC_SNAPSHOT','ACCUMULATING_SNAPSHOT','FACTLESS','AGGREGATE','BRIDGE')),
    business_process  text NOT NULL,
    grain             text NOT NULL,
    load_strategy     text NOT NULL,
    owner_role        text NOT NULL
);
INSERT INTO gov.fact_registry VALUES
 ('gold.fact_application','ACCUMULATING_SNAPSHOT','Application processing (visa, passport, permits, citizenship)','One row per application; milestones updated in place','Incremental upsert on (source_system, application_nk)','Operations'),
 ('gold.fact_border_movement','TRANSACTION','Border crossing','One validated, de-duplicated crossing by one traveller','Incremental append, monthly partitions','Border Management'),
 ('gold.fact_revenue','TRANSACTION','Fee collection','One payment transaction (reversals negative)','Incremental upsert on payment_nk','Finance'),
 ('gold.fact_flight_movement','TRANSACTION','Passenger information (aggregate)','One scheduled flight movement at KGL','Incremental upsert on flight_key','NPIU'),
 ('gold.fact_consular_service','ACCUMULATING_SNAPSHOT','Diaspora consular services','One request at a mission (biometrics, collection, ETD, ID enrolment)','Incremental upsert on request_nk','Diaspora Services'),
 ('gold.fact_document_dispatch','ACCUMULATING_SNAPSHOT','Passport logistics to missions','One booklet from personalisation to collection abroad','Incremental upsert on dispatch_nk','Diaspora Services'),
 ('gold.fact_office_visit','TRANSACTION','Front-office service delivery','One queue ticket at a service point','Incremental upsert, monthly partitions','Operations'),
 ('gold.fact_application_backlog_monthly','PERIODIC_SNAPSHOT','Application processing (work in progress)','Office x service x month end','Rebuilt each run from fact_application','Operations'),
 ('gold.fact_permit_stock_monthly','PERIODIC_SNAPSHOT','Foreign resident stock','Permit category x nationality x month end','Rebuilt each run from fact_application','Visa & Permits'),
 ('gold.fact_service_coverage','FACTLESS','Service availability','Office x service x validity period','Rebuilt each run from ref.org_service_capability','Operations'),
 ('gold.bridge_person_nationality','BRIDGE','Nationality (M:N)','Person x nationality x role','Rebuilt from current dim_person','Data Governance'),
 ('gold.bridge_org_hierarchy','BRIDGE','Organisation hierarchy (closure)','Ancestor x descendant','Rebuilt from ref.org_unit','Data Governance'),
 ('gold.bridge_mission_country','BRIDGE','Consular jurisdiction (M:N)','Mission x country x validity period','Rebuilt from ref.mission_accreditation','Diaspora Services'),
 ('mart_network.mv_network_cube','AGGREGATE','Network performance (drill-across)','Month x hierarchy level x service','Refreshed after the DQ gate','Operations');

-- Bus matrix derived from the actual foreign keys, so it can never disagree with the schema.
CREATE VIEW gov.v_bus_matrix AS
SELECT r.fact_table, r.fact_type, r.business_process,
       ft.relname AS fact_name, dt.relname AS dimension, a.attname AS fk_column,
       CASE WHEN a.attname ~ '_date_key$' AND a.attname <> 'date_key' THEN 'role: ' || regexp_replace(a.attname, '_date_key$', '')
            WHEN a.attname = 'nationality_sk' AND dt.relname = 'dim_country' THEN 'role: nationality'
            WHEN a.attname ~ '^(ancestor|descendant)_sk$' THEN 'role: ' || regexp_replace(a.attname, '_sk$', '')
            ELSE NULL END AS role
FROM pg_constraint k
JOIN pg_class ft ON ft.oid = k.conrelid JOIN pg_namespace fn ON fn.oid = ft.relnamespace
JOIN pg_class dt ON dt.oid = k.confrelid JOIN pg_namespace dn ON dn.oid = dt.relnamespace
JOIN pg_attribute a ON a.attrelid = k.conrelid AND a.attnum = k.conkey[1]
JOIN gov.fact_registry r ON r.fact_table = fn.nspname || '.' || ft.relname
WHERE k.contype = 'f' AND dn.nspname = 'gold' AND dt.relname LIKE 'dim_%' AND NOT ft.relispartition;
COMMENT ON VIEW gov.v_bus_matrix IS 'Kimball bus matrix: which conformed dimensions each fact uses, derived from foreign keys.';

-- =============================================================================
-- 10. GOVERNANCE SEEDS: sources, lineage, glossary, DQ rules
-- =============================================================================
INSERT INTO gov.data_source VALUES
 ('SRC-08','Consular case management at missions (mock)','consular_sys','Diaspora Services (proposed)','Head of Diaspora Services (proposed)','MINAFFET / DGIE ICT (UNKNOWN)','Relational OLTP','Rows','UNKNOWN (mock: PostgreSQL)','RESTRICTED','Read-replica pull, updated_at watermark (mission-local time)','Daily','UNKNOWN (synthetic scales only)','Mission-local timestamps without zone; 40+ fee currencies; unknown mission codes','Read-only replica account; national ID excluded by contract','UNKNOWN','DSA-PROTO-INT'),
 ('SRC-09','Queue management at service points (mock)','queue_sys','Operations (proposed)','Head of Customer Service (proposed)','ICT Dept (proposed)','Relational OLTP','Rows','UNKNOWN','INTERNAL','Read-replica pull, updated_at watermark','Daily','UNKNOWN','Tickets closed before called; unknown office codes; open tickets at day end','Read-only replica account','UNKNOWN','DSA-PROTO-INT');

INSERT INTO gov.lineage_edge VALUES
 ('consular_sys.mission_request','bronze.consular_request','ingestion.batch.extract_sources'),
 ('consular_sys.document_dispatch','bronze.document_dispatch','ingestion.batch.extract_sources'),
 ('queue_sys.service_ticket','bronze.service_ticket','ingestion.batch.extract_sources'),
 ('bronze.consular_request','silver.consular_request','transformation/sql/silver/040_network_sources.sql'),
 ('bronze.document_dispatch','silver.document_dispatch','transformation/sql/silver/040_network_sources.sql'),
 ('bronze.service_ticket','silver.service_ticket','transformation/sql/silver/040_network_sources.sql'),
 ('ref.org_unit','gold.bridge_org_hierarchy','transformation/sql/gold/010_dimensions.sql'),
 ('ref.mission_accreditation','gold.bridge_mission_country','transformation/sql/gold/040_snapshots.sql'),
 ('ref.org_service_capability','gold.fact_service_coverage','transformation/sql/gold/040_snapshots.sql'),
 ('ref.public_holiday','gold.dim_date','database/migrations/V4__enterprise_warehouse_expansion.sql'),
 ('silver.consular_request','gold.fact_consular_service','transformation/sql/gold/030_network_facts.sql'),
 ('silver.document_dispatch','gold.fact_document_dispatch','transformation/sql/gold/030_network_facts.sql'),
 ('silver.service_ticket','gold.fact_office_visit','transformation/sql/gold/030_network_facts.sql'),
 ('gold.fact_application','gold.fact_application_backlog_monthly','transformation/sql/gold/040_snapshots.sql'),
 ('gold.fact_application','gold.fact_permit_stock_monthly','transformation/sql/gold/040_snapshots.sql'),
 ('gold.fact_application','mart_network.mv_network_base','ops.refresh_marts()'),
 ('gold.fact_office_visit','mart_network.mv_network_base','ops.refresh_marts()'),
 ('gold.fact_consular_service','mart_network.mv_network_base','ops.refresh_marts()'),
 ('gold.fact_document_dispatch','mart_network.mv_network_base','ops.refresh_marts()'),
 ('gold.fact_border_movement','mart_network.mv_network_base','ops.refresh_marts()'),
 ('mart_network.mv_network_base','mart_network.mv_network_cube','ops.refresh_marts()'),
 ('gold.dim_organisation','mart_network.mv_network_cube','ops.refresh_marts()'),
 ('mart_network.mv_network_cube','mart_network.network_cube','view'),
 ('gold.fact_office_visit','mart_network.mv_office_queue_monthly','ops.refresh_marts()'),
 ('gold.fact_office_visit','mart_network.mv_office_hourly_load','ops.refresh_marts()'),
 ('gold.fact_document_dispatch','mart_network.mv_mission_dispatch_monthly','ops.refresh_marts()'),
 ('gold.fact_application_backlog_monthly','mart_ops.backlog_monthly','view'),
 ('gold.fact_permit_stock_monthly','mart_strategic.permit_stock_monthly','view'),
 ('mart_network.mv_network_base','mart_strategic.mv_monthly_indicator','ops.refresh_marts()'),
 ('mart_network.network_cube','metric:office_visits','semantic.metric'),
 ('mart_network.network_cube','metric:consular_requests','semantic.metric'),
 ('mart_ops.backlog_monthly','metric:backlog_open','semantic.metric'),
 ('metric:office_visits','dashboard:network','frontend'),
 ('metric:consular_requests','dashboard:network','frontend');

INSERT INTO gov.glossary_term VALUES
 ('Service point','Any place where DGIE delivers a service: headquarters, a regional or district office, the RDB desk, a border post or a mission abroad.','Operations','office_visits','proposed'),
 ('Mission','A Rwandan embassy, high commission or consulate-general abroad that captures biometrics, hands over passports and issues emergency travel documents.','Diaspora Services','consular_requests','proposed'),
 ('Consular jurisdiction','The set of countries whose Rwandan residents a mission serves (resident country plus concurrent accreditations).','Diaspora Services',NULL,'proposed'),
 ('Diplomatic pouch transit','Elapsed days from dispatch of a personalised passport in Kigali to its receipt at the mission.','Diaspora Services','avg_pouch_transit_days','proposed'),
 ('Backlog','Applications submitted but not decided at a point in time (a stock, not a flow). Semi-additive: add across offices, never across months.','Operations','backlog_open','proposed'),
 ('Periodic snapshot','A fact table recording the state of a process at regular intervals (here: each month end).','Data Governance',NULL,'proposed'),
 ('Accumulating snapshot','A fact table with one row per process instance, updated as milestones occur.','Data Governance',NULL,'proposed'),
 ('Drill-across','Combining measures from several fact tables through shared (conformed) dimensions.','Data Governance',NULL,'proposed'),
 ('Organisation hierarchy','HQ > network (domestic, border, overseas) > region (province, border sector, continent) > office, post or mission.','Data Governance',NULL,'proposed'),
 ('Umuganda','Monthly community work on the last Saturday; services open late, which shows in the hourly profiles.','Operations',NULL,'proposed'),
 ('Waiting time','Minutes from ticket issue to the visitor being called to a counter.','Operations','avg_wait_minutes','proposed');

INSERT INTO ops.dq_rule (rule_code, dq_dimension, layer, target_table, description, check_sql, threshold_pct, severity, owner_role) VALUES
('DQ15_CONSULAR_MISSION_KNOWN','integrity','gold','gold.fact_consular_service',
 'Every consular request references a known mission.',
 $q$SELECT count(*), count(*) FILTER (WHERE organisation_sk = -1) FROM gold.fact_consular_service$q$, 99.5, 'error', 'Diaspora Services steward'),
('DQ16_CONSULAR_FEE_CONVERTED','accuracy','gold','gold.fact_consular_service',
 'Fee-bearing consular requests convert to USD (an exchange rate exists for the local currency and month).',
 $q$SELECT count(*), count(*) FILTER (WHERE fee_usd IS NULL) FROM gold.fact_consular_service WHERE coalesce(fee_local, 0) > 0$q$, 99, 'warn', 'Finance steward'),
('DQ17_TICKET_SEQUENCE','consistency','silver','silver.quarantine',
 'Queue tickets are not closed before they are called, nor called before they are issued.',
 $q$SELECT (SELECT count(DISTINCT source_pk) FROM bronze.service_ticket),
           (SELECT count(DISTINCT source_pk) FROM silver.quarantine
             WHERE entity = 'service_ticket' AND NOT resolved AND 'ticket_out_of_sequence' = ANY(reasons))$q$, 99, 'warn', 'Operations steward'),
('DQ18_OFFICE_KNOWN','integrity','gold','gold.fact_office_visit',
 'Every service-point visit references a known office.',
 $q$SELECT count(*), count(*) FILTER (WHERE organisation_sk = -1) FROM gold.fact_office_visit$q$, 99, 'warn', 'Operations steward'),
('DQ19_DISPATCH_MILESTONES','consistency','silver','silver.quarantine',
 'Passport dispatch milestones are in order (printed <= dispatched <= received <= collected).',
 $q$SELECT (SELECT count(DISTINCT source_pk) FROM bronze.document_dispatch),
           (SELECT count(DISTINCT source_pk) FROM silver.quarantine
             WHERE entity = 'document_dispatch' AND NOT resolved AND 'milestone_out_of_order' = ANY(reasons))$q$, 99, 'warn', 'Diaspora Services steward'),
('DQ20_DISPATCH_APPLICATION_LINK','integrity','gold','gold.fact_document_dispatch',
 'Every dispatched booklet belongs to a passport application known to the warehouse.',
 $q$SELECT count(*), count(*) FILTER (WHERE f.application_nk IS NULL)
    FROM gold.fact_document_dispatch d
    LEFT JOIN (SELECT application_nk FROM gold.fact_application WHERE source_system = 'passport_sys') f
      ON f.application_nk = d.application_nk$q$, 99, 'warn', 'Diaspora Services steward'),
('DQ21_VISIT_OPENING_HOURS','validity','gold','gold.fact_office_visit',
 'Tickets are issued within plausible opening hours (06:00-20:00 office-local time).',
 $q$SELECT count(*), count(*) FILTER (WHERE time_key < 360 OR time_key >= 1200) FROM gold.fact_office_visit$q$, 99, 'info', 'Operations steward'),
('DQ22_BACKLOG_RECONCILES','consistency','gold','gold.fact_application_backlog_monthly',
 'The latest month-end backlog snapshot equals the applications the accumulating snapshot shows open at that month end.',
 $q$WITH h AS (SELECT max(snapshot_month) AS m FROM gold.fact_application_backlog_monthly),
         o AS (SELECT count(*) AS n FROM gold.fact_application f, h
               WHERE h.m IS NOT NULL AND f.submitted_at < ((h.m + interval '1 month')::timestamp AT TIME ZONE 'Africa/Kigali')
                 AND (NOT f.is_decided OR coalesce(f.decision_at, f.submitted_at)
                                          >= ((h.m + interval '1 month')::timestamp AT TIME ZONE 'Africa/Kigali')))
    SELECT o.n, abs(o.n - coalesce((SELECT sum(backlog_open) FROM gold.fact_application_backlog_monthly b, h
                                    WHERE b.snapshot_month = h.m), 0))
    FROM o$q$,
 100, 'error', 'Data Governance');

-- =============================================================================
-- 11. PRIVILEGES AND ROW-LEVEL SECURITY for the new objects (default deny remains)
-- =============================================================================
REVOKE EXECUTE ON FUNCTION gold.allowed_org_codes() FROM PUBLIC;
GRANT USAGE ON SCHEMA mart_network TO ridwip_etl, ridwip_viewer, ridwip_analyst, ridwip_steward, ridwip_query_ro;
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA staging, silver, gold TO ridwip_etl;
GRANT SELECT, INSERT ON ALL TABLES IN SCHEMA bronze TO ridwip_etl;
GRANT SELECT ON ALL TABLES IN SCHEMA ref, semantic, gov TO ridwip_etl;
GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA ops TO ridwip_etl;
GRANT SELECT ON ALL TABLES IN SCHEMA mart_network TO ridwip_etl;
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA silver, gold, ops, gov TO ridwip_etl;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA silver, gold TO ridwip_etl;

GRANT SELECT ON mart_network.network_cube, mart_network.office_queue_monthly, mart_network.office_hourly_load,
                mart_network.mission_dispatch_monthly, mart_network.office_directory, mart_network.mission_accreditation,
                mart_ops.backlog_monthly, mart_strategic.permit_stock_monthly
   TO ridwip_viewer, ridwip_analyst, ridwip_steward, ridwip_query_ro;
-- Re-created strategic views lose their grants: restore them.
GRANT SELECT ON mart_strategic.monthly_indicator, mart_strategic.kpi_summary
   TO ridwip_viewer, ridwip_analyst, ridwip_steward, ridwip_query_ro;
GRANT EXECUTE ON FUNCTION gold.allowed_org_codes()
   TO ridwip_viewer, ridwip_analyst, ridwip_steward, ridwip_query_ro, ridwip_auditor;

GRANT SELECT ON gold.bridge_org_hierarchy, gold.bridge_mission_country, gold.dim_consular_request_type,
                gold.fact_consular_service, gold.fact_document_dispatch, gold.fact_office_visit,
                gold.fact_application_backlog_monthly, gold.fact_permit_stock_monthly, gold.fact_service_coverage
   TO ridwip_analyst, ridwip_query_ro;
-- The query role reads fact_application by column list (no person key): add the new columns.
GRANT SELECT (valid_from_date, valid_to_date) ON gold.fact_application TO ridwip_query_ro;
GRANT SELECT ON gov.fact_registry, gov.v_bus_matrix TO ridwip_analyst, ridwip_steward;

ALTER TABLE gold.fact_consular_service             ENABLE ROW LEVEL SECURITY;
ALTER TABLE gold.fact_document_dispatch            ENABLE ROW LEVEL SECURITY;
ALTER TABLE gold.fact_office_visit                 ENABLE ROW LEVEL SECURITY;
ALTER TABLE gold.fact_application_backlog_monthly  ENABLE ROW LEVEL SECURITY;
CREATE POLICY org_scope_read ON gold.fact_consular_service FOR SELECT
  USING ((SELECT gold.allowed_org_sks()) IS NULL OR organisation_sk = ANY ((SELECT gold.allowed_org_sks())::integer[]));
CREATE POLICY org_scope_read ON gold.fact_document_dispatch FOR SELECT
  USING ((SELECT gold.allowed_org_sks()) IS NULL OR organisation_sk = ANY ((SELECT gold.allowed_org_sks())::integer[]));
CREATE POLICY org_scope_read ON gold.fact_office_visit FOR SELECT
  USING ((SELECT gold.allowed_org_sks()) IS NULL OR organisation_sk = ANY ((SELECT gold.allowed_org_sks())::integer[]));
CREATE POLICY org_scope_read ON gold.fact_application_backlog_monthly FOR SELECT
  USING ((SELECT gold.allowed_org_sks()) IS NULL OR organisation_sk = ANY ((SELECT gold.allowed_org_sks())::integer[]));
