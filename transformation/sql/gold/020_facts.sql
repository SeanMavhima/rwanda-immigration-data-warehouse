-- =============================================================================
-- GOLD 020: FACT LOADS (incremental: Silver rows touched in this run)
-- Surrogate-key lookups use the dimension version valid AT THE EVENT TIME
-- (point-in-time correctness for SCD2). Failed lookups map to -1 (Unknown).
-- =============================================================================

-- ---------------------------------------------------------------------------
-- fact_application (accumulating snapshot): visa, passport, permits, citizenship
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE _apps ON COMMIT DROP AS
SELECT 'visa_sys'::varchar(20) AS source_system, v.app_id::text AS nk, 'VISA'::varchar(20) AS service_code,
       v.category_code, v.channel_code,
       CASE WHEN v.channel_code = 'ARRIVAL' THEN coalesce(v.port_code, 'HQ') ELSE 'HQ' END AS org_code,
       v.status_code, v.submitted_at, v.decision_at,
       CASE WHEN v.status_code = 'ISSUED' THEN v.decision_at END AS issued_at,
       v.fee_amount, v.fee_currency, x.person_uid, NULL::date AS valid_from, NULL::date AS valid_to
FROM silver.visa_application v
LEFT JOIN silver.person_xref x ON x.source_system = 'visa' AND x.source_person_id = v.applicant_id::text
WHERE v.etl_run_id = current_setting('ridwip.run_id')::bigint
UNION ALL
SELECT 'passport_sys', a.app_ref, 'PASSPORT', a.category_code, 'ONLINE', a.office_code, a.status_code,
       a.submitted_at, a.decision_at, a.issued_at, a.fee_amount, a.fee_currency, x.person_uid, NULL, NULL
FROM silver.passport_application a
LEFT JOIN silver.person_xref x ON x.source_system = 'passport' AND x.source_person_id = a.citizen_id::text
WHERE a.etl_run_id = current_setting('ridwip.run_id')::bigint
UNION ALL
SELECT 'permit_sys', a.permit_app_id::text, a.service_code, a.category_code, 'ONLINE', 'HQ', a.status_code,
       a.submitted_at, a.decision_at, CASE WHEN a.status_code = 'APPROVED' THEN a.decision_at END,
       a.fee_amount, a.fee_currency, x.person_uid,
       CASE WHEN a.status_code = 'APPROVED' THEN a.valid_from END, CASE WHEN a.status_code = 'APPROVED' THEN a.valid_to END
FROM silver.permit_application a
LEFT JOIN silver.person_xref x ON x.source_system = 'permit' AND x.source_person_id = a.resident_id::text
WHERE a.etl_run_id = current_setting('ridwip.run_id')::bigint
UNION ALL
SELECT 'nationality_sys', c.case_id::text, 'CITIZENSHIP', c.category_code, 'COUNTER', 'HQ', c.status_code,
       (c.submitted_date + time '09:00') AT TIME ZONE 'Africa/Kigali',
       (c.outcome_date + time '12:00') AT TIME ZONE 'Africa/Kigali',
       NULL, 0, 'RWF', x.person_uid, NULL, NULL
FROM silver.citizenship_case c
LEFT JOIN silver.person_xref x ON x.source_system = 'permit' AND x.source_person_id = c.applicant_ref::text
WHERE c.etl_run_id = current_setting('ridwip.run_id')::bigint;

INSERT INTO gold.fact_application AS f (
    source_system, application_nk, service_sk, service_category_sk, person_sk, nationality_sk, organisation_sk,
    channel_sk, status_sk, age_band_sk, submitted_date_key, decision_date_key, issued_date_key, submitted_at,
    decision_at, is_decided, is_approved, is_rejected, processing_days, within_charter_target, fee_amount_usd, etl_run_id,
    valid_from_date, valid_to_date)
