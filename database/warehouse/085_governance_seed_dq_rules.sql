-- =============================================================================
-- RIDWIP: GOVERNANCE SEEDS: data sources, DSAs (placeholders), lineage, DQ rules
-- All owners named below are PROPOSED roles, not confirmed DGIE units.
-- =============================================================================

INSERT INTO gov.data_sharing_agreement VALUES
 ('DSA-PROTO-INT','Internal DGIE source-to-warehouse agreement (template)','DGIE business units','RIDWIP platform','Statistical and management reporting','Law 57/2018; Law 058/2021 (to be confirmed by Legal)','placeholder',NULL,NULL),
 ('DSA-PROTO-PAY','Payment/revenue data feed (template)','Revenue/payment system owner (UNKNOWN)','RIDWIP platform','Revenue reconciliation','To be determined','placeholder',NULL,NULL),
 ('DSA-PROTO-API','NPIU flight-level aggregate feed (template)','NPIU','RIDWIP platform','Capacity planning from aggregate passenger counts','Law 006/2024; M.O. 001/01 of 2024 (to be confirmed)','placeholder',NULL,NULL),
 ('DSA-PROTO-HUB','Aggregate publication to the national data sharing platform (template)','RIDWIP platform','National data sharing platform (RISA/NISR)','Approved aggregate indicators','National Data Sharing Policy (2025)','placeholder',NULL,NULL);

INSERT INTO gov.data_source VALUES
 ('SRC-01','Visa application system (mock)','visa_sys','Visa & Permits Dept (proposed)','Head of Visa services (proposed)','ICT Dept (proposed)','Relational OLTP','Rows','UNKNOWN (mock: PostgreSQL)','RESTRICTED','Read-replica pull, updated_at watermark','Hourly / daily','UNKNOWN (synthetic scales only)','Mixed country code standards; local timestamps; missing DOB','Read-only service account on a replica','Per Law 57/2018 / DPO (UNKNOWN)','DSA-PROTO-INT'),
 ('SRC-02','Passport system (mock)','passport_sys','Passport Dept (proposed)','Head of Passports (proposed)','ICT Dept (proposed)','Relational OLTP','Rows','UNKNOWN','HIGHLY_RESTRICTED','Read-replica pull, updated_at watermark','Daily','UNKNOWN','Status semantics differ from other systems','Read-only replica account','UNKNOWN','DSA-PROTO-INT'),
 ('SRC-03','Residence & work permit system (mock)','permit_sys','Visa & Permits Dept (proposed)','Head of Permits (proposed)','ICT Dept (proposed)','Relational OLTP','Rows','UNKNOWN','RESTRICTED','Read-replica pull, last_modified watermark','Daily','UNKNOWN','Invalid validity ranges','Read-only replica account','UNKNOWN','DSA-PROTO-INT'),
 ('SRC-04','Border crossing system (mock)','border_sys','Border Management (proposed)','Head of Border Mgmt (proposed)','ICT Dept (proposed)','Relational OLTP','Rows','UNKNOWN','HIGHLY_RESTRICTED','Read-replica pull, created_at watermark (CDC recommended)','15 min – hourly','UNKNOWN (highest-volume domain)','Double scans; late uploads from posts; unknown post codes','Read-only replica account','UNKNOWN','DSA-PROTO-INT'),
 ('SRC-05','Citizenship case system (mock)','nationality_sys','Nationality Dept (proposed)','Head of Nationality (proposed)','ICT Dept (proposed)','Relational OLTP','Rows','UNKNOWN','RESTRICTED','Read-replica pull, updated_at watermark','Daily','UNKNOWN','Low volume; long cycle times','Read-only replica account','UNKNOWN','DSA-PROTO-INT'),
 ('SRC-06','Payment / revenue feed (mock)','payment_file','Finance (proposed)','Finance (proposed)','Payment platform operator (UNKNOWN)','Secure file transfer','CSV + SHA-256 manifest','N/A','CONFIDENTIAL','SFTP drop -> checksum verification -> bulk load','Daily','UNKNOWN','Reversals; currency mix; orphan references','SFTP key-based account','UNKNOWN','DSA-PROTO-PAY'),
 ('SRC-07','NPIU flight aggregate events (mock)','api_events','NPIU (proposed)','NPIU (proposed)','NPIU (proposed)','Message events','JSON lines','N/A','CONFIDENTIAL','Event consumer (idempotent on message_id)','Near real time','UNKNOWN','Re-transmissions (CI_CLOSE then OFF_BLOCKS)','mTLS broker credentials','Per Law 006/2024 (UNKNOWN)','DSA-PROTO-API');

