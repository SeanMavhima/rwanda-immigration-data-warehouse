-- =============================================================================
-- SILVER 040: SERVICE-NETWORK SOURCES (consular_sys, queue_sys)
-- Same contract as 010: latest Bronze version per key beyond the watermark -> cast,
-- conform, convert time zones -> blocking rules to quarantine -> upsert -> watermark.
-- Time zones: consular_sys writes the MISSION'S LOCAL wall-clock time without a zone.
-- It is converted with the mission's IANA zone from ref.org_unit (e.g. Europe/London
-- observes DST, so a fixed offset would be wrong half the year).
-- =============================================================================

-- ---------------------------------------------------------------- consular_request
CREATE TEMP TABLE _cr_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.consular_request WHERE bronze_id > ops.get_wm('silver:consular_request')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _cr ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN tz IS NULL THEN 'unknown_mission' END,
         CASE WHEN service_code IS NULL THEN 'unknown_request_type' END,
         CASE WHEN status NOT IN ('BOOKED','ATTENDED','COMPLETED','NO_SHOW','CANCELLED') THEN 'unknown_status' END,
         CASE WHEN completed_at < requested_at THEN 'completed_before_request' END,
         CASE WHEN fee_local < 0 THEN 'negative_fee' END], NULL) AS reasons
FROM (
  SELECT x.*,
         CASE WHEN x.tz IS NOT NULL THEN (x.p->>'requested_at')::timestamp AT TIME ZONE x.tz END   AS requested_at,
         CASE WHEN x.tz IS NOT NULL THEN (x.p->>'appointment_at')::timestamp AT TIME ZONE x.tz END AS appointment_at,
         CASE WHEN x.tz IS NOT NULL THEN (x.p->>'completed_at')::timestamp AT TIME ZONE x.tz END   AS completed_at,
         CASE WHEN x.tz IS NOT NULL THEN (x.p->>'updated_at')::timestamp AT TIME ZONE x.tz
              ELSE (x.p->>'updated_at')::timestamp AT TIME ZONE 'Africa/Kigali' END                AS source_updated_at
  FROM (
    SELECT bronze_id, source_pk, p,
           (p->>'request_id')::bigint                                   AS request_id,
           upper(trim(p->>'mission_code'))                              AS mission_code,
           upper(trim(p->>'request_type'))                              AS request_type,
           CASE upper(trim(p->>'request_type'))
                WHEN 'PASSPORT_BIOMETRICS' THEN 'PASSPORT' WHEN 'PASSPORT_COLLECTION' THEN 'PASSPORT'
                WHEN 'ETD' THEN 'ETD' WHEN 'NID_ENROLMENT' THEN 'NID_DIASPORA' END  AS service_code,
           silver.country(p->>'applicant_nationality')                  AS nationality_iso3,
           nullif(p->>'irembo_ref', '')                                 AS irembo_ref,
           upper(p->>'status')                                          AS status,
           (p->>'fee_local')::numeric(14,2)                             AS fee_local,
           upper(nullif(p->>'fee_currency', ''))                        AS fee_currency,
           (SELECT o.timezone FROM ref.org_unit o
             WHERE o.org_code = upper(trim(p->>'mission_code')) AND o.org_type IN ('MISSION','CONSULATE')) AS tz
    FROM _cr_src) x) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'consular_request', source_pk, bronze_id, reasons
FROM _cr WHERE cardinality(reasons) > 0;

INSERT INTO silver.consular_request AS t (request_id, mission_code, request_type, service_code, nationality_iso3,
       irembo_ref, requested_at, appointment_at, completed_at, status, fee_local, fee_currency, source_updated_at,
       bronze_id, etl_run_id)
SELECT request_id, mission_code, request_type, service_code, nationality_iso3, irembo_ref, requested_at,
       appointment_at, completed_at, status, fee_local, fee_currency, source_updated_at, bronze_id,
       current_setting('ridwip.run_id')::bigint
