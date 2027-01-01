-- =============================================================================
-- RIDWIP: GOVERNANCE CATALOGUE, IMMUTABLE AUDIT LOG, APPLICATION SECURITY TABLES
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Data sources and data sharing agreements (National Data Sharing Policy)
-- ---------------------------------------------------------------------------
CREATE TABLE gov.data_sharing_agreement (
    dsa_id          varchar(20) PRIMARY KEY,
    title           text NOT NULL,
    provider        text NOT NULL,
    consumer        text NOT NULL,
    purpose         text NOT NULL,
    legal_basis     text NOT NULL,
    status          varchar(12) NOT NULL CHECK (status IN ('draft','approved','expired','placeholder')),
    valid_from      date,
    valid_to        date
);

CREATE TABLE gov.data_source (
    source_id         varchar(10) PRIMARY KEY,
    source_name       text NOT NULL,
    source_system     varchar(30) NOT NULL,
    business_owner    text NOT NULL,
    data_owner        text NOT NULL,
    system_owner      text NOT NULL,
    source_type       varchar(30) NOT NULL,
    data_format       varchar(30) NOT NULL,
    database_type     text NOT NULL,
    sensitivity       varchar(20) NOT NULL,
    integration_method text NOT NULL,
    refresh_frequency varchar(30) NOT NULL,
    volume_estimate   text NOT NULL,
    dq_risks          text NOT NULL,
    access_requirements text NOT NULL,
    retention_requirement text NOT NULL,
    dsa_id            varchar(20) REFERENCES gov.data_sharing_agreement(dsa_id)
);

-- ---------------------------------------------------------------------------
-- Catalogue (DCAT-aligned: dataset ~ dcat:Dataset)
-- ---------------------------------------------------------------------------
CREATE TABLE gov.dataset (
    dataset_name    text PRIMARY KEY,            -- schema.table
    layer           varchar(12) NOT NULL,
    object_type     varchar(20) NOT NULL,
    description     text,
    business_owner  text,
    data_steward    text,
    classification  varchar(20) NOT NULL CHECK (classification IN
                    ('PUBLIC','INTERNAL','CONFIDENTIAL','RESTRICTED','HIGHLY_RESTRICTED')),
    retention_code  varchar(20),
    row_estimate    bigint,
    last_synced_at  timestamptz
);

CREATE TABLE gov.column_catalog (
    dataset_name    text NOT NULL REFERENCES gov.dataset(dataset_name) ON DELETE CASCADE,
    column_name     text NOT NULL,
    ordinal         int  NOT NULL,
    data_type       text NOT NULL,
    is_nullable     boolean NOT NULL,
    description     text,
    classification  varchar(20) NOT NULL,
    PRIMARY KEY (dataset_name, column_name)
);

-- Registry of sensitive columns. It drives the classification and the "no PII in Gold" test.
CREATE TABLE gov.pii_column (
    pattern         text PRIMARY KEY,           -- column-name regex
    category        varchar(30) NOT NULL,       -- direct_identifier, quasi_identifier, token, sensitive
    classification  varchar(20) NOT NULL,
    allowed_layers  text[] NOT NULL,
    note            text
);
INSERT INTO gov.pii_column VALUES
 ('(full_name|surname|given_names|family_name|first_name)', 'direct_identifier','HIGHLY_RESTRICTED','{source,bronze}','Names never leave Bronze'),
 ('(passport_no|passport_number|doc_number|national_id)',  'direct_identifier','HIGHLY_RESTRICTED','{source,bronze}','Tokenised in Silver'),
 ('(email|phone)',                                           'direct_identifier','HIGHLY_RESTRICTED','{source,bronze}','Not used downstream'),
 ('(date_of_birth|birth_date|traveller_dob)',               'quasi_identifier', 'RESTRICTED','{source,bronze,silver}','Generalised to birth_year in Gold'),
 ('(_token)$',                                               'token',            'RESTRICTED','{silver}','Keyed HMAC pseudonyms'),
 ('^(person_sk|person_pid)$',                                'token',            'CONFIDENTIAL','{gold}','Pseudonymous key; hidden from viewer roles'),
 ('(biometric|fingerprint|face_template|iris)',              'sensitive',        'HIGHLY_RESTRICTED','{}','Out of scope: never in the warehouse');

