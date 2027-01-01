-- =============================================================================
-- RIDWIP: GOLD FACT TABLES (galaxy / fact constellation sharing conformed dims)
-- =============================================================================

-- ---------------------------------------------------------------------------
-- fact_application: ACCUMULATING SNAPSHOT
-- Grain: one row per application in any service (visa, passport, permits, citizenship).
-- The row is updated as milestones occur (submitted -> decided -> issued).
-- It implements the candidate FactImmigrationApplications, FactVisaApplications,
-- FactVisaDecisions, FactPassportIssuance, FactPermitIssuance and FactProcessingTimes.
-- Those become filtered views (see 070_marts.sql), which avoids five near-identical facts.
-- ---------------------------------------------------------------------------
CREATE TABLE gold.fact_application (
    application_sk        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_system         varchar(20) NOT NULL,
    application_nk        varchar(40) NOT NULL,         -- degenerate dimension (source application id)
    service_sk            integer NOT NULL REFERENCES gold.dim_service(service_sk),
    service_category_sk   integer NOT NULL REFERENCES gold.dim_service_category(service_category_sk),
    person_sk             bigint  NOT NULL REFERENCES gold.dim_person(person_sk),
    nationality_sk        integer NOT NULL REFERENCES gold.dim_country(country_sk),
    organisation_sk       integer NOT NULL REFERENCES gold.dim_organisation(organisation_sk),
    channel_sk            integer NOT NULL REFERENCES gold.dim_channel(channel_sk),
    status_sk             integer NOT NULL REFERENCES gold.dim_application_status(status_sk),
    age_band_sk           integer NOT NULL REFERENCES gold.dim_age_band(age_band_sk),
    submitted_date_key    integer NOT NULL REFERENCES gold.dim_date(date_key),
    decision_date_key     integer NOT NULL REFERENCES gold.dim_date(date_key),   -- -1 until decided
    issued_date_key       integer NOT NULL REFERENCES gold.dim_date(date_key),   -- -1 until issued
    submitted_at          timestamptz NOT NULL,
    decision_at           timestamptz,
    -- measures
    application_count     smallint NOT NULL DEFAULT 1,
    is_decided            boolean NOT NULL,
    is_approved           boolean NOT NULL,
    is_rejected           boolean NOT NULL,
    processing_days       numeric(8,2),                    -- decision_at - submitted_at, in days
    within_charter_target boolean,
    fee_amount_usd        numeric(12,2),
    etl_run_id            bigint NOT NULL,
    etl_updated_at        timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT fact_application_nk_uq UNIQUE (source_system, application_nk),
    CONSTRAINT fact_application_decision_ck CHECK (decision_at IS NULL OR decision_at >= submitted_at)
);
COMMENT ON TABLE gold.fact_application IS 'Accumulating snapshot, one row per application across services.';

-- ---------------------------------------------------------------------------
-- fact_border_movement: TRANSACTION FACT, range-partitioned by month
-- Grain: one validated, de-duplicated crossing (entry or exit) by one traveller.
-- ---------------------------------------------------------------------------
CREATE TABLE gold.fact_border_movement (
    movement_sk           bigint GENERATED ALWAYS AS IDENTITY,
    event_id              uuid NOT NULL,                 -- degenerate (source event id)
    movement_date         date NOT NULL,                 -- partition key (Africa/Kigali local date)
    date_key              integer NOT NULL,
    time_key              smallint NOT NULL,
    border_post_sk        integer NOT NULL,
    organisation_sk       integer NOT NULL,
    person_sk             bigint  NOT NULL,              -- RESTRICTED column (column-level security)
    nationality_sk        integer NOT NULL,
    document_type_sk      integer NOT NULL,
    movement_profile_sk   integer NOT NULL,
    age_band_sk           integer NOT NULL,
    movement_count        smallint NOT NULL DEFAULT 1,
    is_late_arrival       boolean NOT NULL,
    etl_run_id            bigint NOT NULL,
    PRIMARY KEY (movement_date, movement_sk),
    UNIQUE (event_id, movement_date)
) PARTITION BY RANGE (movement_date);
-- Foreign keys for this partitioned table are declared in database/indexes/065_indexes.sql
-- (FKs from partitioned tables are supported since PostgreSQL 12).
COMMENT ON TABLE gold.fact_border_movement IS 'Transaction fact: border crossings, partitioned monthly by movement_date.';
COMMENT ON COLUMN gold.fact_border_movement.person_sk IS 'RESTRICTED. Hidden from viewer roles by column privileges.';

-- ---------------------------------------------------------------------------
-- fact_revenue: TRANSACTION FACT. Grain: one payment transaction.
-- ---------------------------------------------------------------------------
CREATE TABLE gold.fact_revenue (
    revenue_sk            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    payment_nk            varchar(30) NOT NULL UNIQUE,
    application_nk        varchar(40),
    service_sk            integer NOT NULL REFERENCES gold.dim_service(service_sk),
    channel_sk            integer NOT NULL REFERENCES gold.dim_channel(channel_sk),
    date_key              integer NOT NULL REFERENCES gold.dim_date(date_key),
    amount_original       numeric(14,2) NOT NULL,
    currency_original     char(3) NOT NULL,
    amount_usd            numeric(14,2) NOT NULL,
    amount_rwf            numeric(16,2) NOT NULL,
    is_reversal           boolean NOT NULL,
    etl_run_id            bigint NOT NULL
);

-- ---------------------------------------------------------------------------
-- fact_flight_arrival_daily: PERIODIC AGGREGATE (from NPIU API aggregates)
-- Grain: one scheduled flight movement (arrival/departure) at KGL. No passenger-level data.
-- ---------------------------------------------------------------------------
CREATE TABLE gold.fact_flight_movement (
    flight_movement_sk    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    flight_key            text NOT NULL UNIQUE,
    date_key              integer NOT NULL REFERENCES gold.dim_date(date_key),
    time_key              smallint NOT NULL REFERENCES gold.dim_time(time_key),
    border_post_sk        integer NOT NULL REFERENCES gold.dim_border_post(border_post_sk),
    carrier_code          varchar(3) NOT NULL,
    other_airport         varchar(3) NOT NULL,
    direction             varchar(3) NOT NULL,
    passengers_total      integer NOT NULL,
    crew_total            integer NOT NULL,
    final_transmission    varchar(12) NOT NULL,
    etl_run_id            bigint NOT NULL
);
