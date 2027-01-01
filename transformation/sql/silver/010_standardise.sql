-- =============================================================================
-- SILVER 010: VALIDATE, CLEAN, STANDARDISE (all entities except border, see 020)
-- -----------------------------------------------------------------------------
-- Runs as ridwip_etl inside ONE transaction (atomic task). Session settings
-- provided by the orchestrator: ridwip.run_id, ridwip.pepper, TimeZone = UTC.
-- Per entity:
--   1. take Bronze versions newer than the layer watermark, latest per source_pk
--   2. cast, map codes, normalise time zones (local -> UTC) and tokenise identifiers
--   3. evaluate BLOCKING rules -> silver.quarantine (with reasons)
--   4. upsert valid rows (only if not older than the current Silver version)
--   5. mark earlier quarantine entries resolved when a corrected version arrives
--   6. advance the watermark
-- Non-blocking quality issues (for example a missing DOB) are loaded and then
-- measured by the DQ rules in ops.dq_rule.
-- =============================================================================

-- ---------------------------------------------------------------- visa_applicant
CREATE TEMP TABLE _va_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.visa_applicant WHERE bronze_id > ops.get_wm('silver:visa_applicant')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _va ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN nationality_iso3 IS NULL THEN 'invalid_nationality' END,
         CASE WHEN birth_date > current_date THEN 'future_birth_date' END,
         CASE WHEN doc_token IS NULL THEN 'missing_document_number' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk,
         (p->>'applicant_id')::bigint                                         AS applicant_id,
         silver.tok(silver.name_key(p->>'full_name'))                         AS name_token,
         silver.doc_tok(silver.country(p->>'nationality_code'), p->>'passport_no') AS doc_token,
         (p->>'date_of_birth')::date                                          AS birth_date,
         silver.code('visa_sys','sex', p->>'sex')::char(1)                    AS sex,
         silver.country(p->>'nationality_code')                               AS nationality_iso3,
         ((p->>'updated_at')::timestamp AT TIME ZONE 'Africa/Kigali')         AS source_updated_at
  FROM _va_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'visa_applicant', source_pk, bronze_id, reasons
FROM _va WHERE cardinality(reasons) > 0;

INSERT INTO silver.visa_applicant AS t (applicant_id, name_token, doc_token, birth_date, sex, nationality_iso3,
                                        source_updated_at, bronze_id, etl_run_id)
SELECT applicant_id, name_token, doc_token, birth_date, sex, nationality_iso3, source_updated_at, bronze_id,
       current_setting('ridwip.run_id')::bigint
FROM _va WHERE cardinality(reasons) = 0
ON CONFLICT (applicant_id) DO UPDATE SET
  name_token = EXCLUDED.name_token, doc_token = EXCLUDED.doc_token, birth_date = EXCLUDED.birth_date,
  sex = EXCLUDED.sex, nationality_iso3 = EXCLUDED.nationality_iso3, source_updated_at = EXCLUDED.source_updated_at,
  bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

UPDATE silver.quarantine q SET resolved = true, resolved_run_id = current_setting('ridwip.run_id')::bigint
FROM _va s WHERE q.entity = 'visa_applicant' AND q.source_pk = s.source_pk AND NOT q.resolved AND cardinality(s.reasons) = 0;

SELECT ops.set_wm('silver:visa_applicant', (SELECT max(bronze_id) FROM _va_src)) WHERE EXISTS (SELECT 1 FROM _va_src);