INSERT INTO gov.lineage_edge VALUES
 ('visa_sys.applicant','bronze.visa_applicant','ingestion.batch.extract_sources'),
 ('visa_sys.visa_application','bronze.visa_application','ingestion.batch.extract_sources'),
 ('passport_sys.citizen','bronze.passport_citizen','ingestion.batch.extract_sources'),
 ('passport_sys.passport_application','bronze.passport_application','ingestion.batch.extract_sources'),
 ('permit_sys.foreign_resident','bronze.permit_resident','ingestion.batch.extract_sources'),
 ('permit_sys.permit_application','bronze.permit_application','ingestion.batch.extract_sources'),
 ('border_sys.crossing_event','bronze.border_crossing','ingestion.batch.extract_sources'),
 ('nationality_sys.citizenship_case','bronze.citizenship_case','ingestion.batch.extract_sources'),
 ('file:payments/*.csv','bronze.payment_txn','ingestion.connectors.csv_file'),
 ('events:api_flight/*.jsonl','bronze.api_flight_msg','ingestion.streaming.api_event_consumer'),
 ('bronze.visa_applicant','silver.visa_applicant','transformation/sql/silver/010_standardise.sql'),
 ('bronze.visa_application','silver.visa_application','transformation/sql/silver/010_standardise.sql'),
 ('bronze.passport_citizen','silver.passport_citizen','transformation/sql/silver/010_standardise.sql'),
 ('bronze.passport_application','silver.passport_application','transformation/sql/silver/010_standardise.sql'),
 ('bronze.permit_resident','silver.permit_resident','transformation/sql/silver/010_standardise.sql'),
 ('bronze.permit_application','silver.permit_application','transformation/sql/silver/010_standardise.sql'),
 ('bronze.border_crossing','silver.border_crossing','transformation/sql/silver/020_border_dedup.sql'),
 ('bronze.citizenship_case','silver.citizenship_case','transformation/sql/silver/010_standardise.sql'),
 ('bronze.payment_txn','silver.payment','transformation/sql/silver/010_standardise.sql'),
 ('bronze.api_flight_msg','silver.api_flight','transformation/sql/silver/010_standardise.sql'),
 ('silver.visa_applicant','silver.person','transformation/sql/silver/030_entity_resolution.sql'),
 ('silver.passport_citizen','silver.person','transformation/sql/silver/030_entity_resolution.sql'),
 ('silver.permit_resident','silver.person','transformation/sql/silver/030_entity_resolution.sql'),
 ('silver.border_crossing','silver.person','transformation/sql/silver/030_entity_resolution.sql'),
 ('silver.person','gold.dim_person','transformation/sql/gold/010_dimensions.sql'),
 ('gold.dim_person','gold.bridge_person_nationality','transformation/sql/gold/010_dimensions.sql'),
 ('ref.country','gold.dim_country','transformation/sql/gold/010_dimensions.sql'),
 ('ref.border_post','gold.dim_border_post','transformation/sql/gold/010_dimensions.sql'),
 ('ref.service_category','gold.dim_service_category','transformation/sql/gold/010_dimensions.sql'),
 ('ref.org_unit','gold.dim_organisation','transformation/sql/gold/010_dimensions.sql'),
 ('silver.visa_application','gold.fact_application','transformation/sql/gold/020_facts.sql'),
 ('silver.passport_application','gold.fact_application','transformation/sql/gold/020_facts.sql'),
 ('silver.permit_application','gold.fact_application','transformation/sql/gold/020_facts.sql'),
 ('silver.citizenship_case','gold.fact_application','transformation/sql/gold/020_facts.sql'),
 ('gold.dim_person','gold.fact_application','transformation/sql/gold/020_facts.sql'),
 ('silver.border_crossing','gold.fact_border_movement','transformation/sql/gold/020_facts.sql'),
 ('gold.dim_person','gold.fact_border_movement','transformation/sql/gold/020_facts.sql'),
 ('gold.dim_border_post','gold.fact_border_movement','transformation/sql/gold/020_facts.sql'),
 ('silver.payment','gold.fact_revenue','transformation/sql/gold/020_facts.sql'),
 ('silver.api_flight','gold.fact_flight_movement','transformation/sql/gold/020_facts.sql'),
 ('gold.fact_application','mart_ops.mv_application_monthly','ops.refresh_marts()'),
 ('gold.fact_application','mart_ops.mv_processing_time_monthly','ops.refresh_marts()'),
 ('gold.fact_border_movement','mart_border.mv_movement_daily','ops.refresh_marts()'),
 ('gold.fact_border_movement','mart_border.mv_movement_monthly_nationality','ops.refresh_marts()'),
 ('gold.fact_border_movement','mart_border.mv_hourly_profile','ops.refresh_marts()'),
 ('gold.fact_flight_movement','mart_border.mv_flight_daily','ops.refresh_marts()'),
 ('gold.fact_revenue','mart_revenue.mv_revenue_daily','ops.refresh_marts()'),
 ('mart_ops.mv_application_monthly','mart_strategic.mv_monthly_indicator','ops.refresh_marts()'),
 ('mart_border.mv_movement_daily','mart_strategic.mv_monthly_indicator','ops.refresh_marts()'),
 ('mart_revenue.mv_revenue_daily','mart_strategic.mv_monthly_indicator','ops.refresh_marts()'),
 ('mart_ops.mv_application_monthly','mart_ops.application_monthly','view'),
 ('mart_border.mv_movement_daily','mart_border.movement_daily','view'),
 ('mart_border.mv_movement_monthly_nationality','mart_border.movement_by_nationality','view'),
 ('mart_revenue.mv_revenue_daily','mart_revenue.revenue_daily','view'),
 ('mart_strategic.mv_monthly_indicator','mart_strategic.kpi_summary','view'),
 ('mart_ops.application_monthly','metric:applications_received','semantic.metric'),
 ('mart_ops.application_monthly','metric:approval_rate','semantic.metric'),
 ('mart_ops.application_monthly','metric:avg_processing_days','semantic.metric'),
 ('mart_border.movement_daily','metric:movements','semantic.metric'),
 ('mart_revenue.revenue_daily','metric:revenue_usd','semantic.metric'),
 ('metric:applications_received','dashboard:executive','frontend'),
 ('metric:movements','dashboard:executive','frontend'),
 ('metric:revenue_usd','dashboard:executive','frontend');