SELECT a.source_system, a.nk,
       coalesce(s.service_sk, -1),
       coalesce(sc.service_category_sk, -1),
       coalesce(dp.person_sk, -1),
       coalesce(dp.nationality_country_sk, -1),
       coalesce(o.organisation_sk, -1),
       coalesce(ch.channel_sk, -1),
       coalesce(st.status_sk, -1),
       gold.age_band_sk(extract(year FROM a.submitted_at AT TIME ZONE 'Africa/Kigali')::int - dp.birth_year),
       to_char(a.submitted_at AT TIME ZONE 'Africa/Kigali', 'YYYYMMDD')::int,
       coalesce(to_char(a.decision_at AT TIME ZONE 'Africa/Kigali', 'YYYYMMDD')::int, -1),
       coalesce(to_char(a.issued_at   AT TIME ZONE 'Africa/Kigali', 'YYYYMMDD')::int, -1),
       a.submitted_at,
       CASE WHEN st.stage IN ('DECIDED','CLOSED') THEN a.decision_at END,
       coalesce(st.stage IN ('DECIDED','CLOSED'), false),
       coalesce(st.outcome = 'APPROVED', false),
       coalesce(st.outcome = 'REJECTED', false),
       CASE WHEN st.stage IN ('DECIDED','CLOSED') AND a.decision_at IS NOT NULL
            THEN round((extract(epoch FROM a.decision_at - a.submitted_at) / 86400)::numeric, 2) END,
       CASE WHEN st.stage IN ('DECIDED','CLOSED') AND a.decision_at IS NOT NULL
            THEN extract(epoch FROM a.decision_at - a.submitted_at) / 86400 <= s.charter_target_days END,
       round(a.fee_amount / nullif(fx.units_per_usd, 0), 2),
       current_setting('ridwip.run_id')::bigint,
       a.valid_from, a.valid_to
FROM _apps a
LEFT JOIN gold.dim_service s ON s.service_code = a.service_code
LEFT JOIN gold.dim_service_category sc ON sc.category_code = a.category_code
      AND (a.submitted_at AT TIME ZONE 'Africa/Kigali')::date >= sc.valid_from
      AND (a.submitted_at AT TIME ZONE 'Africa/Kigali')::date <= sc.valid_to
LEFT JOIN gold.dim_organisation o ON o.org_code = a.org_code
LEFT JOIN gold.dim_channel ch ON ch.channel_code = a.channel_code
LEFT JOIN gold.dim_application_status st ON st.status_code = a.status_code
LEFT JOIN silver.person sp ON sp.person_uid = a.person_uid
LEFT JOIN LATERAL (
     SELECT d.person_sk, d.nationality_country_sk, d.birth_year FROM gold.dim_person d
     WHERE d.person_pid = sp.person_pid AND a.submitted_at >= d.valid_from AND a.submitted_at < d.valid_to
     LIMIT 1) dp ON true
LEFT JOIN ref.fx_rate fx ON fx.currency = a.fee_currency
      AND fx.month_start = date_trunc('month', a.submitted_at AT TIME ZONE 'Africa/Kigali')::date
ON CONFLICT (source_system, application_nk) DO UPDATE SET
  service_category_sk = EXCLUDED.service_category_sk, person_sk = EXCLUDED.person_sk,
  nationality_sk = EXCLUDED.nationality_sk, organisation_sk = EXCLUDED.organisation_sk,
  status_sk = EXCLUDED.status_sk, decision_date_key = EXCLUDED.decision_date_key,
  issued_date_key = EXCLUDED.issued_date_key, decision_at = EXCLUDED.decision_at,
  is_decided = EXCLUDED.is_decided, is_approved = EXCLUDED.is_approved, is_rejected = EXCLUDED.is_rejected,
  processing_days = EXCLUDED.processing_days, within_charter_target = EXCLUDED.within_charter_target,
  fee_amount_usd = EXCLUDED.fee_amount_usd, etl_run_id = EXCLUDED.etl_run_id, etl_updated_at = now(),
  valid_from_date = EXCLUDED.valid_from_date, valid_to_date = EXCLUDED.valid_to_date;

-- ---------------------------------------------------------------------------
-- fact_border_movement (transaction fact, monthly partitions)
-- ---------------------------------------------------------------------------
SELECT ops.ensure_month_partitions('gold.fact_border_movement'::regclass, min(event_local_date), max(event_local_date))
FROM silver.border_crossing WHERE etl_run_id = current_setting('ridwip.run_id')::bigint;

INSERT INTO gold.fact_border_movement (event_id, movement_date, date_key, time_key, border_post_sk, organisation_sk,
       person_sk, nationality_sk, document_type_sk, movement_profile_sk, age_band_sk, is_late_arrival, etl_run_id)
SELECT b.event_id, b.event_local_date,
       to_char(b.event_local_date, 'YYYYMMDD')::int,
       (extract(hour FROM b.event_ts AT TIME ZONE 'Africa/Kigali') * 60
        + extract(minute FROM b.event_ts AT TIME ZONE 'Africa/Kigali'))::smallint,
       coalesce(bp.border_post_sk, -1),
       coalesce(bp.organisation_sk, -1),
       coalesce(dp.person_sk, -1),
       coalesce(c.country_sk, -1),
       coalesce(dt.document_type_sk, -1),
       coalesce(mp.movement_profile_sk, -1),
       gold.age_band_sk(extract(year FROM age(b.event_local_date, b.birth_date))::int),
       b.is_late_arrival,
       current_setting('ridwip.run_id')::bigint