-- ---------------------------------------------------------------- visa_application
CREATE TEMP TABLE _vp_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.visa_application WHERE bronze_id > ops.get_wm('silver:visa_application')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _vp ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN category_code IS NULL THEN 'unknown_visa_type' END,
         CASE WHEN status_code IS NULL THEN 'unknown_status' END,
         CASE WHEN channel_code NOT IN ('ONLINE','ARRIVAL') THEN 'unknown_channel' END,
         CASE WHEN decision_at < submitted_at THEN 'decision_before_submission' END,
         CASE WHEN fee_amount < 0 THEN 'negative_fee' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk,
         (p->>'app_id')::bigint                                        AS app_id,
         (p->>'applicant_id')::bigint                                  AS applicant_id,
         silver.code('visa_sys','visa_type', p->>'visa_type_code')     AS category_code,
         upper(trim(p->>'channel'))                                    AS channel_code,
         nullif(upper(trim(p->>'port_of_entry')), '')                  AS port_code,
         ((p->>'submitted_at')::timestamp AT TIME ZONE 'Africa/Kigali') AS submitted_at,
         ((p->>'decision_at')::timestamp AT TIME ZONE 'Africa/Kigali')  AS decision_at,
         silver.code('visa_sys','status', p->>'status')                AS status_code,
         (p->>'fee_usd')::numeric(12,2)                                AS fee_amount,
         ((p->>'updated_at')::timestamp AT TIME ZONE 'Africa/Kigali')   AS source_updated_at
  FROM _vp_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'visa_application', source_pk, bronze_id, reasons
FROM _vp WHERE cardinality(reasons) > 0;

INSERT INTO silver.visa_application AS t (app_id, applicant_id, category_code, channel_code, port_code, submitted_at,
       decision_at, status_code, fee_amount, fee_currency, source_updated_at, bronze_id, etl_run_id)
SELECT app_id, applicant_id, category_code, channel_code, port_code, submitted_at, decision_at, status_code,
       fee_amount, 'USD', source_updated_at, bronze_id, current_setting('ridwip.run_id')::bigint
FROM _vp WHERE cardinality(reasons) = 0
ON CONFLICT (app_id) DO UPDATE SET
  applicant_id = EXCLUDED.applicant_id, category_code = EXCLUDED.category_code, channel_code = EXCLUDED.channel_code,
  port_code = EXCLUDED.port_code, submitted_at = EXCLUDED.submitted_at, decision_at = EXCLUDED.decision_at,
  status_code = EXCLUDED.status_code, fee_amount = EXCLUDED.fee_amount, source_updated_at = EXCLUDED.source_updated_at,
  bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

UPDATE silver.quarantine q SET resolved = true, resolved_run_id = current_setting('ridwip.run_id')::bigint
FROM _vp s WHERE q.entity = 'visa_application' AND q.source_pk = s.source_pk AND NOT q.resolved AND cardinality(s.reasons) = 0;

SELECT ops.set_wm('silver:visa_application', (SELECT max(bronze_id) FROM _vp_src)) WHERE EXISTS (SELECT 1 FROM _vp_src);

-- ---------------------------------------------------------------- passport_citizen
CREATE TEMP TABLE _pc_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.passport_citizen WHERE bronze_id > ops.get_wm('silver:passport_citizen')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _pc ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN nid_token IS NULL THEN 'missing_national_id' END,
         CASE WHEN birth_date > current_date THEN 'future_birth_date' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk,
         (p->>'citizen_id')::bigint                                              AS citizen_id,
         silver.tok('NID:' || silver.norm_id(p->>'national_id'))                 AS nid_token,
         silver.tok(silver.name_key((p->>'given_names') || ' ' || (p->>'surname'))) AS name_token,
         (p->>'date_of_birth')::date                                             AS birth_date,
         silver.code('passport_sys','sex', p->>'sex')::char(1)                   AS sex,
         (SELECT g.district_code FROM ref.geography g WHERE upper(g.district_name) = upper(trim(p->>'residence_district'))) AS district_code,
         (p->>'updated_at')::timestamptz                                         AS source_updated_at
  FROM _pc_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'passport_citizen', source_pk, bronze_id, reasons
FROM _pc WHERE cardinality(reasons) > 0;

INSERT INTO silver.passport_citizen AS t (citizen_id, nid_token, name_token, birth_date, sex, district_code,
       source_updated_at, bronze_id, etl_run_id)
