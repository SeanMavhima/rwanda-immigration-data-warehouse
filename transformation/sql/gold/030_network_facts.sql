-- =============================================================================
-- GOLD 030: SERVICE-NETWORK FACTS (incremental: Silver rows touched in this run)
-- Date keys are the OFFICE-LOCAL calendar date (a 09:00 appointment in Washington is the
-- same business day in the dimension as it was for the applicant). Unknown lookups -> -1.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- fact_consular_service (accumulating snapshot)
-- ---------------------------------------------------------------------------
INSERT INTO gold.fact_consular_service AS f (request_nk, irembo_ref, organisation_sk, request_type_sk, service_sk,
       nationality_sk, channel_sk, requested_date_key, appointment_date_key, completed_date_key, status, is_completed,
       is_no_show, is_cancelled, lead_days, turnaround_days, fee_local, fee_currency, fee_usd, etl_run_id)
SELECT r.request_id, r.irembo_ref,
       coalesce(o.organisation_sk, -1),
       coalesce(rt.request_type_sk, -1),
       coalesce(s.service_sk, -1),
       coalesce(c.country_sk, -1),
       (SELECT channel_sk FROM gold.dim_channel WHERE channel_code = 'MISSION'),
       to_char(r.requested_at AT TIME ZONE tz.zone, 'YYYYMMDD')::int,
       coalesce(to_char(r.appointment_at AT TIME ZONE tz.zone, 'YYYYMMDD')::int, -1),
       coalesce(to_char(r.completed_at   AT TIME ZONE tz.zone, 'YYYYMMDD')::int, -1),
       r.status,
       r.status = 'COMPLETED', r.status = 'NO_SHOW', r.status = 'CANCELLED',
       round((extract(epoch FROM r.appointment_at - r.requested_at) / 86400)::numeric, 2),
       CASE WHEN r.status = 'COMPLETED' THEN round((extract(epoch FROM r.completed_at - r.requested_at) / 86400)::numeric, 2) END,
       r.fee_local, r.fee_currency,
       CASE WHEN coalesce(r.fee_local, 0) = 0 THEN 0 ELSE round(r.fee_local / nullif(fx.units_per_usd, 0), 2) END,
       current_setting('ridwip.run_id')::bigint
FROM silver.consular_request r
LEFT JOIN gold.dim_organisation o ON o.org_code = r.mission_code
CROSS JOIN LATERAL (SELECT coalesce(o.timezone, 'Africa/Kigali') AS zone) tz
LEFT JOIN gold.dim_consular_request_type rt ON rt.request_type = r.request_type
LEFT JOIN gold.dim_service s ON s.service_code = r.service_code
LEFT JOIN gold.dim_country c ON c.iso3 = r.nationality_iso3
LEFT JOIN ref.fx_rate fx ON fx.currency = r.fee_currency
      AND fx.month_start = date_trunc('month', r.requested_at AT TIME ZONE 'Africa/Kigali')::date
WHERE r.etl_run_id = current_setting('ridwip.run_id')::bigint
ON CONFLICT (request_nk) DO UPDATE SET
  irembo_ref = EXCLUDED.irembo_ref, organisation_sk = EXCLUDED.organisation_sk, request_type_sk = EXCLUDED.request_type_sk,
  service_sk = EXCLUDED.service_sk, nationality_sk = EXCLUDED.nationality_sk,
  requested_date_key = EXCLUDED.requested_date_key, appointment_date_key = EXCLUDED.appointment_date_key,
  completed_date_key = EXCLUDED.completed_date_key, status = EXCLUDED.status, is_completed = EXCLUDED.is_completed,
  is_no_show = EXCLUDED.is_no_show, is_cancelled = EXCLUDED.is_cancelled, lead_days = EXCLUDED.lead_days,
  turnaround_days = EXCLUDED.turnaround_days, fee_local = EXCLUDED.fee_local, fee_currency = EXCLUDED.fee_currency,
  fee_usd = EXCLUDED.fee_usd, etl_run_id = EXCLUDED.etl_run_id, etl_updated_at = now();

-- ---------------------------------------------------------------------------
-- fact_document_dispatch (accumulating snapshot): Kigali dates for printing and dispatch,
-- mission-local dates for receipt and collection.
-- ---------------------------------------------------------------------------
INSERT INTO gold.fact_document_dispatch AS f (dispatch_nk, application_nk, pouch_ref, organisation_sk, printed_date_key,
       dispatched_date_key, received_date_key, collected_date_key, status, is_received, is_collected, is_returned,
       transit_days, dwell_days, end_to_end_days, etl_run_id)