CREATE TABLE gov.retention_policy (
    retention_code  varchar(20) PRIMARY KEY,
    description     text NOT NULL,
    retain_days     integer,                    -- NULL = indefinite (aggregates)
    action          varchar(10) NOT NULL CHECK (action IN ('delete','archive','retain')),
    legal_reference text NOT NULL
);
INSERT INTO gov.retention_policy VALUES
 ('RAW-90D',   'Bronze raw payloads',                 90,  'delete', 'PLACEHOLDER: the legal retention period is UNKNOWN (Q-LEG-03)'),
 ('SILVER-7Y', 'Silver cleansed records',             2555,'archive','PLACEHOLDER: to be set by the DPO and Records Management'),
 ('GOLD-10Y',  'Gold pseudonymised facts',            3650,'archive','PLACEHOLDER'),
 ('AGG-INDEF', 'Aggregated marts (no personal data)', NULL,'retain', 'Aggregates without personal data'),
 ('AUDIT-7Y',  'Audit events',                        2555,'archive','PLACEHOLDER: align with the security policy'),
 ('OPS-2Y',    'Operational logs',                    730, 'delete', 'PLACEHOLDER'),
 ('REF-INDEF', 'Reference data and metric definitions', NULL,'retain', 'Versioned reference data; superseded rows kept for history');

CREATE TABLE gov.glossary_term (
    term        varchar(80) PRIMARY KEY,
    definition  text NOT NULL,
    steward     text NOT NULL,
    related_metric varchar(40),
    status      varchar(12) NOT NULL DEFAULT 'proposed'
);
INSERT INTO gov.glossary_term VALUES
 ('Application','A request by a person for a DGIE service (visa, passport, permit, citizenship), identified by the source system''s application reference.','Operations','applications_received','proposed'),
 ('Decision','The final approve/reject outcome of an application. Issuance after approval counts as approved.','Operations','applications_decided','proposed'),
 ('Pending application','An application without a final decision at the time of the latest warehouse load.','Operations','applications_pending','proposed'),
 ('Processing time','Elapsed calendar days from submission to decision.','Operations','avg_processing_days','proposed'),
 ('Border movement','One validated crossing (entry or exit) of one traveller at a border post. Double scans within 5 minutes are counted once.','Border Management','movements','proposed'),
 ('Late-arriving record','A movement recorded in the source more than 24 hours after it occurred.','Border Management','late_arrivals','proposed'),
 ('Nationality group','Rwandan, EAC partner state, Other Africa, Rest of world, or Special (ICAO codes).','Data Governance',NULL,'proposed'),
 ('Pseudonymous person key','Warehouse identifier for a resolved person that cannot be linked to an identity without the DPO-controlled vault.','DPO',NULL,'proposed'),
 ('Small-cell suppression','Counts below 10 are hidden on general dashboards to reduce re-identification risk.','DPO',NULL,'proposed'),
 ('Revenue','Payments collected for services, net of reversals, converted at illustrative monthly FX rates.','Finance','revenue_usd','proposed');

CREATE TABLE gov.lineage_edge (
    from_dataset   text NOT NULL,
    to_dataset     text NOT NULL,
    transform_job  text NOT NULL,
    PRIMARY KEY (from_dataset, to_dataset)
);