SELECT citizen_id, nid_token, name_token, birth_date, sex, district_code, source_updated_at, bronze_id,
       current_setting('ridwip.run_id')::bigint
FROM _pc WHERE cardinality(reasons) = 0
ON CONFLICT (citizen_id) DO UPDATE SET
  nid_token = EXCLUDED.nid_token, name_token = EXCLUDED.name_token, birth_date = EXCLUDED.birth_date,
  sex = EXCLUDED.sex, district_code = EXCLUDED.district_code, source_updated_at = EXCLUDED.source_updated_at,
  bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

SELECT ops.set_wm('silver:passport_citizen', (SELECT max(bronze_id) FROM _pc_src)) WHERE EXISTS (SELECT 1 FROM _pc_src);

-- ---------------------------------------------------------------- passport_application
CREATE TEMP TABLE _pa_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.passport_application WHERE bronze_id > ops.get_wm('silver:passport_application')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _pa ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN category_code IS NULL THEN 'unknown_passport_category' END,
         CASE WHEN status_code IS NULL THEN 'unknown_status' END,
         CASE WHEN decision_at < submitted_at THEN 'decision_before_submission' END,
         CASE WHEN status_code = 'ISSUED' AND passport_token IS NULL THEN 'issued_without_number' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk, p->>'app_ref' AS app_ref,
         (p->>'citizen_id')::bigint                                          AS citizen_id,
         silver.code('passport_sys','passport_category', p->>'passport_category') AS category_code,
         upper(p->>'office_code')                                            AS office_code,
         (p->>'submitted_on')::timestamptz                                   AS submitted_at,
         silver.code('passport_sys','status', p->>'status')                  AS status_code,
         CASE WHEN p->>'status' IN ('PRINTED','REJECTED') THEN (p->>'status_changed_on')::timestamptz
              WHEN p->>'status' = 'ISSUED' THEN coalesce((p->>'issued_on')::timestamptz, (p->>'status_changed_on')::timestamptz)
         END                                                                 AS decision_at,
         (p->>'issued_on')::timestamptz                                      AS issued_at,
         silver.doc_tok('RWA', p->>'passport_number')                        AS passport_token,
         (p->>'fee_rwf')::numeric(12,2)                                      AS fee_amount,
         (p->>'updated_at')::timestamptz                                     AS source_updated_at
  FROM _pa_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'passport_application', source_pk, bronze_id, reasons
FROM _pa WHERE cardinality(reasons) > 0;

INSERT INTO silver.passport_application AS t (app_ref, citizen_id, category_code, office_code, submitted_at, status_code,
       decision_at, issued_at, passport_token, fee_amount, fee_currency, source_updated_at, bronze_id, etl_run_id)
SELECT app_ref, citizen_id, category_code, office_code, submitted_at, status_code, decision_at, issued_at,
       passport_token, fee_amount, 'RWF', source_updated_at, bronze_id, current_setting('ridwip.run_id')::bigint
FROM _pa WHERE cardinality(reasons) = 0
ON CONFLICT (app_ref) DO UPDATE SET
  citizen_id = EXCLUDED.citizen_id, category_code = EXCLUDED.category_code, office_code = EXCLUDED.office_code,
  submitted_at = EXCLUDED.submitted_at, status_code = EXCLUDED.status_code, decision_at = EXCLUDED.decision_at,
  issued_at = EXCLUDED.issued_at, passport_token = EXCLUDED.passport_token, fee_amount = EXCLUDED.fee_amount,
  source_updated_at = EXCLUDED.source_updated_at, bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

SELECT ops.set_wm('silver:passport_application', (SELECT max(bronze_id) FROM _pa_src)) WHERE EXISTS (SELECT 1 FROM _pa_src);