-- ---------------------------------------------------------------------------
-- Data quality rules. check_sql returns (total_count, failed_count).
-- ---------------------------------------------------------------------------
INSERT INTO ops.dq_rule (rule_code, dq_dimension, layer, target_table, description, check_sql, threshold_pct, severity, owner_role) VALUES
('DQ01_VISA_DOB_COMPLETE','completeness','silver','silver.visa_applicant',
 'Visa applicants have a date of birth (needed for age bands).',
 $q$SELECT count(*), count(*) FILTER (WHERE birth_date IS NULL) FROM silver.visa_applicant$q$, 97, 'warn', 'Visa & Permits steward'),
('DQ02_VISA_NATIONALITY_VALID','validity','bronze','bronze.visa_applicant',
 'Applicant nationality codes resolve to ISO 3166-1 (alpha-2/alpha-3 or a mapped variant).',
 $q$SELECT count(*), count(*) FILTER (WHERE silver.country(payload->>'nationality_code') IS NULL)
    FROM (SELECT DISTINCT ON (source_pk) payload FROM bronze.visa_applicant ORDER BY source_pk, bronze_id DESC) x$q$, 99, 'error', 'Visa & Permits steward'),
('DQ03_VISA_DECISION_SEQUENCE','consistency','silver','silver.quarantine',
 'Visa decisions are not timestamped before submission.',
 $q$SELECT (SELECT count(DISTINCT source_pk) FROM bronze.visa_application),
           (SELECT count(DISTINCT source_pk) FROM silver.quarantine
             WHERE entity = 'visa_application' AND NOT resolved AND 'decision_before_submission' = ANY(reasons))$q$, 99, 'error', 'Visa & Permits steward'),
('DQ04_VISA_FEE_ACCURACY','accuracy','silver','silver.visa_application',
 'The charged visa fee equals the reference fee valid on the submission date.',
 $q$SELECT count(*), count(*) FILTER (WHERE v.fee_amount IS DISTINCT FROM sc.fee_amount)
    FROM silver.visa_application v
    JOIN ref.service_category sc ON sc.category_code = v.category_code
     AND (v.submitted_at AT TIME ZONE 'Africa/Kigali')::date BETWEEN sc.effective_from AND sc.effective_to$q$, 98, 'warn', 'Finance steward'),
