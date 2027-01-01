-- =============================================================================
-- RIDWIP: SILVER LAYER (cleansed, standardised, integrated). RESTRICTED.
-- -----------------------------------------------------------------------------
-- Privacy by design: names, document numbers and national IDs NEVER enter
-- Silver in clear text. They are converted to keyed HMAC-SHA256 tokens using a
-- secret "pepper" that is provided to the ETL session at runtime
-- (setting ridwip.pepper, sourced from a secrets manager in production).
-- Without the pepper the tokens cannot be reversed or recomputed (pseudonymisation
-- under Law 058/2021). Birth date, sex and nationality are kept because they are
-- needed for the golden record and for age bands. They are generalised in Gold.
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;
CREATE EXTENSION IF NOT EXISTS unaccent WITH SCHEMA public;

-- ---------------------------------------------------------------------------
-- Watermark helpers (layer processing positions)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION ops.get_wm(p_entity text) RETURNS bigint
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT COALESCE((SELECT watermark_value::bigint FROM ops.watermark WHERE source_entity = p_entity), 0)
$$;

CREATE OR REPLACE FUNCTION ops.set_wm(p_entity text, p_value bigint) RETURNS void
LANGUAGE sql AS $$
  INSERT INTO ops.watermark (source_entity, watermark_value, updated_at, run_id)
  VALUES (p_entity, p_value::text, now(), current_setting('ridwip.run_id')::bigint)
  ON CONFLICT (source_entity) DO UPDATE
     SET watermark_value = EXCLUDED.watermark_value, updated_at = now(), run_id = EXCLUDED.run_id
$$;

-- ---------------------------------------------------------------------------
-- Normalisation and tokenisation
-- ---------------------------------------------------------------------------
-- Uppercase, strip accents and non-alphanumerics: 'ab-12 3' -> 'AB123'
CREATE OR REPLACE FUNCTION silver.norm_id(p text) RETURNS text
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT NULLIF(regexp_replace(upper(public.unaccent(p)), '[^A-Z0-9]', '', 'g'), '')
$$;

-- Name key that is independent of field layout and order:
-- 'Mukamana  Aline' and 'ALINE MUKAMANA' both become 'ALINE MUKAMANA'
CREATE OR REPLACE FUNCTION silver.name_key(p text) RETURNS text
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT NULLIF(string_agg(t, ' ' ORDER BY t), '')
  FROM regexp_split_to_table(regexp_replace(upper(public.unaccent(coalesce(p,''))), '[^A-Z ]', ' ', 'g'), '\s+') AS t
  WHERE t <> ''
$$;

-- Keyed HMAC token. Fails closed: raises an error if the pepper is not set.
CREATE OR REPLACE FUNCTION silver.tok(p text) RETURNS char(64)
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT CASE WHEN p IS NULL THEN NULL
         ELSE encode(public.hmac(p, current_setting('ridwip.pepper'), 'sha256'), 'hex') END
$$;

-- Travel document token = HMAC(issuing country ':' normalised number)
CREATE OR REPLACE FUNCTION silver.doc_tok(p_country text, p_number text) RETURNS char(64)
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT CASE WHEN p_country IS NULL OR silver.norm_id(p_number) IS NULL THEN NULL
         ELSE silver.tok(p_country || ':' || silver.norm_id(p_number)) END
$$;

CREATE OR REPLACE FUNCTION silver.country(p text) RETURNS char(3)
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT conformed_code::char(3) FROM ref.code_map
  WHERE source_system = '*' AND code_type = 'country' AND source_code = upper(trim(p))
$$;

CREATE OR REPLACE FUNCTION silver.code(p_system text, p_type text, p text) RETURNS varchar
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT conformed_code FROM ref.code_map
  WHERE source_system IN (p_system, '*') AND code_type = p_type AND source_code = upper(trim(p))
  ORDER BY (source_system = '*') LIMIT 1
$$;