-- ---------------------------------------------------------------- permit_resident
CREATE TEMP TABLE _pr_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.permit_resident WHERE bronze_id > ops.get_wm('silver:permit_resident')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _pr ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN nationality_iso3 IS NULL THEN 'invalid_nationality' END,
         CASE WHEN doc_token IS NULL THEN 'missing_document_number' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk,
         (p->>'resident_id')::bigint                                               AS resident_id,
         silver.tok(silver.name_key((p->>'first_name') || ' ' || (p->>'family_name'))) AS name_token,
         silver.doc_tok(silver.country(p->>'nationality_iso3'), p->>'passport_number') AS doc_token,
         (p->>'birth_date')::date                                                  AS birth_date,
         silver.code('permit_sys','sex', p->>'gender')::char(1)                    AS sex,
         silver.country(p->>'nationality_iso3')                                    AS nationality_iso3,
         p->>'employer_sector'                                                     AS employer_sector,
         (p->>'last_modified')::timestamptz                                        AS source_updated_at
  FROM _pr_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'permit_resident', source_pk, bronze_id, reasons
FROM _pr WHERE cardinality(reasons) > 0;

INSERT INTO silver.permit_resident AS t (resident_id, name_token, doc_token, birth_date, sex, nationality_iso3,
       employer_sector, source_updated_at, bronze_id, etl_run_id)
SELECT resident_id, name_token, doc_token, birth_date, sex, nationality_iso3, employer_sector, source_updated_at,
       bronze_id, current_setting('ridwip.run_id')::bigint
FROM _pr WHERE cardinality(reasons) = 0
ON CONFLICT (resident_id) DO UPDATE SET
  name_token = EXCLUDED.name_token, doc_token = EXCLUDED.doc_token, birth_date = EXCLUDED.birth_date,
  sex = EXCLUDED.sex, nationality_iso3 = EXCLUDED.nationality_iso3, employer_sector = EXCLUDED.employer_sector,
  source_updated_at = EXCLUDED.source_updated_at, bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

SELECT ops.set_wm('silver:permit_resident', (SELECT max(bronze_id) FROM _pr_src)) WHERE EXISTS (SELECT 1 FROM _pr_src);

-- ---------------------------------------------------------------- permit_application
CREATE TEMP TABLE _pp_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.permit_application WHERE bronze_id > ops.get_wm('silver:permit_application')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _pp ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN category_code IS NULL THEN 'unknown_permit_class' END,
         CASE WHEN status_code IS NULL THEN 'unknown_status' END,
         CASE WHEN decision_at < submitted_at THEN 'decision_before_submission' END], NULL) AS reasons
FROM (
  SELECT x.*, (SELECT sc.service_code FROM ref.service_category sc WHERE sc.category_code = x.category_code LIMIT 1) AS service_code
  FROM (
    SELECT bronze_id, source_pk,
           (p->>'permit_app_id')::bigint                                AS permit_app_id,
           (p->>'resident_id')::bigint                                  AS resident_id,
           silver.code('permit_sys','permit_class', p->>'permit_class') AS category_code,
           (p->>'submitted_ts')::timestamptz                            AS submitted_at,
           silver.code('permit_sys','status', p->>'decision_code')      AS status_code,
           (p->>'decision_ts')::timestamptz                             AS decision_at,
           (p->>'valid_from')::date                                     AS valid_from,
           (p->>'valid_to')::date                                       AS valid_to,
           (p->>'fee_amount')::numeric(12,2)                            AS fee_amount,
           upper(p->>'fee_currency')                                    AS fee_currency,
           (p->>'last_modified')::timestamptz                           AS source_updated_at
    FROM _pp_src) x) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'permit_application', source_pk, bronze_id, reasons
FROM _pp WHERE cardinality(reasons) > 0;

INSERT INTO silver.permit_application AS t (permit_app_id, resident_id, category_code, service_code, submitted_at,
       status_code, decision_at, valid_from, valid_to, fee_amount, fee_currency, source_updated_at, bronze_id, etl_run_id)
