-- =============================================================================
-- RIDWIP: SCHEMAS AND OPERATIONAL METADATA (database: ridwip_dw)
-- Layer map:
--   staging   transient landing tables (truncate/reload per batch)
--   bronze    RAW layer: append-only, source-faithful JSONB payloads (RESTRICTED)
--   silver    CLEANSED + INTEGRATED layer: typed, standardised, de-duplicated,
--             tokenised identifiers, entity resolution (RESTRICTED)
--   ref       reference and master data (countries, posts, service catalogue)
--   gold      ENTERPRISE DW: conformed dimensions and facts (pseudonymised)
--   mart_*    DATA MARTS: aggregated, suppressed, role-filtered views
--   semantic  METRICS LAYER: governed metric definitions
--   gov       GOVERNANCE: catalogue, glossary, lineage, DSAs, retention
--   ops       pipeline runs, watermarks, DQ, reconciliation
--   audit     hash-chained immutable audit log
--   app       application users, roles, query history
-- =============================================================================

CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS bronze;
CREATE SCHEMA IF NOT EXISTS silver;
CREATE SCHEMA IF NOT EXISTS ref;
CREATE SCHEMA IF NOT EXISTS gold;
CREATE SCHEMA IF NOT EXISTS mart_ops;
CREATE SCHEMA IF NOT EXISTS mart_border;
CREATE SCHEMA IF NOT EXISTS mart_revenue;
CREATE SCHEMA IF NOT EXISTS mart_strategic;
CREATE SCHEMA IF NOT EXISTS semantic;
CREATE SCHEMA IF NOT EXISTS gov;
CREATE SCHEMA IF NOT EXISTS ops;
CREATE SCHEMA IF NOT EXISTS audit;
CREATE SCHEMA IF NOT EXISTS app;

COMMENT ON SCHEMA bronze IS 'Raw layer: append-only source payloads. RESTRICTED. Short retention.';
COMMENT ON SCHEMA silver IS 'Cleansed and integrated layer: typed, standardised, tokenised. RESTRICTED.';
COMMENT ON SCHEMA gold   IS 'Enterprise data warehouse: conformed dimensional model, pseudonymised.';

-- ---------------------------------------------------------------------------
-- Pipeline run log
-- ---------------------------------------------------------------------------
CREATE TABLE ops.etl_run (
    run_id          bigserial PRIMARY KEY,
    pipeline        varchar(50)  NOT NULL,
    mode            varchar(12)  NOT NULL CHECK (mode IN ('full','incremental')),
    status          varchar(12)  NOT NULL DEFAULT 'running'
                    CHECK (status IN ('running','succeeded','failed','partial')),
    triggered_by    varchar(100) NOT NULL DEFAULT current_user,
    params          jsonb        NOT NULL DEFAULT '{}'::jsonb,
    started_at      timestamptz  NOT NULL DEFAULT now(),
    finished_at     timestamptz,
    error_message   text
);
COMMENT ON TABLE ops.etl_run IS 'One row per orchestrated pipeline execution.';

CREATE TABLE ops.etl_task_run (
    task_run_id     bigserial PRIMARY KEY,
    run_id          bigint NOT NULL REFERENCES ops.etl_run(run_id),
    task_name       varchar(80) NOT NULL,
    attempt         smallint NOT NULL DEFAULT 1,
    status          varchar(12) NOT NULL CHECK (status IN ('running','succeeded','failed','skipped')),
    started_at      timestamptz NOT NULL DEFAULT now(),
    finished_at     timestamptz,
    rows_in         bigint,
    rows_out        bigint,
    message         text
);
CREATE INDEX ON ops.etl_task_run (run_id);

CREATE TABLE ops.watermark (
    source_entity   varchar(80) PRIMARY KEY,
    watermark_value text        NOT NULL,
    updated_at      timestamptz NOT NULL DEFAULT now(),
    run_id          bigint REFERENCES ops.etl_run(run_id)
);
COMMENT ON TABLE ops.watermark IS 'High-water marks for incremental extraction (source timestamps) and layer processing (bronze ids).';