('DQ05_BORDER_DOUBLE_SCAN','uniqueness','silver','silver.border_crossing',
 'Border events are not double scans (same document, post and direction within 5 minutes).',
 $q$SELECT count(*), count(*) FILTER (WHERE duplicate_of IS NOT NULL) FROM silver.border_crossing$q$, 98, 'warn', 'Border Management steward'),
('DQ06_BORDER_TIMELINESS','timeliness','silver','silver.border_crossing',
 'Border events are recorded within 24 hours of occurring.',
 $q$SELECT count(*), count(*) FILTER (WHERE is_late_arrival) FROM silver.border_crossing$q$, 97, 'warn', 'Border Management steward'),
('DQ07_BORDER_POST_KNOWN','integrity','gold','gold.fact_border_movement',
 'Every movement references a known border post (not the Unknown member).',
 $q$SELECT count(*), count(*) FILTER (WHERE border_post_sk = -1) FROM gold.fact_border_movement$q$, 99.5, 'error', 'Border Management steward'),
('DQ08_APP_PERSON_RESOLVED','integrity','gold','gold.fact_application',
 'Applications are linked to a resolved (pseudonymous) person.',
 $q$SELECT count(*), count(*) FILTER (WHERE person_sk = -1) FROM gold.fact_application$q$, 99, 'error', 'Data Governance'),
('DQ09_PERMIT_VALIDITY_RANGE','validity','silver','silver.permit_application',
 'Permit validity end date is after its start date.',
 $q$SELECT count(*), count(*) FILTER (WHERE valid_to IS NOT NULL AND valid_from IS NOT NULL AND valid_to <= valid_from) FROM silver.permit_application$q$, 99.5, 'warn', 'Visa & Permits steward'),
('DQ10_PAYMENT_APPLICATION_LINK','consistency','silver','silver.payment',
 'Payments reference an application known to the warehouse.',
 -- Written as a hash anti-join. The earlier form, NOT EXISTS inside an aggregate FILTER, ran as a
 -- correlated SubPlan once per payment: about 18 min at 1M scale, against 0.6 s for this form
 -- (docs/database/query-execution.md §7).
 $q$SELECT count(*), count(*) FILTER (WHERE f.application_nk IS NULL)
    FROM silver.payment p
    LEFT JOIN (SELECT DISTINCT application_nk FROM gold.fact_application) f ON f.application_nk = p.application_ref
    WHERE p.application_ref IS NOT NULL$q$, 98, 'warn', 'Finance steward'),
('DQ11_MOVEMENT_EVENT_UNIQUE','uniqueness','gold','gold.fact_border_movement',
 'Each source event id appears at most once in the movement fact.',
 $q$SELECT count(*), count(*) - count(DISTINCT event_id) FROM gold.fact_border_movement$q$, 100, 'error', 'Data Governance'),
('DQ12_VISA_APPLICANT_RI','integrity','silver','silver.visa_application',
 'Every visa application references an accepted applicant record.',
 $q$SELECT count(*), count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM silver.visa_applicant a WHERE a.applicant_id = v.applicant_id))
    FROM silver.visa_application v$q$, 99, 'error', 'Visa & Permits steward'),
('DQ13_QUARANTINE_RATE','validity','silver','silver.quarantine',
 'Unresolved quarantined records stay below 2% of the distinct source records received.',
 $q$SELECT (SELECT sum(n) FROM (
             SELECT count(DISTINCT source_pk) n FROM bronze.visa_applicant UNION ALL
             SELECT count(DISTINCT source_pk) FROM bronze.visa_application UNION ALL
             SELECT count(DISTINCT source_pk) FROM bronze.permit_application UNION ALL
             SELECT count(DISTINCT source_pk) FROM bronze.border_crossing) t)::bigint,
           (SELECT count(DISTINCT (entity, source_pk)) FROM silver.quarantine WHERE NOT resolved)$q$, 98, 'warn', 'Data Governance'),
('DQ14_CITIZEN_SEX_COMPLETE','completeness','silver','silver.passport_citizen',
 'Citizens have a recognised sex code.',
 $q$SELECT count(*), count(*) FILTER (WHERE sex IS NULL) FROM silver.passport_citizen$q$, 99.5, 'info', 'Passport steward');