FROM _cr WHERE cardinality(reasons) = 0
ON CONFLICT (request_id) DO UPDATE SET
  mission_code = EXCLUDED.mission_code, request_type = EXCLUDED.request_type, service_code = EXCLUDED.service_code,
  nationality_iso3 = EXCLUDED.nationality_iso3, irembo_ref = EXCLUDED.irembo_ref, requested_at = EXCLUDED.requested_at,
  appointment_at = EXCLUDED.appointment_at, completed_at = EXCLUDED.completed_at, status = EXCLUDED.status,
  fee_local = EXCLUDED.fee_local, fee_currency = EXCLUDED.fee_currency, source_updated_at = EXCLUDED.source_updated_at,
  bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

UPDATE silver.quarantine q SET resolved = true, resolved_run_id = current_setting('ridwip.run_id')::bigint
FROM _cr s WHERE q.entity = 'consular_request' AND q.source_pk = s.source_pk AND NOT q.resolved AND cardinality(s.reasons) = 0;

SELECT ops.set_wm('silver:consular_request', (SELECT max(bronze_id) FROM _cr_src)) WHERE EXISTS (SELECT 1 FROM _cr_src);

-- ---------------------------------------------------------------- document_dispatch
CREATE TEMP TABLE _dd_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.document_dispatch WHERE bronze_id > ops.get_wm('silver:document_dispatch')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _dd ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN NOT EXISTS (SELECT 1 FROM ref.org_unit o WHERE o.org_code = s.mission_code
                                AND o.org_type IN ('MISSION','CONSULATE')) THEN 'unknown_mission' END,
         CASE WHEN status NOT IN ('PRINTED','IN_TRANSIT','AT_MISSION','COLLECTED','RETURNED') THEN 'unknown_status' END,
         CASE WHEN dispatched_at < printed_at OR received_at < dispatched_at OR collected_at < received_at
              THEN 'milestone_out_of_order' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk,
         (p->>'dispatch_id')::bigint          AS dispatch_id,
         p->>'app_ref'                        AS app_ref,
         upper(trim(p->>'mission_code'))      AS mission_code,
         p->>'pouch_ref'                      AS pouch_ref,
         (p->>'printed_at')::timestamptz      AS printed_at,
         (p->>'dispatched_at')::timestamptz   AS dispatched_at,
         (p->>'received_at')::timestamptz     AS received_at,
         (p->>'collected_at')::timestamptz    AS collected_at,
         upper(p->>'status')                  AS status,
         (p->>'updated_at')::timestamptz      AS source_updated_at
  FROM _dd_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'document_dispatch', source_pk, bronze_id, reasons
FROM _dd WHERE cardinality(reasons) > 0;

INSERT INTO silver.document_dispatch AS t (dispatch_id, app_ref, mission_code, pouch_ref, printed_at, dispatched_at,
       received_at, collected_at, status, source_updated_at, bronze_id, etl_run_id)
SELECT dispatch_id, app_ref, mission_code, pouch_ref, printed_at, dispatched_at, received_at, collected_at, status,
       source_updated_at, bronze_id, current_setting('ridwip.run_id')::bigint
FROM _dd WHERE cardinality(reasons) = 0
ON CONFLICT (dispatch_id) DO UPDATE SET
  app_ref = EXCLUDED.app_ref, mission_code = EXCLUDED.mission_code, pouch_ref = EXCLUDED.pouch_ref,
  printed_at = EXCLUDED.printed_at, dispatched_at = EXCLUDED.dispatched_at, received_at = EXCLUDED.received_at,
  collected_at = EXCLUDED.collected_at, status = EXCLUDED.status, source_updated_at = EXCLUDED.source_updated_at,
  bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

UPDATE silver.quarantine q SET resolved = true, resolved_run_id = current_setting('ridwip.run_id')::bigint
FROM _dd s WHERE q.entity = 'document_dispatch' AND q.source_pk = s.source_pk AND NOT q.resolved AND cardinality(s.reasons) = 0;