FROM silver.border_crossing b
LEFT JOIN gold.dim_border_post bp ON bp.post_code = b.post_code
      AND b.event_local_date >= bp.valid_from AND b.event_local_date <= bp.valid_to
LEFT JOIN silver.person_xref x ON x.source_system = 'border' AND x.source_person_id = b.doc_token
LEFT JOIN silver.person sp ON sp.person_uid = x.person_uid
LEFT JOIN LATERAL (
     SELECT d.person_sk FROM gold.dim_person d
     WHERE d.person_pid = sp.person_pid AND b.event_ts >= d.valid_from AND b.event_ts < d.valid_to
     LIMIT 1) dp ON true
LEFT JOIN gold.dim_country c ON c.iso3 = b.nationality_iso3
LEFT JOIN gold.dim_document_type dt ON dt.doc_type_code = b.doc_type
LEFT JOIN gold.dim_movement_profile mp ON mp.direction = b.direction AND mp.transport_mode = b.transport_mode
WHERE b.etl_run_id = current_setting('ridwip.run_id')::bigint
  AND b.duplicate_of IS NULL
ON CONFLICT (event_id, movement_date) DO NOTHING;

-- ---------------------------------------------------------------------------
-- fact_revenue
-- ---------------------------------------------------------------------------
INSERT INTO gold.fact_revenue AS f (payment_nk, application_nk, service_sk, channel_sk, date_key, amount_original,
       currency_original, amount_usd, amount_rwf, is_reversal, etl_run_id)
SELECT p.payment_ref, p.application_ref, coalesce(s.service_sk, -1), coalesce(ch.channel_sk, -1),
       to_char(p.paid_at AT TIME ZONE 'Africa/Kigali', 'YYYYMMDD')::int,
       p.amount, p.currency,
       round(p.amount / fx.units_per_usd, 2),
       round(p.amount / fx.units_per_usd * rwf.units_per_usd, 2),
       p.status = 'REVERSED',
       current_setting('ridwip.run_id')::bigint
FROM silver.payment p
LEFT JOIN gold.dim_service s ON s.service_code = p.service_code
LEFT JOIN gold.dim_channel ch ON ch.channel_code = p.channel_code
JOIN ref.fx_rate fx  ON fx.currency = p.currency AND fx.month_start = date_trunc('month', p.paid_at AT TIME ZONE 'Africa/Kigali')::date
JOIN ref.fx_rate rwf ON rwf.currency = 'RWF'      AND rwf.month_start = fx.month_start
WHERE p.etl_run_id = current_setting('ridwip.run_id')::bigint
ON CONFLICT (payment_nk) DO UPDATE SET
  application_nk = EXCLUDED.application_nk, service_sk = EXCLUDED.service_sk, channel_sk = EXCLUDED.channel_sk,
  date_key = EXCLUDED.date_key, amount_original = EXCLUDED.amount_original, currency_original = EXCLUDED.currency_original,
  amount_usd = EXCLUDED.amount_usd, amount_rwf = EXCLUDED.amount_rwf, is_reversal = EXCLUDED.is_reversal,
  etl_run_id = EXCLUDED.etl_run_id;

-- ---------------------------------------------------------------------------
-- fact_flight_movement (NPIU aggregates at Kigali International Airport)
-- ---------------------------------------------------------------------------
INSERT INTO gold.fact_flight_movement AS f (flight_key, date_key, time_key, border_post_sk, carrier_code, other_airport,
       direction, passengers_total, crew_total, final_transmission, etl_run_id)
SELECT a.flight_key,
       to_char(a.scheduled_at AT TIME ZONE 'Africa/Kigali', 'YYYYMMDD')::int,
       (extract(hour FROM a.scheduled_at AT TIME ZONE 'Africa/Kigali') * 60
        + extract(minute FROM a.scheduled_at AT TIME ZONE 'Africa/Kigali'))::smallint,
       coalesce((SELECT border_post_sk FROM gold.dim_border_post WHERE post_code = 'KGL' AND is_current LIMIT 1), -1),
       a.carrier_code, a.other_airport, a.direction, a.passengers_total, a.crew_total, a.transmission,
       current_setting('ridwip.run_id')::bigint
FROM silver.api_flight a
WHERE a.etl_run_id = current_setting('ridwip.run_id')::bigint
ON CONFLICT (flight_key) DO UPDATE SET
  passengers_total = EXCLUDED.passengers_total, crew_total = EXCLUDED.crew_total,
  final_transmission = EXCLUDED.final_transmission, etl_run_id = EXCLUDED.etl_run_id;