SELECT permit_app_id, resident_id, category_code, service_code, submitted_at, status_code, decision_at, valid_from,
       valid_to, fee_amount, fee_currency, source_updated_at, bronze_id, current_setting('ridwip.run_id')::bigint
FROM _pp WHERE cardinality(reasons) = 0
ON CONFLICT (permit_app_id) DO UPDATE SET
  resident_id = EXCLUDED.resident_id, category_code = EXCLUDED.category_code, service_code = EXCLUDED.service_code,
  submitted_at = EXCLUDED.submitted_at, status_code = EXCLUDED.status_code, decision_at = EXCLUDED.decision_at,
  valid_from = EXCLUDED.valid_from, valid_to = EXCLUDED.valid_to, fee_amount = EXCLUDED.fee_amount,
  fee_currency = EXCLUDED.fee_currency, source_updated_at = EXCLUDED.source_updated_at,
  bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

SELECT ops.set_wm('silver:permit_application', (SELECT max(bronze_id) FROM _pp_src)) WHERE EXISTS (SELECT 1 FROM _pp_src);

-- ---------------------------------------------------------------- citizenship_case
CREATE TEMP TABLE _cc_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.citizenship_case WHERE bronze_id > ops.get_wm('silver:citizenship_case')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _cc ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN category_code IS NULL THEN 'unknown_route' END,
         CASE WHEN status_code IS NULL THEN 'unknown_status' END,
         CASE WHEN outcome_date < submitted_date THEN 'decision_before_submission' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk,
         (p->>'case_id')::bigint                                    AS case_id,
         (p->>'applicant_ref')::bigint                              AS applicant_ref,
         silver.code('nationality_sys','route', p->>'acquisition_route') AS category_code,
         (p->>'submitted_date')::date                               AS submitted_date,
         silver.code('nationality_sys','status', p->>'outcome')     AS status_code,
         (p->>'outcome_date')::date                                 AS outcome_date,
         (p->>'updated_at')::timestamptz                            AS source_updated_at
  FROM _cc_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'citizenship_case', source_pk, bronze_id, reasons
FROM _cc WHERE cardinality(reasons) > 0;

INSERT INTO silver.citizenship_case AS t (case_id, applicant_ref, category_code, submitted_date, status_code,
       outcome_date, source_updated_at, bronze_id, etl_run_id)
SELECT case_id, applicant_ref, category_code, submitted_date, status_code, outcome_date, source_updated_at,
       bronze_id, current_setting('ridwip.run_id')::bigint
FROM _cc WHERE cardinality(reasons) = 0
ON CONFLICT (case_id) DO UPDATE SET
  applicant_ref = EXCLUDED.applicant_ref, category_code = EXCLUDED.category_code,
  submitted_date = EXCLUDED.submitted_date, status_code = EXCLUDED.status_code, outcome_date = EXCLUDED.outcome_date,
  source_updated_at = EXCLUDED.source_updated_at, bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

SELECT ops.set_wm('silver:citizenship_case', (SELECT max(bronze_id) FROM _cc_src)) WHERE EXISTS (SELECT 1 FROM _cc_src);

-- ---------------------------------------------------------------- payment_txn
CREATE TEMP TABLE _py_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.payment_txn WHERE bronze_id > ops.get_wm('silver:payment_txn')
ORDER BY source_pk, bronze_id DESC;

