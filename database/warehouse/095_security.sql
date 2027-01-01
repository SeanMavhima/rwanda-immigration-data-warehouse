-- =============================================================================
-- RIDWIP: PRIVILEGES, COLUMN-LEVEL SECURITY, ROW-LEVEL SECURITY
-- Runs LAST: all objects exist. Default deny: PUBLIC gets nothing.
-- =============================================================================

-- Database-level CONNECT and public-schema hardening are applied by database/migrate.py
-- as the database owner (superuser), because ridwip_owner does not own the database.
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA ops, gov, audit, silver, gold FROM PUBLIC;

-- ---------------------------------------------------------------------------
-- ETL service: append-only on Bronze, read-write on Silver, Gold and Ops
-- ---------------------------------------------------------------------------
GRANT USAGE ON SCHEMA staging, bronze, silver, ref, gold, ops, gov, audit, semantic,
                      mart_ops, mart_border, mart_revenue, mart_strategic TO ridwip_etl;
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA staging TO ridwip_etl;
GRANT SELECT, INSERT ON ALL TABLES IN SCHEMA bronze TO ridwip_etl;                 -- no UPDATE/DELETE
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA silver TO ridwip_etl;
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA gold TO ridwip_etl;
GRANT SELECT ON ALL TABLES IN SCHEMA ref, semantic TO ridwip_etl;
GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA ops TO ridwip_etl;
GRANT DELETE ON ops.watermark TO ridwip_etl;
GRANT SELECT ON ALL TABLES IN SCHEMA gov TO ridwip_etl;
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA silver, gold, ops, gov TO ridwip_etl;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA silver, gold TO ridwip_etl;
GRANT EXECUTE ON FUNCTION ops.get_wm(text), ops.set_wm(text, bigint), ops.refresh_marts(), ops.analyze_warehouse(),
                          ops.ensure_month_partitions(regclass, date, date), gov.sync_catalogue(),
                          audit.log_event(text,text,text,text,text,jsonb,text) TO ridwip_etl;

-- ---------------------------------------------------------------------------
-- API service account: only application tables, plus the ability to SET ROLE (000_roles.sql)
-- ---------------------------------------------------------------------------
GRANT USAGE ON SCHEMA app, audit TO ridwip_api;
GRANT SELECT, INSERT, UPDATE, DELETE ON app.user_account, app.user_role TO ridwip_api;
GRANT SELECT ON app.role, app.role_permission TO ridwip_api;
GRANT SELECT, INSERT ON app.query_history TO ridwip_api;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA app TO ridwip_api;
GRANT EXECUTE ON FUNCTION audit.log_event(text,text,text,text,text,jsonb,text) TO ridwip_api;
-- pg_read_all_stats is granted to ridwip_api by database/migrate.py (needs superuser).

-- ---------------------------------------------------------------------------
-- Shared read access for the aggregated marts and semantic layer
-- (mv_* materialised views are NOT granted; roles read the filtering views)
-- ---------------------------------------------------------------------------
GRANT USAGE ON SCHEMA mart_ops, mart_border, mart_revenue, mart_strategic, semantic, gold
   TO ridwip_viewer, ridwip_analyst, ridwip_steward, ridwip_query_ro;
GRANT SELECT ON mart_ops.application_monthly, mart_ops.processing_time_monthly,
                mart_border.movement_daily, mart_border.movement_by_nationality, mart_border.hourly_profile,
                mart_border.flight_daily, mart_revenue.revenue_daily,
                mart_strategic.monthly_indicator, mart_strategic.kpi_summary,
                semantic.metric
   TO ridwip_viewer, ridwip_analyst, ridwip_steward, ridwip_query_ro;
GRANT EXECUTE ON FUNCTION gold.org_scope_allows(text), gold.suppress(bigint, int), gold.allowed_org_sks()
   TO ridwip_viewer, ridwip_analyst, ridwip_steward, ridwip_query_ro, ridwip_auditor;

-- ---------------------------------------------------------------------------
-- Analyst: Gold dimensional model, catalogue and operational metadata
-- COLUMN-LEVEL SECURITY: the person pseudonym (person_pid) is not granted.
-- ---------------------------------------------------------------------------
GRANT SELECT ON gold.dim_date, gold.dim_time, gold.dim_geography, gold.dim_country, gold.dim_nationality,
                gold.dim_organisation, gold.dim_border_post, gold.dim_service, gold.dim_service_category,
                gold.dim_visa_type, gold.dim_permit_type, gold.dim_application_status, gold.dim_document_type,
                gold.dim_channel, gold.dim_age_band, gold.dim_movement_profile, gold.bridge_person_nationality,
                gold.fact_application, gold.fact_border_movement, gold.fact_revenue, gold.fact_flight_movement,
                gold.v_fact_visa_application, gold.v_fact_visa_decision, gold.v_fact_passport_issuance,
                gold.v_fact_permit_issuance, gold.v_fact_processing_time
   TO ridwip_analyst;
GRANT SELECT (person_sk, birth_year, sex_code, nationality_country_sk, previous_nationality_sk, is_rwandan,
              source_system_count, valid_from, valid_to, is_current)
   ON gold.dim_person TO ridwip_analyst;