CREATE TABLE gov.access_request (
    request_id     bigserial PRIMARY KEY,
    requested_by   text NOT NULL,
    dataset_name   text NOT NULL,
    purpose        text NOT NULL,
    requested_role varchar(40) NOT NULL,
    status         varchar(12) NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','approved','rejected','revoked')),
    decided_by     text,
    decided_at     timestamptz,
    expires_at     date,
    created_at     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE gov.data_subject_request (
    dsr_id         bigserial PRIMARY KEY,
    request_type   varchar(20) NOT NULL CHECK (request_type IN ('access','rectification','erasure','objection','restriction')),
    received_at    timestamptz NOT NULL DEFAULT now(),
    due_at         timestamptz NOT NULL,
    status         varchar(12) NOT NULL DEFAULT 'open',
    handled_by     text,
    -- The DPO records only the pseudonymous key found through the vault, never the identity.
    person_pid     varchar(24),
    outcome_note   text
);

-- ---------------------------------------------------------------------------
-- Catalogue synchronisation from the system catalogue (technical metadata)
-- ---------------------------------------------------------------------------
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
  WHERE n.nspname IN ('bronze','silver','ref','gold','mart_ops','mart_border','mart_revenue','mart_strategic','semantic','ops','audit')
    AND c.relkind IN ('r','p','v','m') AND NOT c.relispartition
  ON CONFLICT (dataset_name) DO UPDATE
    SET description = coalesce(EXCLUDED.description, gov.dataset.description),
        object_type = EXCLUDED.object_type, row_estimate = EXCLUDED.row_estimate, last_synced_at = now();

  -- Partitioned parents report reltuples = -1; sum the partitions.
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

-- ---------------------------------------------------------------------------
-- IMMUTABLE, HASH-CHAINED AUDIT LOG
-- Each row stores sha256(previous hash | canonical row content). Any update,
-- deletion or reordering breaks the chain, which audit.verify_chain() detects.
-- UPDATE, DELETE and TRUNCATE are blocked by triggers and by privileges.
-- ---------------------------------------------------------------------------
CREATE SEQUENCE audit.event_seq;

CREATE TABLE audit.event (
    event_id     bigint PRIMARY KEY,
    occurred_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
    actor        text NOT NULL,
    actor_role   text,
    action       text NOT NULL,
    object_ref   text,
    outcome      varchar(10) NOT NULL DEFAULT 'success',
    detail       jsonb NOT NULL DEFAULT '{}'::jsonb,
    client_addr  text,
    prev_hash    char(64) NOT NULL,
    row_hash     char(64) NOT NULL
);
CREATE INDEX ON audit.event (occurred_at);
CREATE INDEX ON audit.event (actor, occurred_at);

CREATE OR REPLACE FUNCTION audit.compute_hash(e audit.event) RETURNS char(64)
LANGUAGE sql IMMUTABLE AS $$
  SELECT encode(sha256(convert_to(concat_ws('|',
           e.event_id, (extract(epoch FROM e.occurred_at) * 1000000)::bigint, e.actor, e.actor_role,
           e.action, e.object_ref, e.outcome, e.detail::text, e.client_addr, e.prev_hash), 'UTF8')), 'hex')
$$;

CREATE OR REPLACE FUNCTION audit.chain_before_insert() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE prev char(64);
BEGIN
  -- Serialise writers so that id order equals chain order.
  PERFORM pg_advisory_xact_lock(hashtext('ridwip.audit.chain'));
  NEW.event_id := nextval('audit.event_seq');
  SELECT row_hash INTO prev FROM audit.event ORDER BY event_id DESC LIMIT 1;
  NEW.prev_hash := coalesce(prev, repeat('0', 64));
  NEW.row_hash  := audit.compute_hash(NEW);
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION audit.block_mutation() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'audit.event is append-only (% blocked)', TG_OP;
END $$;

CREATE TRIGGER audit_chain BEFORE INSERT ON audit.event
  FOR EACH ROW EXECUTE FUNCTION audit.chain_before_insert();
CREATE TRIGGER audit_immutable BEFORE UPDATE OR DELETE ON audit.event
  FOR EACH ROW EXECUTE FUNCTION audit.block_mutation();
CREATE TRIGGER audit_no_truncate BEFORE TRUNCATE ON audit.event
  FOR EACH STATEMENT EXECUTE FUNCTION audit.block_mutation();

CREATE OR REPLACE FUNCTION audit.log_event(p_actor text, p_role text, p_action text, p_object text,
                                           p_outcome text DEFAULT 'success', p_detail jsonb DEFAULT '{}'::jsonb,
                                           p_client text DEFAULT NULL)
RETURNS bigint LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  INSERT INTO audit.event (event_id, actor, actor_role, action, object_ref, outcome, detail, client_addr, prev_hash, row_hash)
  VALUES (0, p_actor, p_role, p_action, p_object, p_outcome, coalesce(p_detail, '{}'::jsonb), p_client, '', '')
  RETURNING event_id
$$;

CREATE OR REPLACE FUNCTION audit.verify_chain()
RETURNS TABLE (is_valid boolean, events_checked bigint, first_broken_event bigint)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE r audit.event; expected_prev char(64) := repeat('0', 64); n bigint := 0;
BEGIN
  FOR r IN SELECT * FROM audit.event ORDER BY event_id LOOP
    n := n + 1;
    IF r.prev_hash <> expected_prev OR r.row_hash <> audit.compute_hash(r) THEN
      RETURN QUERY SELECT false, n, r.event_id; RETURN;
    END IF;
    expected_prev := r.row_hash;
  END LOOP;
  RETURN QUERY SELECT true, n, NULL::bigint;
END $$;

-- ---------------------------------------------------------------------------
-- Application identity and access (RBAC + organisational scope for ABAC)
-- ---------------------------------------------------------------------------
CREATE TABLE app.role (
    role_code    varchar(40) PRIMARY KEY,
    role_name    text NOT NULL,
    description  text NOT NULL,
    db_role      name NOT NULL           -- database role assumed per request (SET LOCAL ROLE)
);

CREATE TABLE app.role_permission (
    role_code    varchar(40) NOT NULL REFERENCES app.role(role_code),
    permission   varchar(40) NOT NULL,
    PRIMARY KEY (role_code, permission)
);

CREATE TABLE app.user_account (
    user_id         bigserial PRIMARY KEY,
    username        varchar(60) NOT NULL UNIQUE,
    display_name    text NOT NULL,
    password_hash   text NOT NULL,          -- pbkdf2_sha256$iterations$salt$hash
    mfa_secret      text,                   -- base32 TOTP secret (encrypt with KMS in production)
    mfa_enabled     boolean NOT NULL DEFAULT true,
    org_scope       text[] NOT NULL DEFAULT '{}',   -- org codes, or {ALL}
    is_active       boolean NOT NULL DEFAULT true,
    failed_attempts smallint NOT NULL DEFAULT 0,
    locked_until    timestamptz,
    created_at      timestamptz NOT NULL DEFAULT now(),
    last_login_at   timestamptz,
    access_review_due date NOT NULL DEFAULT (current_date + 90)
);

CREATE TABLE app.user_role (
    user_id    bigint NOT NULL REFERENCES app.user_account(user_id) ON DELETE CASCADE,
    role_code  varchar(40) NOT NULL REFERENCES app.role(role_code),
    granted_by text NOT NULL,
    granted_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, role_code)
);