-- ---------------------------------------------------------------------------
-- Quarantine for records that fail blocking validation rules
-- ---------------------------------------------------------------------------
CREATE TABLE silver.quarantine (
    quarantine_id   bigserial PRIMARY KEY,
    etl_run_id      bigint NOT NULL REFERENCES ops.etl_run(run_id),
    entity          varchar(40) NOT NULL,
    source_pk       text NOT NULL,
    bronze_id       bigint NOT NULL,
    reasons         text[] NOT NULL,
    quarantined_at  timestamptz NOT NULL DEFAULT now(),
    resolved        boolean NOT NULL DEFAULT false,
    resolved_run_id bigint
);
CREATE INDEX ON silver.quarantine (entity, source_pk);
COMMENT ON TABLE silver.quarantine IS 'Records rejected by validation, kept with reasons for steward review. Payload remains in Bronze (bronze_id).';

-- ---------------------------------------------------------------------------
-- Standardised entity tables
-- ---------------------------------------------------------------------------
CREATE TABLE silver.visa_applicant (
    applicant_id      bigint PRIMARY KEY,
    name_token        char(64),
    doc_token         char(64),
    birth_date        date,
    sex               char(1),
    nationality_iso3  char(3) NOT NULL REFERENCES ref.country(iso3),
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);

CREATE TABLE silver.visa_application (
    app_id            bigint PRIMARY KEY,
    applicant_id      bigint NOT NULL,
    category_code     varchar(20) NOT NULL,
    channel_code      varchar(10) NOT NULL,
    port_code         varchar(10),
    submitted_at      timestamptz NOT NULL,
    decision_at       timestamptz,
    status_code       varchar(20) NOT NULL REFERENCES ref.application_status(status_code),
    fee_amount        numeric(12,2),
    fee_currency      char(3) NOT NULL DEFAULT 'USD',
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);
CREATE INDEX ON silver.visa_application (etl_run_id);

CREATE TABLE silver.passport_citizen (
    citizen_id        bigint PRIMARY KEY,
    nid_token         char(64) NOT NULL,
    name_token        char(64),
    birth_date        date,
    sex               char(1),
    district_code     varchar(10),
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);

CREATE TABLE silver.passport_application (
    app_ref           varchar(20) PRIMARY KEY,
    citizen_id        bigint NOT NULL,
    category_code     varchar(20) NOT NULL,
    office_code       varchar(10) NOT NULL,
    submitted_at      timestamptz NOT NULL,
    status_code       varchar(20) NOT NULL REFERENCES ref.application_status(status_code),
    decision_at       timestamptz,
    issued_at         timestamptz,
    passport_token    char(64),
    fee_amount        numeric(12,2),
    fee_currency      char(3) NOT NULL DEFAULT 'RWF',
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);
CREATE INDEX ON silver.passport_application (etl_run_id);

CREATE TABLE silver.permit_resident (
    resident_id       bigint PRIMARY KEY,
    name_token        char(64),
    doc_token         char(64),
    birth_date        date,
    sex               char(1),
    nationality_iso3  char(3) NOT NULL REFERENCES ref.country(iso3),
    employer_sector   varchar(50),
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);

CREATE TABLE silver.permit_application (
    permit_app_id     bigint PRIMARY KEY,
    resident_id       bigint NOT NULL,
    category_code     varchar(20) NOT NULL,
    service_code      varchar(20) NOT NULL,
    submitted_at      timestamptz NOT NULL,
    status_code       varchar(20) NOT NULL REFERENCES ref.application_status(status_code),
    decision_at       timestamptz,
    valid_from        date,
    valid_to          date,
    fee_amount        numeric(12,2),
    fee_currency      char(3),
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);
CREATE INDEX ON silver.permit_application (etl_run_id);