-- Query explorer role: like the analyst, but with no person-level keys at all.
GRANT SELECT ON gold.dim_date, gold.dim_time, gold.dim_geography, gold.dim_country, gold.dim_nationality,
                gold.dim_organisation, gold.dim_border_post, gold.dim_service, gold.dim_service_category,
                gold.dim_visa_type, gold.dim_permit_type, gold.dim_application_status, gold.dim_document_type,
                gold.dim_channel, gold.dim_age_band, gold.dim_movement_profile,
                gold.fact_revenue, gold.fact_flight_movement
   TO ridwip_query_ro;
GRANT SELECT (movement_sk, event_id, movement_date, date_key, time_key, border_post_sk, organisation_sk,
              nationality_sk, document_type_sk, movement_profile_sk, age_band_sk, movement_count, is_late_arrival)
   ON gold.fact_border_movement TO ridwip_query_ro;
GRANT SELECT (application_sk, source_system, application_nk, service_sk, service_category_sk, nationality_sk,
              organisation_sk, channel_sk, status_sk, age_band_sk, submitted_date_key, decision_date_key,
              issued_date_key, application_count, is_decided, is_approved, is_rejected,
              processing_days, within_charter_target, fee_amount_usd)
   ON gold.fact_application TO ridwip_query_ro;

GRANT USAGE ON SCHEMA gov, ops TO ridwip_analyst, ridwip_steward, ridwip_auditor;
GRANT SELECT ON ALL TABLES IN SCHEMA gov TO ridwip_analyst, ridwip_steward;
GRANT SELECT ON ops.etl_run, ops.etl_task_run, ops.dq_rule, ops.dq_result, ops.reconciliation,
                ops.schema_drift_event, ops.file_receipt, ops.watermark
   TO ridwip_analyst, ridwip_steward, ridwip_auditor;

-- Steward: maintains glossary and catalogue descriptions, and decides access requests
GRANT INSERT, UPDATE ON gov.glossary_term, gov.dataset, gov.access_request TO ridwip_steward;
GRANT UPDATE (acknowledged) ON ops.schema_drift_event TO ridwip_steward;
GRANT UPDATE (is_active, threshold_pct) ON ops.dq_rule TO ridwip_steward;
GRANT USAGE ON SEQUENCE gov.access_request_request_id_seq TO ridwip_steward;

-- Auditor: audit trail and access metadata only (no password hashes or MFA secrets)
GRANT USAGE ON SCHEMA audit, app TO ridwip_auditor;
GRANT SELECT ON audit.event, app.query_history, app.role, app.role_permission, app.user_role TO ridwip_auditor;
GRANT SELECT (user_id, username, display_name, mfa_enabled, org_scope, is_active, failed_attempts, locked_until,
              created_at, last_login_at, access_review_due) ON app.user_account TO ridwip_auditor;
GRANT EXECUTE ON FUNCTION audit.verify_chain() TO ridwip_auditor, ridwip_api;

-- DPO: re-identification vault for data subject rights requests
GRANT USAGE ON SCHEMA silver, gold, gov TO ridwip_dpo;
GRANT SELECT ON silver.person_xref, silver.person, gold.dim_person TO ridwip_dpo;
GRANT SELECT, INSERT, UPDATE ON gov.data_subject_request TO ridwip_dpo;

-- ---------------------------------------------------------------------------
-- ROW-LEVEL SECURITY by organisational scope (ABAC attribute: ridwip.org_scope)
-- Table owner and ETL (BYPASSRLS) are exempt. Every other role is filtered.
-- The scalar sub-select makes the scope an InitPlan, evaluated once per query.
-- ---------------------------------------------------------------------------
ALTER TABLE gold.fact_border_movement ENABLE ROW LEVEL SECURITY;
ALTER TABLE gold.fact_application     ENABLE ROW LEVEL SECURITY;

CREATE POLICY org_scope_read ON gold.fact_border_movement FOR SELECT
  USING ((SELECT gold.allowed_org_sks()) IS NULL OR organisation_sk = ANY ((SELECT gold.allowed_org_sks())::integer[]));
CREATE POLICY org_scope_read ON gold.fact_application FOR SELECT
  USING ((SELECT gold.allowed_org_sks()) IS NULL OR organisation_sk = ANY ((SELECT gold.allowed_org_sks())::integer[]));

-- Bronze retention (SECURITY DEFINER: ETL cannot DELETE from Bronze directly)
CREATE OR REPLACE FUNCTION ops.apply_retention() RETURNS TABLE (entity text, deleted bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE t text; days int; n bigint;
BEGIN
  SELECT retain_days INTO days FROM gov.retention_policy WHERE retention_code = 'RAW-90D';
  FOR t IN SELECT c.relname FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace
           WHERE ns.nspname = 'bronze' AND c.relkind = 'r' LOOP
    -- Only superseded versions older than the window are removed, so the latest version always survives.
    EXECUTE format($f$DELETE FROM bronze.%I b WHERE b.ingested_at < now() - make_interval(days => %s)
                      AND EXISTS (SELECT 1 FROM bronze.%I n WHERE n.source_pk = b.source_pk AND n.bronze_id > b.bronze_id)$f$,
                   t, days, t);
    GET DIAGNOSTICS n = ROW_COUNT;
    entity := t; deleted := n; RETURN NEXT;
  END LOOP;
END $$;
REVOKE EXECUTE ON FUNCTION ops.apply_retention() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ops.apply_retention() TO ridwip_etl;
