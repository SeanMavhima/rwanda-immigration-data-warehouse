-- =============================================================================
-- RIDWIP: STAGING (transient) and BRONZE (raw, append-only) layers
-- -----------------------------------------------------------------------------
-- Every source entity has:
--   staging.<entity>  UNLOGGED landing table, truncated per batch (bulk COPY target)
--   bronze.<entity>   append-only history of every distinct version received
-- Idempotency: UNIQUE (source_pk, record_hash). Re-delivering the same version
-- is a no-op, and a changed record (new hash) is appended as a new version.
-- Schema evolution: the full source row is kept as JSONB, so new source columns
-- are preserved without DDL and reported as drift (ops.schema_drift_event).
-- Classification: RESTRICTED (contains raw personal data). Access: ridwip_etl only.
-- =============================================================================

CREATE OR REPLACE FUNCTION ops.create_bronze_entity(p_entity text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE format($f$
    CREATE UNLOGGED TABLE IF NOT EXISTS staging.%1$I (
        source_pk         text        NOT NULL,
        source_updated_at timestamptz,
        record_hash       char(32)    NOT NULL,
        payload           jsonb       NOT NULL
    )$f$, p_entity);

  EXECUTE format($f$
    CREATE TABLE IF NOT EXISTS bronze.%1$I (
        bronze_id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
        etl_run_id        bigint      NOT NULL REFERENCES ops.etl_run(run_id),
        source_system     varchar(30) NOT NULL,
        source_pk         text        NOT NULL,
        source_updated_at timestamptz,
        record_hash       char(32)    NOT NULL,
        payload           jsonb       NOT NULL,
        ingested_at       timestamptz NOT NULL DEFAULT now(),
        CONSTRAINT %2$I UNIQUE (source_pk, record_hash)
    )$f$, p_entity, p_entity || '_version_uq');

  EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON bronze.%I (etl_run_id)', p_entity || '_run_ix', p_entity);
  EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON bronze.%I (ingested_at)', p_entity || '_ing_ix', p_entity);
  EXECUTE format('COMMENT ON TABLE bronze.%I IS %L', p_entity,
                 'RAW append-only versions of source entity ' || p_entity || '. RESTRICTED.');
END $$;

SELECT ops.create_bronze_entity(e) FROM unnest(ARRAY[
  'visa_applicant', 'visa_application',
  'passport_citizen', 'passport_application',
  'permit_resident', 'permit_application',
  'border_crossing', 'citizenship_case',
  'payment_txn',       -- file feed (CSV + manifest) from the payment/revenue system
  'api_flight_msg'     -- event feed (JSON lines) of flight-level API aggregates from NPIU
]) AS e;

-- Files received (secure file transfer) with integrity verification.
CREATE TABLE ops.file_receipt (
    file_id        bigserial PRIMARY KEY,
    run_id         bigint REFERENCES ops.etl_run(run_id),
    feed           varchar(40) NOT NULL,
    file_name      text NOT NULL,
    sha256         char(64) NOT NULL,
    expected_sha256 char(64),
    row_count      bigint,
    status         varchar(12) NOT NULL CHECK (status IN ('accepted','rejected','duplicate')),
    reason         text,
    received_at    timestamptz NOT NULL DEFAULT now(),
    UNIQUE (feed, sha256, status)
);

-- Processed event ids for the idempotent event consumer.
CREATE TABLE ops.processed_message (
    message_id     text PRIMARY KEY,
    feed           varchar(40) NOT NULL,
    run_id         bigint REFERENCES ops.etl_run(run_id),
    processed_at   timestamptz NOT NULL DEFAULT now()
);