CREATE TEMP TABLE _py ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN service_code IS NULL THEN 'unknown_service' END,
         CASE WHEN currency NOT IN ('USD','RWF') THEN 'unsupported_currency' END,
         CASE WHEN status NOT IN ('PAID','REVERSED') THEN 'unknown_payment_status' END,
         CASE WHEN status = 'PAID' AND amount <= 0 THEN 'non_positive_payment' END,
         CASE WHEN channel_code NOT IN ('MOBILE_MONEY','BANK','CARD') THEN 'unknown_channel' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk, p->>'payment_ref' AS payment_ref,
         (SELECT service_code FROM ref.service WHERE service_code = upper(p->>'service_code')) AS service_code,
         nullif(p->>'application_ref', '')        AS application_ref,
         (p->>'amount')::numeric(14,2)            AS amount,
         upper(p->>'currency')                    AS currency,
         upper(p->>'channel')                     AS channel_code,
         (p->>'paid_at')::timestamptz             AS paid_at,
         upper(p->>'status')                      AS status
  FROM _py_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'payment_txn', source_pk, bronze_id, reasons
FROM _py WHERE cardinality(reasons) > 0;

INSERT INTO silver.payment AS t (payment_ref, service_code, application_ref, amount, currency, channel_code, paid_at,
       status, bronze_id, etl_run_id)
SELECT payment_ref, service_code, application_ref, amount, currency, channel_code, paid_at, status, bronze_id,
       current_setting('ridwip.run_id')::bigint
FROM _py WHERE cardinality(reasons) = 0
ON CONFLICT (payment_ref) DO UPDATE SET
  service_code = EXCLUDED.service_code, application_ref = EXCLUDED.application_ref, amount = EXCLUDED.amount,
  currency = EXCLUDED.currency, channel_code = EXCLUDED.channel_code, paid_at = EXCLUDED.paid_at,
  status = EXCLUDED.status, bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id;

SELECT ops.set_wm('silver:payment_txn', (SELECT max(bronze_id) FROM _py_src)) WHERE EXISTS (SELECT 1 FROM _py_src);

-- ---------------------------------------------------------------- api_flight_msg
-- The final OFF_BLOCKS transmission supersedes CI_CLOSE for the same flight.
CREATE TEMP TABLE _af ON COMMIT DROP AS
SELECT DISTINCT ON (flight_key) *
FROM (
  SELECT bronze_id, p->>'message_id' AS message_id,
         (p->>'flight_no') || '|' || ((p->>'scheduled_at')::timestamptz AT TIME ZONE 'Africa/Kigali')::date || '|' || (p->>'direction') AS flight_key,
         p->>'flight_no' AS flight_no, p->>'carrier_code' AS carrier_code, p->>'other_airport' AS other_airport,
         (p->>'scheduled_at')::timestamptz AS scheduled_at, p->>'direction' AS direction, p->>'transmission' AS transmission,
         (p->>'passengers_total')::int AS passengers_total, (p->>'crew_total')::int AS crew_total
  FROM (SELECT bronze_id, payload AS p FROM bronze.api_flight_msg
        WHERE bronze_id > ops.get_wm('silver:api_flight_msg')) b) x
WHERE direction IN ('IN','OUT') AND passengers_total >= 0
ORDER BY flight_key, (transmission = 'OFF_BLOCKS') DESC, bronze_id DESC;

INSERT INTO silver.api_flight AS t (flight_key, message_id, flight_no, carrier_code, other_airport, scheduled_at,
       direction, transmission, passengers_total, crew_total, bronze_id, etl_run_id)
SELECT flight_key, message_id, flight_no, carrier_code, other_airport, scheduled_at, direction, transmission,
       passengers_total, crew_total, bronze_id, current_setting('ridwip.run_id')::bigint
FROM _af
ON CONFLICT (flight_key) DO UPDATE SET
  message_id = EXCLUDED.message_id, transmission = EXCLUDED.transmission, passengers_total = EXCLUDED.passengers_total,
  crew_total = EXCLUDED.crew_total, bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.transmission = 'CI_CLOSE' OR EXCLUDED.transmission = 'OFF_BLOCKS';

SELECT ops.set_wm('silver:api_flight_msg', (SELECT max(bronze_id) FROM bronze.api_flight_msg))
WHERE EXISTS (SELECT 1 FROM bronze.api_flight_msg WHERE bronze_id > ops.get_wm('silver:api_flight_msg'));
