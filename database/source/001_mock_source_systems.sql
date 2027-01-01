-- =============================================================================
-- RIDWIP: MOCK OPERATIONAL SOURCE SYSTEMS (database: ridwip_source)
-- -----------------------------------------------------------------------------
-- These schemas are FICTIONAL. They do NOT describe any real DGIE system.
-- Real source structures are UNKNOWN (see docs/requirements/03-stakeholder-questions.md).
-- The mock systems intentionally use inconsistent conventions (alpha-2 vs
-- alpha-3 country codes, different name layouts, different status codes and
-- timestamp types), so the warehouse pipeline has to standardise them the
-- way a real multi-system integration would.
-- All data loaded into them is synthetic.
-- =============================================================================

DROP SCHEMA IF EXISTS visa_sys, passport_sys, permit_sys, border_sys, nationality_sys, synthetic_truth CASCADE;

-- -----------------------------------------------------------------------------
-- SRC-01 Visa application system (mock)
-- -----------------------------------------------------------------------------
CREATE SCHEMA visa_sys;

CREATE TABLE visa_sys.applicant (
    applicant_id      bigint PRIMARY KEY,
    full_name         varchar(200) NOT NULL,          -- "GIVEN SURNAME" free text
    date_of_birth     date,                           -- nullable (DQ defect injected)
    sex               char(1),                        -- M / F / X
    nationality_code  varchar(3),                     -- mixed alpha-2 / alpha-3 (defect)
    passport_no       varchar(20),
    email             varchar(200),
    created_at        timestamp without time zone NOT NULL,   -- local time, no tz
    updated_at        timestamp without time zone NOT NULL
);

CREATE TABLE visa_sys.visa_application (
    app_id            bigint PRIMARY KEY,
    applicant_id      bigint NOT NULL REFERENCES visa_sys.applicant(applicant_id),
    visa_type_code    varchar(10) NOT NULL,
    channel           varchar(10) NOT NULL,           -- ONLINE / ARRIVAL
    port_of_entry     varchar(10),                    -- border post code for arrival visas
    submitted_at      timestamp without time zone NOT NULL,
    status            varchar(20) NOT NULL,           -- SUBMITTED, UNDER_REVIEW, APPROVED, REJECTED, ISSUED
    decision_at       timestamp without time zone,
    fee_usd           numeric(10,2),
    updated_at        timestamp without time zone NOT NULL
);
CREATE INDEX ON visa_sys.visa_application (updated_at);
CREATE INDEX ON visa_sys.applicant (updated_at);

-- -----------------------------------------------------------------------------
-- SRC-02 Passport system (mock)
-- -----------------------------------------------------------------------------
CREATE SCHEMA passport_sys;

CREATE TABLE passport_sys.citizen (
    citizen_id        bigint PRIMARY KEY,
    national_id       char(16) NOT NULL UNIQUE,       -- FICTIONAL 16-digit format
    surname           varchar(100) NOT NULL,
    given_names       varchar(150) NOT NULL,
    date_of_birth     date NOT NULL,
    sex               varchar(6) NOT NULL,            -- 'MALE' / 'FEMALE'
    residence_district varchar(50),
    updated_at        timestamptz NOT NULL
);

CREATE TABLE passport_sys.passport_application (
    app_ref           varchar(20) PRIMARY KEY,        -- e.g. PA-2024-0000123
    citizen_id        bigint NOT NULL REFERENCES passport_sys.citizen(citizen_id),
    passport_category varchar(3) NOT NULL,            -- ORD / SRV / DIP
    office_code       varchar(10) NOT NULL,
    submitted_on      timestamptz NOT NULL,
    status            varchar(15) NOT NULL,           -- RECEIVED, ENROLLED, PRINTED, ISSUED, REJECTED
    status_changed_on timestamptz NOT NULL,
    issued_on         timestamptz,
    passport_number   varchar(9),                     -- FICTIONAL, set when issued
    fee_rwf           integer,
    updated_at        timestamptz NOT NULL
);
CREATE INDEX ON passport_sys.passport_application (updated_at);
CREATE INDEX ON passport_sys.citizen (updated_at);