CREATE TABLE ops.source_contract (
    source_entity    varchar(80) PRIMARY KEY,
    source_system    varchar(30) NOT NULL,
    expected_columns text[]      NOT NULL,
    primary_key      text        NOT NULL,
    change_column    text,
    excluded_columns text[]      NOT NULL DEFAULT '{}',   -- present in source, deliberately NOT ingested (minimisation)
    contract_version int         NOT NULL DEFAULT 1
);

CREATE TABLE ops.schema_drift_event (
    drift_id        bigserial PRIMARY KEY,
    run_id          bigint REFERENCES ops.etl_run(run_id),
    source_entity   varchar(80) NOT NULL,
    added_columns   text[] NOT NULL DEFAULT '{}',
    missing_columns text[] NOT NULL DEFAULT '{}',
    detected_at     timestamptz NOT NULL DEFAULT now(),
    acknowledged    boolean NOT NULL DEFAULT false
);

CREATE TABLE ops.reconciliation (
    recon_id          bigserial PRIMARY KEY,
    run_id            bigint NOT NULL REFERENCES ops.etl_run(run_id),
    entity            varchar(80) NOT NULL,
    source_count      bigint,
    bronze_count      bigint,
    silver_count      bigint,
    quarantined_count bigint,
    gold_count        bigint,
    status            varchar(10) NOT NULL CHECK (status IN ('match','mismatch','n/a')),
    note              text,
    checked_at        timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- Data quality rule registry and results
-- ---------------------------------------------------------------------------
CREATE TABLE ops.dq_rule (
    rule_code       varchar(40) PRIMARY KEY,
    dq_dimension    varchar(20) NOT NULL CHECK (dq_dimension IN
                    ('completeness','accuracy','consistency','uniqueness','validity','timeliness','integrity')),
    layer           varchar(10) NOT NULL CHECK (layer IN ('bronze','silver','gold')),
    target_table    text        NOT NULL,
    description     text        NOT NULL,
    -- check_sql must return exactly one row: (total_count bigint, failed_count bigint)
    check_sql       text        NOT NULL,
    threshold_pct   numeric(5,2) NOT NULL DEFAULT 99.00,   -- minimum pass %
    severity        varchar(8)  NOT NULL DEFAULT 'warn' CHECK (severity IN ('info','warn','error')),
    owner_role      varchar(60) NOT NULL,
    is_active       boolean     NOT NULL DEFAULT true
);

CREATE TABLE ops.dq_result (
    result_id       bigserial PRIMARY KEY,
    run_id          bigint REFERENCES ops.etl_run(run_id),
    rule_code       varchar(40) NOT NULL REFERENCES ops.dq_rule(rule_code),
    total_count     bigint NOT NULL,
    failed_count    bigint NOT NULL,
    pass_pct        numeric(6,2) NOT NULL,
    passed          boolean NOT NULL,
    executed_at     timestamptz NOT NULL DEFAULT now(),
    error_message   text
);
CREATE INDEX ON ops.dq_result (rule_code, executed_at DESC);
CREATE INDEX ON ops.dq_result (run_id);

-- ---------------------------------------------------------------------------
-- Partition management (SECURITY DEFINER so the ETL role needs no DDL rights)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION ops.ensure_month_partitions(p_table regclass, p_from date, p_to date)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  m date := date_trunc('month', p_from)::date;
  created int := 0;
  part_name text;
  base_schema text;
  base_name text;
BEGIN
  SELECT n.nspname, c.relname INTO base_schema, base_name
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE c.oid = p_table;
  WHILE m <= p_to LOOP
    part_name := format('%s_%s', base_name, to_char(m, 'YYYYMM'));
    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                   WHERE n.nspname = base_schema AND c.relname = part_name) THEN
      EXECUTE format('CREATE TABLE %I.%I PARTITION OF %s FOR VALUES FROM (%L) TO (%L)',
                     base_schema, part_name, p_table, m, (m + interval '1 month')::date);
      created := created + 1;
    END IF;
    m := (m + interval '1 month')::date;
  END LOOP;
  RETURN created;
END $$;
COMMENT ON FUNCTION ops.ensure_month_partitions IS 'Creates monthly range partitions [p_from, p_to] if missing. Idempotent.';