CREATE TABLE silver.border_crossing (
    event_id          uuid PRIMARY KEY,
    post_code         varchar(10) NOT NULL,
    direction         varchar(3) NOT NULL CHECK (direction IN ('IN','OUT')),
    event_ts          timestamptz NOT NULL,
    event_local_date  date NOT NULL,
    doc_type          varchar(5) NOT NULL,
    doc_token         char(64) NOT NULL,
    nid_token         char(64),          -- Rwandan national ID card crossings: same token as the passport system's NID
    doc_country       char(3),
    nationality_iso3  char(3) NOT NULL REFERENCES ref.country(iso3),
    birth_date        date,
    sex               char(1),
    transport_mode    varchar(10) NOT NULL,
    recorded_at       timestamptz NOT NULL,
    is_late_arrival   boolean NOT NULL,
    duplicate_of      uuid,               -- set when the event is a double scan of an earlier event
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);
CREATE INDEX ON silver.border_crossing (etl_run_id);
CREATE INDEX ON silver.border_crossing (doc_token, post_code, direction, event_ts);

CREATE TABLE silver.citizenship_case (
    case_id           bigint PRIMARY KEY,
    applicant_ref     bigint,
    category_code     varchar(20) NOT NULL,
    submitted_date    date NOT NULL,
    status_code       varchar(20) NOT NULL REFERENCES ref.application_status(status_code),
    outcome_date      date,
    source_updated_at timestamptz NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);
CREATE INDEX ON silver.citizenship_case (etl_run_id);

CREATE TABLE silver.payment (
    payment_ref       varchar(30) PRIMARY KEY,
    service_code      varchar(20) NOT NULL REFERENCES ref.service(service_code),
    application_ref   varchar(30),
    amount            numeric(14,2) NOT NULL,
    currency          char(3) NOT NULL,
    channel_code      varchar(20) NOT NULL,
    paid_at           timestamptz NOT NULL,
    status            varchar(10) NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);
CREATE INDEX ON silver.payment (etl_run_id);

CREATE TABLE silver.api_flight (
    flight_key        text PRIMARY KEY,          -- flight_no|scheduled date|direction
    message_id        text NOT NULL,
    flight_no         varchar(10) NOT NULL,
    carrier_code      varchar(3)  NOT NULL,
    other_airport     varchar(3)  NOT NULL,      -- IATA code of origin/destination
    scheduled_at      timestamptz NOT NULL,
    direction         varchar(3) NOT NULL,
    transmission      varchar(12) NOT NULL,      -- CI_CLOSE / OFF_BLOCKS
    passengers_total  integer NOT NULL,
    crew_total        integer NOT NULL,
    bronze_id         bigint NOT NULL,
    etl_run_id        bigint NOT NULL
);

-- ---------------------------------------------------------------------------
-- Integrated layer: entity resolution
-- ---------------------------------------------------------------------------
CREATE TABLE silver.identity_token (
    source_system     varchar(20) NOT NULL,
    source_person_id  text NOT NULL,
    token_type        varchar(10) NOT NULL,      -- DOC, NID, NMDOB
    token             char(64) NOT NULL,
    PRIMARY KEY (source_system, source_person_id, token_type, token)
);
CREATE INDEX ON silver.identity_token (token);

CREATE SEQUENCE silver.person_uid_seq;

CREATE TABLE silver.person_xref (
    source_system     varchar(20) NOT NULL,
    source_person_id  text NOT NULL,
    person_uid        bigint NOT NULL,
    first_seen_run    bigint NOT NULL,
    last_assigned_run bigint NOT NULL,
    PRIMARY KEY (source_system, source_person_id)
);
CREATE INDEX ON silver.person_xref (person_uid);
COMMENT ON TABLE silver.person_xref IS 'Re-identification bridge (source record -> internal person). HIGHLY RESTRICTED: DPO and ETL only.';

CREATE TABLE silver.person_merge_log (
    merged_uid   bigint NOT NULL,
    survivor_uid bigint NOT NULL,
    run_id       bigint NOT NULL,
    merged_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE silver.person (
    person_uid        bigint PRIMARY KEY,
    person_pid        varchar(24) NOT NULL UNIQUE,   -- pseudonym published to Gold
    sex               char(1),
    birth_date        date,
    nationality_iso3  char(3),
    source_systems    text[] NOT NULL,
    attr_hash         char(32) NOT NULL,
    updated_run       bigint NOT NULL
);
COMMENT ON TABLE silver.person IS 'Golden record per resolved person (survivorship: passport > permit > visa > border).';
