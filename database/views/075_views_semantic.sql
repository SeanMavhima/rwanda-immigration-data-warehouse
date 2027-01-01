-- =============================================================================
-- RIDWIP: ANALYTICAL VIEWS AND SEMANTIC / METRICS LAYER
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Candidate fact structures delivered as views over the accumulating snapshot
-- (see docs/data-model/02-logical-physical-model.md for the justification)
-- ---------------------------------------------------------------------------
CREATE VIEW gold.v_fact_visa_application AS
SELECT f.* FROM gold.fact_application f JOIN gold.dim_service s USING (service_sk) WHERE s.service_code = 'VISA';

CREATE VIEW gold.v_fact_visa_decision AS
SELECT f.* FROM gold.fact_application f JOIN gold.dim_service s USING (service_sk)
WHERE s.service_code = 'VISA' AND f.is_decided;

CREATE VIEW gold.v_fact_passport_issuance AS
SELECT f.* FROM gold.fact_application f JOIN gold.dim_service s USING (service_sk)
WHERE s.service_code = 'PASSPORT' AND f.issued_date_key <> -1;

CREATE VIEW gold.v_fact_permit_issuance AS
SELECT f.* FROM gold.fact_application f JOIN gold.dim_service s USING (service_sk)
WHERE s.service_code IN ('RES_PERMIT','WORK_PERMIT') AND f.is_approved;

CREATE VIEW gold.v_fact_processing_time AS
SELECT f.application_sk, f.service_sk, f.service_category_sk, f.organisation_sk, f.channel_sk,
       f.submitted_date_key, f.decision_date_key, f.processing_days, f.within_charter_target
FROM gold.fact_application f WHERE f.is_decided;

-- ---------------------------------------------------------------------------
-- Semantic layer: governed metric definitions. The API composes SQL ONLY from
-- these whitelisted pieces (relation, measure, dimensions), with parameterised values.
-- ---------------------------------------------------------------------------
CREATE TABLE semantic.metric (
    metric_code     varchar(40) PRIMARY KEY,
    label           varchar(100) NOT NULL,
    description     text NOT NULL,
    unit            varchar(20) NOT NULL,
    relation        text NOT NULL,          -- mart view
    measure_sql     text NOT NULL,          -- aggregate expression over the relation
    time_column     text NOT NULL,
    dimensions      text[] NOT NULL,        -- allowed GROUP BY columns
    owner_role      varchar(60) NOT NULL,
    is_additive     boolean NOT NULL DEFAULT true,
    certified       boolean NOT NULL DEFAULT false
);

INSERT INTO semantic.metric VALUES
 ('applications_received','Applications received','Count of applications submitted in the period (all services).','count',
  'mart_ops.application_monthly','sum(received)','month_start','{service_code,category_code,channel_code,org_code}','Operations',true,true),
 ('applications_decided','Applications decided','Applications (by submission month) with a final decision.','count',
  'mart_ops.application_monthly','sum(decided)','month_start','{service_code,category_code,channel_code,org_code}','Operations',true,true),
 ('applications_approved','Applications approved','Applications approved (including issued).','count',
  'mart_ops.application_monthly','sum(approved)','month_start','{service_code,category_code,channel_code,org_code}','Operations',true,true),
 ('applications_rejected','Applications rejected','Applications rejected.','count',
  'mart_ops.application_monthly','sum(rejected)','month_start','{service_code,category_code,channel_code,org_code}','Operations',true,true),
 ('applications_pending','Applications pending','Applications without a final decision (as of the last load).','count',
  'mart_ops.application_monthly','sum(pending)','month_start','{service_code,category_code,channel_code,org_code}','Operations',true,true),
 ('approval_rate','Approval rate','Approved ÷ decided × 100.','percent',
  'mart_ops.application_monthly','round(100.0*sum(approved)/nullif(sum(decided),0),1)','month_start','{service_code,category_code,channel_code,org_code}','Operations',false,true),
 ('avg_processing_days','Average processing time','Mean days from submission to decision (decided applications).','days',
  'mart_ops.application_monthly','round(sum(total_processing_days)/nullif(sum(decided),0),2)','month_start','{service_code,category_code,channel_code,org_code}','Operations',false,true),
 ('pct_within_target','Within service-charter target','Decided applications meeting the (illustrative) charter target, %.','percent',
  'mart_ops.application_monthly','round(100.0*sum(within_target)/nullif(sum(decided),0),1)','month_start','{service_code,category_code,channel_code,org_code}','Operations',false,true),
 ('fees_usd','Application fees (USD)','Fees attached to applications, converted to USD at illustrative rates.','USD',
  'mart_ops.application_monthly','round(sum(fees_usd),2)','month_start','{service_code,category_code,channel_code,org_code}','Finance',true,false),
 ('movements','Border movements','Validated, de-duplicated entries and exits.','count',
  'mart_border.movement_daily','sum(movements)','movement_date','{post_code,post_type,direction,transport_mode,nationality_group}','Border Management',true,true),
 ('late_arrivals','Late-arriving movement records','Movements recorded more than 24h after they occurred.','count',
  'mart_border.movement_daily','sum(late_arrivals)','movement_date','{post_code,post_type,direction,transport_mode}','Border Management',true,false),
 ('revenue_usd','Revenue (USD)','Net collected payments in USD (reversals negative).','USD',
  'mart_revenue.revenue_daily','round(sum(amount_usd),2)','revenue_date','{service_code,channel_code}','Finance',true,true),
 ('revenue_rwf','Revenue (RWF)','Net collected payments in RWF.','RWF',
  'mart_revenue.revenue_daily','round(sum(amount_rwf),0)','revenue_date','{service_code,channel_code}','Finance',true,true),
 ('flight_passengers','Air passengers (API aggregates)','Passengers on scheduled flights from NPIU aggregates.','count',
  'mart_border.flight_daily','sum(passengers)','flight_date','{direction}','NPIU',true,false);