SELECT d.dispatch_id, d.app_ref, d.pouch_ref, coalesce(o.organisation_sk, -1),
       to_char(d.printed_at AT TIME ZONE 'Africa/Kigali', 'YYYYMMDD')::int,
       coalesce(to_char(d.dispatched_at AT TIME ZONE 'Africa/Kigali', 'YYYYMMDD')::int, -1),
       coalesce(to_char(d.received_at  AT TIME ZONE coalesce(o.timezone, 'Africa/Kigali'), 'YYYYMMDD')::int, -1),
       coalesce(to_char(d.collected_at AT TIME ZONE coalesce(o.timezone, 'Africa/Kigali'), 'YYYYMMDD')::int, -1),
       d.status, d.received_at IS NOT NULL, d.collected_at IS NOT NULL, d.status = 'RETURNED',
       round((extract(epoch FROM d.received_at - d.dispatched_at) / 86400)::numeric, 2),
       round((extract(epoch FROM d.collected_at - d.received_at) / 86400)::numeric, 2),
       round((extract(epoch FROM d.collected_at - d.printed_at) / 86400)::numeric, 2),
       current_setting('ridwip.run_id')::bigint
FROM silver.document_dispatch d
LEFT JOIN gold.dim_organisation o ON o.org_code = d.mission_code
WHERE d.etl_run_id = current_setting('ridwip.run_id')::bigint
ON CONFLICT (dispatch_nk) DO UPDATE SET
  application_nk = EXCLUDED.application_nk, pouch_ref = EXCLUDED.pouch_ref, organisation_sk = EXCLUDED.organisation_sk,
  printed_date_key = EXCLUDED.printed_date_key, dispatched_date_key = EXCLUDED.dispatched_date_key,
  received_date_key = EXCLUDED.received_date_key, collected_date_key = EXCLUDED.collected_date_key,
  status = EXCLUDED.status, is_received = EXCLUDED.is_received, is_collected = EXCLUDED.is_collected,
  is_returned = EXCLUDED.is_returned, transit_days = EXCLUDED.transit_days, dwell_days = EXCLUDED.dwell_days,
  end_to_end_days = EXCLUDED.end_to_end_days, etl_run_id = EXCLUDED.etl_run_id, etl_updated_at = now();

-- ---------------------------------------------------------------------------
-- fact_office_visit (transaction fact, monthly partitions on the office-local date)
-- ---------------------------------------------------------------------------
SELECT ops.ensure_month_partitions('gold.fact_office_visit'::regclass, min(issued_local_date), max(issued_local_date))
FROM silver.service_ticket WHERE etl_run_id = current_setting('ridwip.run_id')::bigint;

INSERT INTO gold.fact_office_visit AS f (ticket_nk, visit_date, date_key, time_key, organisation_sk, service_sk,
       channel_sk, outcome, is_served, is_no_show, wait_minutes, service_minutes, etl_run_id)
SELECT t.ticket_id, t.issued_local_date, to_char(t.issued_local_date, 'YYYYMMDD')::int, t.issued_local_minute,
       coalesce(o.organisation_sk, -1), coalesce(s.service_sk, -1),
       (SELECT channel_sk FROM gold.dim_channel WHERE channel_code = 'WALK_IN'),
       t.outcome, t.outcome = 'SERVED', t.outcome = 'NO_SHOW',
       round((extract(epoch FROM t.called_at - t.issued_at) / 60)::numeric, 2),
       round((extract(epoch FROM t.closed_at - t.called_at) / 60)::numeric, 2),
       current_setting('ridwip.run_id')::bigint
FROM silver.service_ticket t
LEFT JOIN gold.dim_organisation o ON o.org_code = t.office_code
LEFT JOIN gold.dim_service s ON s.service_code = t.service_code
WHERE t.etl_run_id = current_setting('ridwip.run_id')::bigint
ON CONFLICT (ticket_nk, visit_date) DO UPDATE SET
  organisation_sk = EXCLUDED.organisation_sk, service_sk = EXCLUDED.service_sk, outcome = EXCLUDED.outcome,
  is_served = EXCLUDED.is_served, is_no_show = EXCLUDED.is_no_show, wait_minutes = EXCLUDED.wait_minutes,
  service_minutes = EXCLUDED.service_minutes, etl_run_id = EXCLUDED.etl_run_id;