-- -----------------------------------------------------------------------------
-- SRC-03 Residence & work permit system (mock)
-- -----------------------------------------------------------------------------
CREATE SCHEMA permit_sys;

CREATE TABLE permit_sys.foreign_resident (
    resident_id       bigint PRIMARY KEY,
    family_name       varchar(100) NOT NULL,
    first_name        varchar(100) NOT NULL,
    birth_date        date NOT NULL,
    gender            varchar(1) NOT NULL,            -- M/F
    nationality_iso3  char(3) NOT NULL,
    passport_number   varchar(20) NOT NULL,
    employer_sector   varchar(50),
    last_modified     timestamptz NOT NULL
);

CREATE TABLE permit_sys.permit_application (
    permit_app_id     bigint PRIMARY KEY,
    resident_id       bigint NOT NULL REFERENCES permit_sys.foreign_resident(resident_id),
    permit_class      varchar(10) NOT NULL,
    submitted_ts      timestamptz NOT NULL,
    decision_code     char(1) NOT NULL,               -- P=pending, A=approved, R=rejected
    decision_ts       timestamptz,
    valid_from        date,
    valid_to          date,
    fee_amount        numeric(12,2),
    fee_currency      char(3),
    last_modified     timestamptz NOT NULL
);
CREATE INDEX ON permit_sys.permit_application (last_modified);
CREATE INDEX ON permit_sys.foreign_resident (last_modified);

-- -----------------------------------------------------------------------------
-- SRC-04 Border crossing system (mock)
-- -----------------------------------------------------------------------------
CREATE SCHEMA border_sys;

CREATE TABLE border_sys.crossing_event (
    event_id          uuid PRIMARY KEY,
    post_code         varchar(10) NOT NULL,
    direction         varchar(3) NOT NULL,            -- IN / OUT
    event_ts          timestamptz NOT NULL,           -- when the crossing happened
    doc_type          varchar(5) NOT NULL,            -- P (passport), ID (EAC ID), LP (laissez-passer), RTD
    doc_number        varchar(20) NOT NULL,
    doc_country       varchar(3) NOT NULL,
    nationality       varchar(3) NOT NULL,
    traveller_dob     date,
    traveller_sex     char(1),
    transport_mode    varchar(10) NOT NULL,           -- AIR / ROAD / FOOT / LAKE
    officer_id        varchar(10),                    -- not ingested (minimisation)
    created_at        timestamptz NOT NULL            -- when the record was written (late arrival when >> event_ts)
);
CREATE INDEX ON border_sys.crossing_event (created_at);

-- -----------------------------------------------------------------------------
-- SRC-05 Nationality / citizenship case system (mock)
-- -----------------------------------------------------------------------------
CREATE SCHEMA nationality_sys;

CREATE TABLE nationality_sys.citizenship_case (
    case_id           bigint PRIMARY KEY,
    applicant_ref     bigint,                         -- link to permit_sys.foreign_resident when applicable
    acquisition_route varchar(20) NOT NULL,           -- NATURALISATION, MARRIAGE, ADOPTION, STATELESSNESS, REACQUISITION
    submitted_date    date NOT NULL,
    outcome           varchar(10) NOT NULL,           -- PENDING / GRANTED / REFUSED
    outcome_date      date,
    updated_at        timestamptz NOT NULL
);
CREATE INDEX ON nationality_sys.citizenship_case (updated_at);

-- -----------------------------------------------------------------------------
-- TEST ONLY: ground truth produced by the generator so tests can measure
-- entity-resolution precision and recall. Never exists in a real deployment.
-- -----------------------------------------------------------------------------
CREATE SCHEMA synthetic_truth;
CREATE TABLE synthetic_truth.person_record (
    true_person_id    bigint NOT NULL,
    source_system     varchar(20) NOT NULL,
    source_person_id  text NOT NULL,
    PRIMARY KEY (source_system, source_person_id)
);