CREATE TABLE app.query_history (
    query_id     bigserial PRIMARY KEY,
    username     varchar(60) NOT NULL,
    sql_text     text NOT NULL,
    mode         varchar(10) NOT NULL CHECK (mode IN ('execute','explain','analyze')),
    status       varchar(10) NOT NULL CHECK (status IN ('ok','blocked','error','timeout')),
    duration_ms  integer,
    row_count    integer,
    message      text,
    executed_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ON app.query_history (username, executed_at DESC);

INSERT INTO app.role VALUES
 ('PLATFORM_ADMIN','Platform Administrator','Manages users, roles and platform configuration. No raw personal data.','ridwip_analyst'),
 ('DW_ADMIN','Data Warehouse Administrator','Operates pipelines, partitions and performance.','ridwip_analyst'),
 ('DATA_ENGINEER','Data Engineer','Builds and runs pipelines; investigates data quality.','ridwip_analyst'),
 ('DATA_ANALYST','Data Analyst','Analyses Gold and marts; uses the query explorer.','ridwip_analyst'),
 ('BI_DEVELOPER','BI Developer','Builds dashboards on marts and the semantic layer.','ridwip_analyst'),
 ('MANAGEMENT_VIEWER','Management Viewer','Views aggregated dashboards only.','ridwip_viewer'),
 ('GOVERNANCE_OFFICER','Data Governance Officer','Owns the catalogue, glossary, DQ and access approvals.','ridwip_steward'),
 ('SECURITY_AUDITOR','Security Auditor','Reviews audit trails and access; no business data.','ridwip_auditor');

INSERT INTO app.role_permission VALUES
 ('PLATFORM_ADMIN','dashboard:view'),('PLATFORM_ADMIN','users:manage'),('PLATFORM_ADMIN','system:health'),('PLATFORM_ADMIN','catalog:view'),('PLATFORM_ADMIN','pipelines:view'),
 ('DW_ADMIN','dashboard:view'),('DW_ADMIN','pipelines:view'),('DW_ADMIN','pipelines:run'),('DW_ADMIN','dq:view'),('DW_ADMIN','catalog:view'),('DW_ADMIN','query:execute'),('DW_ADMIN','system:health'),('DW_ADMIN','sources:view'),
 ('DATA_ENGINEER','dashboard:view'),('DATA_ENGINEER','pipelines:view'),('DATA_ENGINEER','pipelines:run'),('DATA_ENGINEER','dq:view'),('DATA_ENGINEER','catalog:view'),('DATA_ENGINEER','query:execute'),('DATA_ENGINEER','sources:view'),
 ('DATA_ANALYST','dashboard:view'),('DATA_ANALYST','catalog:view'),('DATA_ANALYST','query:execute'),('DATA_ANALYST','export:csv'),('DATA_ANALYST','dq:view'),
 ('BI_DEVELOPER','dashboard:view'),('BI_DEVELOPER','catalog:view'),('BI_DEVELOPER','query:execute'),('BI_DEVELOPER','export:csv'),
 ('MANAGEMENT_VIEWER','dashboard:view'),('MANAGEMENT_VIEWER','export:csv'),
 ('GOVERNANCE_OFFICER','dashboard:view'),('GOVERNANCE_OFFICER','catalog:view'),('GOVERNANCE_OFFICER','catalog:edit'),('GOVERNANCE_OFFICER','dq:view'),('GOVERNANCE_OFFICER','sources:view'),('GOVERNANCE_OFFICER','pipelines:view'),
 ('SECURITY_AUDITOR','audit:view'),('SECURITY_AUDITOR','users:view'),('SECURITY_AUDITOR','system:health');