SELECT ops.set_wm('silver:document_dispatch', (SELECT max(bronze_id) FROM _dd_src)) WHERE EXISTS (SELECT 1 FROM _dd_src);

-- ---------------------------------------------------------------- service_ticket
-- Unknown office codes are NOT blocking: the visit is real, so it is loaded and maps to the
-- Unknown member (measured by DQ18). Out-of-sequence timestamps are blocking (quarantine).
CREATE TEMP TABLE _st_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.service_ticket WHERE bronze_id > ops.get_wm('silver:service_ticket')
ORDER BY source_pk, source_updated_at DESC NULLS LAST, bronze_id DESC;

CREATE TEMP TABLE _st ON COMMIT DROP AS
SELECT s.*,
       (s.issued_at AT TIME ZONE s.tz)::date AS issued_local_date,
       (extract(hour FROM s.issued_at AT TIME ZONE s.tz) * 60 + extract(minute FROM s.issued_at AT TIME ZONE s.tz))::smallint
                                             AS issued_local_minute,
       array_remove(ARRAY[
         CASE WHEN called_at < issued_at OR closed_at < called_at THEN 'ticket_out_of_sequence' END,
         CASE WHEN outcome NOT IN ('SERVED','NO_SHOW','REDIRECTED','OPEN') THEN 'unknown_outcome' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk,
         (p->>'ticket_id')::bigint                                  AS ticket_id,
         upper(trim(p->>'office_code'))                             AS office_code,
         (SELECT sv.service_code FROM ref.service sv WHERE sv.service_code = upper(trim(p->>'service_code'))) AS service_code,
         (p->>'issued_at')::timestamptz                             AS issued_at,
         (p->>'called_at')::timestamptz                             AS called_at,
         (p->>'closed_at')::timestamptz                             AS closed_at,
         upper(p->>'outcome')                                       AS outcome,
         (p->>'counter_no')::smallint                               AS counter_no,
         (p->>'updated_at')::timestamptz                            AS source_updated_at,
         coalesce((SELECT o.timezone FROM ref.org_unit o WHERE o.org_code = upper(trim(p->>'office_code'))),
                  'Africa/Kigali')                                  AS tz
  FROM _st_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'service_ticket', source_pk, bronze_id, reasons
FROM _st WHERE cardinality(reasons) > 0;

INSERT INTO silver.service_ticket AS t (ticket_id, office_code, service_code, issued_at, issued_local_date,
       issued_local_minute, called_at, closed_at, outcome, counter_no, source_updated_at, bronze_id, etl_run_id)
SELECT ticket_id, office_code, service_code, issued_at, issued_local_date, issued_local_minute, called_at, closed_at,
       outcome, counter_no, source_updated_at, bronze_id, current_setting('ridwip.run_id')::bigint
FROM _st WHERE cardinality(reasons) = 0
ON CONFLICT (ticket_id) DO UPDATE SET
  office_code = EXCLUDED.office_code, service_code = EXCLUDED.service_code, issued_at = EXCLUDED.issued_at,
  issued_local_date = EXCLUDED.issued_local_date, issued_local_minute = EXCLUDED.issued_local_minute,
  called_at = EXCLUDED.called_at, closed_at = EXCLUDED.closed_at, outcome = EXCLUDED.outcome,
  counter_no = EXCLUDED.counter_no, source_updated_at = EXCLUDED.source_updated_at,
  bronze_id = EXCLUDED.bronze_id, etl_run_id = EXCLUDED.etl_run_id
WHERE t.source_updated_at <= EXCLUDED.source_updated_at;

UPDATE silver.quarantine q SET resolved = true, resolved_run_id = current_setting('ridwip.run_id')::bigint
FROM _st s WHERE q.entity = 'service_ticket' AND q.source_pk = s.source_pk AND NOT q.resolved AND cardinality(s.reasons) = 0;

SELECT ops.set_wm('silver:service_ticket', (SELECT max(bronze_id) FROM _st_src)) WHERE EXISTS (SELECT 1 FROM _st_src);
