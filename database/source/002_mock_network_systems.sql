-- =============================================================================
-- RIDWIP: MOCK SOURCE SYSTEMS FOR THE NATIONAL AND OVERSEAS SERVICE NETWORK
-- (database: ridwip_source). FICTIONAL schemas, synthetic data only.
-- -----------------------------------------------------------------------------
-- SRC-08 consular_sys  Case management used by Rwanda's missions abroad for diaspora
--                      services: e-passport biometric enrolment and collection (the public
--                      flow is: apply on Irembo -> DGIE notifies -> biometrics at the
--                      mission), emergency travel documents and diaspora national-ID
--                      enrolment; plus the diplomatic-pouch tracking of printed passports
--                      sent from Kigali to the mission.
-- SRC-09 queue_sys     Visitor / queue management at every DGIE service point (HQ,
--                      regional and district offices, the RDB desk, border posts, missions).
-- Deliberate defects (handled by the pipeline): timestamps in the MISSION'S LOCAL TIME
-- without a zone (consular_sys), fees in 40+ local currencies, unknown office codes,
-- tickets closed before they were called, dispatch milestones out of order.
-- =============================================================================

DROP SCHEMA IF EXISTS consular_sys, queue_sys CASCADE;

CREATE SCHEMA consular_sys;

CREATE TABLE consular_sys.mission_request (
    request_id        bigint PRIMARY KEY,
    mission_code      varchar(10) NOT NULL,
    request_type      varchar(24) NOT NULL,       -- PASSPORT_BIOMETRICS, PASSPORT_COLLECTION, ETD, NID_ENROLMENT
    applicant_nid     char(16),                   -- FICTIONAL national ID (citizens); never ingested
    applicant_nationality varchar(3) NOT NULL,    -- 'RW' or 'RWA' (mixed conventions)
    irembo_ref        varchar(20),                -- link to passport_sys.passport_application.app_ref
    requested_at      timestamp without time zone NOT NULL,   -- MISSION LOCAL time
    appointment_at    timestamp without time zone,
    completed_at      timestamp without time zone,
    status            varchar(12) NOT NULL,       -- BOOKED, ATTENDED, COMPLETED, NO_SHOW, CANCELLED
    fee_local         numeric(14,2),
    fee_currency      char(3),
    updated_at        timestamp without time zone NOT NULL
);
CREATE INDEX ON consular_sys.mission_request (updated_at);

CREATE TABLE consular_sys.document_dispatch (
    dispatch_id       bigint PRIMARY KEY,
    app_ref           varchar(20) NOT NULL,       -- passport application whose booklet is shipped
    mission_code      varchar(10) NOT NULL,
    pouch_ref         varchar(20) NOT NULL,       -- diplomatic bag reference
    printed_at        timestamptz NOT NULL,       -- personalised in Kigali
    dispatched_at     timestamptz,
    received_at       timestamptz,                -- received at the mission
    collected_at      timestamptz,                -- handed to the applicant
    status            varchar(12) NOT NULL,       -- PRINTED, IN_TRANSIT, AT_MISSION, COLLECTED, RETURNED
    updated_at        timestamptz NOT NULL
);
CREATE INDEX ON consular_sys.document_dispatch (updated_at);

CREATE SCHEMA queue_sys;

CREATE TABLE queue_sys.service_ticket (
    ticket_id         bigint PRIMARY KEY,
    office_code       varchar(10) NOT NULL,
    service_code      varchar(20) NOT NULL,
    issued_at         timestamptz NOT NULL,
    called_at         timestamptz,
    closed_at         timestamptz,
    outcome           varchar(12) NOT NULL,       -- SERVED, NO_SHOW, REDIRECTED, OPEN
    counter_no        smallint,
    updated_at        timestamptz NOT NULL
);
CREATE INDEX ON queue_sys.service_ticket (updated_at);
