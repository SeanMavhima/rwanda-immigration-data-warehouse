-- =============================================================================
-- GOLD 010: CONFORMED DIMENSIONS
-- Reference-driven dimensions: MERGE-style upserts (SCD1), or one row per
-- effective-dated reference version (SCD2). dim_person: mixed SCD 0/1/2/3.
-- =============================================================================

INSERT INTO gold.dim_geography (district_code, district_name, province_name)
SELECT district_code, district_name, province_name FROM ref.geography
ON CONFLICT (district_code) DO UPDATE SET district_name = EXCLUDED.district_name, province_name = EXCLUDED.province_name;

INSERT INTO gold.dim_country (iso3, country_name, region, subregion, is_eac, is_special, nationality_group, iso_numeric)
SELECT iso3, name, region, subregion, is_eac, is_special,
       CASE WHEN iso3 = 'RWA' THEN 'Rwandan' WHEN is_special THEN 'Special' WHEN is_eac THEN 'EAC partner'
            WHEN region = 'Africa' THEN 'Other Africa' ELSE 'Rest of world' END, iso_numeric
FROM ref.country
ON CONFLICT (iso3) DO UPDATE SET country_name = EXCLUDED.country_name, region = EXCLUDED.region,
  subregion = EXCLUDED.subregion, is_eac = EXCLUDED.is_eac, is_special = EXCLUDED.is_special,
  nationality_group = EXCLUDED.nationality_group, iso_numeric = EXCLUDED.iso_numeric;

-- ---------------------------------------------------------------------------
-- dim_organisation: walk the ragged hierarchy (HQ > network > region > office) and store it
-- flattened (fixed levels 1-4) plus the full ancestor list used by hierarchy-aware RLS.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE _org ON COMMIT DROP AS
WITH RECURSIVE h AS (
  SELECT o.org_code, 1 AS lvl, ARRAY[o.org_code::text] AS codes, ARRAY[o.org_name::text] AS names
  FROM ref.org_unit o WHERE o.parent_org IS NULL
  UNION ALL
  SELECT o.org_code, h.lvl + 1, h.codes || o.org_code::text, h.names || o.org_name::text
  FROM ref.org_unit o JOIN h ON o.parent_org = h.org_code
)
SELECT o.*, h.lvl, h.codes, h.names,
       coalesce(h.codes[2], 'HQ') AS network_code, coalesce(h.names[2], 'Headquarters') AS network_name,
       coalesce(h.codes[3], h.codes[2], 'HQ') AS region_code, coalesce(h.names[3], h.names[2], 'Headquarters') AS region_name,
       (SELECT r.region_type FROM ref.org_unit r WHERE r.org_code = coalesce(h.codes[3], h.codes[2])) AS lvl3_type
FROM ref.org_unit o JOIN h USING (org_code);

INSERT INTO gold.dim_organisation (org_code, org_name, org_type, parent_org_code, geography_sk, level_num, network_code,
       network_name, region_code, region_name, region_type, country_sk, city, latitude, longitude, timezone, currency,
       mission_type, closed_on, is_active, is_overseas, hierarchy_path, ancestor_codes,
       opened_on, supervising_org_code, source_code, evidence)
SELECT o.org_code, o.org_name, o.org_type, o.parent_org, coalesce(g.geography_sk, -1), o.lvl, o.network_code,
       o.network_name, o.region_code, o.region_name, o.lvl3_type, coalesce(c.country_sk, -1), o.city, o.latitude,
       o.longitude, o.timezone, o.currency, o.mission_type, o.closed_on, (o.closed_on IS NULL OR o.closed_on > current_date)
                          AND (o.opened_on IS NULL OR o.opened_on <= current_date),
       o.network_code = 'NET-OVS', array_to_string(o.names, ' > '), o.codes,
       o.opened_on, o.supervising_org, o.source_code, rs.evidence
FROM _org o
LEFT JOIN ref.reference_source rs ON rs.source_code = o.source_code
LEFT JOIN gold.dim_geography g ON g.district_code = o.district_code
LEFT JOIN gold.dim_country c   ON c.iso3 = o.country_iso3
ON CONFLICT (org_code) DO UPDATE SET org_name = EXCLUDED.org_name, org_type = EXCLUDED.org_type,
  parent_org_code = EXCLUDED.parent_org_code, geography_sk = EXCLUDED.geography_sk, level_num = EXCLUDED.level_num,
  network_code = EXCLUDED.network_code, network_name = EXCLUDED.network_name, region_code = EXCLUDED.region_code,
  region_name = EXCLUDED.region_name, region_type = EXCLUDED.region_type, country_sk = EXCLUDED.country_sk,
  city = EXCLUDED.city, latitude = EXCLUDED.latitude, longitude = EXCLUDED.longitude, timezone = EXCLUDED.timezone,
  currency = EXCLUDED.currency, mission_type = EXCLUDED.mission_type, closed_on = EXCLUDED.closed_on,
  is_active = EXCLUDED.is_active, is_overseas = EXCLUDED.is_overseas, hierarchy_path = EXCLUDED.hierarchy_path,
  ancestor_codes = EXCLUDED.ancestor_codes, opened_on = EXCLUDED.opened_on,
  supervising_org_code = EXCLUDED.supervising_org_code, source_code = EXCLUDED.source_code, evidence = EXCLUDED.evidence;

-- Closure bridge: every (ancestor, descendant) pair, rebuilt from the current hierarchy.
TRUNCATE gold.bridge_org_hierarchy;
INSERT INTO gold.bridge_org_hierarchy (ancestor_sk, descendant_sk, distance, is_leaf)
SELECT a.organisation_sk, d.organisation_sk, d.level_num - a.level_num,
       NOT EXISTS (SELECT 1 FROM ref.org_unit c WHERE c.parent_org = d.org_code)
FROM gold.dim_organisation d
CROSS JOIN LATERAL unnest(d.ancestor_codes) AS anc(code)
JOIN gold.dim_organisation a ON a.org_code = anc.code
WHERE d.organisation_sk > 0;

INSERT INTO gold.dim_border_post (post_code, post_name, post_type, is_one_stop, neighbour_country_sk, geography_sk,
                                  organisation_sk, valid_from, valid_to, is_current, operational_status, sector_code,
                                  latitude, longitude)
SELECT b.post_code, b.post_name, b.post_type, b.is_one_stop, coalesce(c.country_sk, -1), coalesce(g.geography_sk, -1),
       coalesce(o.organisation_sk, -1), b.effective_from, b.effective_to, b.effective_to = '9999-12-31',
       b.operational_status, b.sector_code, b.latitude, b.longitude
FROM ref.border_post b
LEFT JOIN gold.dim_country c      ON c.iso3 = b.neighbour_iso3
LEFT JOIN gold.dim_geography g    ON g.district_code = b.district_code
LEFT JOIN gold.dim_organisation o ON o.org_code = b.post_code
ON CONFLICT (post_code, valid_from) DO UPDATE SET post_name = EXCLUDED.post_name, post_type = EXCLUDED.post_type,
  is_one_stop = EXCLUDED.is_one_stop, neighbour_country_sk = EXCLUDED.neighbour_country_sk,
  geography_sk = EXCLUDED.geography_sk, organisation_sk = EXCLUDED.organisation_sk,
  valid_to = EXCLUDED.valid_to, is_current = EXCLUDED.is_current, operational_status = EXCLUDED.operational_status,
  sector_code = EXCLUDED.sector_code, latitude = EXCLUDED.latitude, longitude = EXCLUDED.longitude;

INSERT INTO gold.dim_service (service_code, service_name, service_group, charter_target_days)
SELECT service_code, service_name, service_group, charter_target_days FROM ref.service
ON CONFLICT (service_code) DO UPDATE SET service_name = EXCLUDED.service_name, service_group = EXCLUDED.service_group,
  charter_target_days = EXCLUDED.charter_target_days;

INSERT INTO gold.dim_service_category (category_code, category_name, service_code, fee_amount, fee_currency,
                                       valid_from, valid_to, is_current)
SELECT category_code, category_name, service_code, fee_amount, fee_currency, effective_from, effective_to,
       effective_to = '9999-12-31'
FROM ref.service_category
ON CONFLICT (category_code, valid_from) DO UPDATE SET category_name = EXCLUDED.category_name,
  fee_amount = EXCLUDED.fee_amount, fee_currency = EXCLUDED.fee_currency, valid_to = EXCLUDED.valid_to,
  is_current = EXCLUDED.is_current;

INSERT INTO gold.dim_application_status (status_code, status_name, stage, outcome, sort_order)
SELECT status_code, status_name, stage, outcome, sort_order FROM ref.application_status
ON CONFLICT (status_code) DO UPDATE SET status_name = EXCLUDED.status_name, stage = EXCLUDED.stage,
  outcome = EXCLUDED.outcome, sort_order = EXCLUDED.sort_order;

INSERT INTO gold.dim_document_type (doc_type_code, doc_type_name, is_mrtd)
SELECT doc_type_code, doc_type_name, is_mrtd FROM ref.document_type
ON CONFLICT (doc_type_code) DO UPDATE SET doc_type_name = EXCLUDED.doc_type_name, is_mrtd = EXCLUDED.is_mrtd;

-- ---------------------------------------------------------------------------
-- dim_person (pseudonymous). Only persons whose golden record changed in this run.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE _p ON COMMIT DROP AS
SELECT p.person_pid,
       extract(year FROM p.birth_date)::smallint AS birth_year,
       p.sex,
       coalesce(c.country_sk, -1)                AS nationality_country_sk,
       coalesce(p.nationality_iso3 = 'RWA', false) AS is_rwandan,
       cardinality(p.source_systems)::smallint   AS source_system_count,
       md5(coalesce(p.nationality_iso3, ''))     AS scd2_hash          -- Type 2 attribute(s) only
FROM silver.person p
LEFT JOIN gold.dim_country c ON c.iso3 = p.nationality_iso3
WHERE p.updated_run = current_setting('ridwip.run_id')::bigint;

-- SCD Type 1: corrections overwrite every version.
UPDATE gold.dim_person d SET sex_code = p.sex
FROM _p p WHERE d.person_pid = p.person_pid AND d.sex_code IS DISTINCT FROM p.sex;

UPDATE gold.dim_person d SET source_system_count = p.source_system_count
FROM _p p WHERE d.person_pid = p.person_pid AND d.is_current AND d.source_system_count <> p.source_system_count;

-- SCD Type 2 (+ Type 3 "previous" column): expire the current version and insert the new one.
WITH run AS (SELECT started_at FROM ops.etl_run WHERE run_id = current_setting('ridwip.run_id')::bigint),
expired AS (
  UPDATE gold.dim_person d
  SET valid_to = (SELECT started_at FROM run), is_current = false
  FROM _p p
  WHERE d.person_pid = p.person_pid AND d.is_current AND d.attr_hash <> p.scd2_hash
  RETURNING d.person_pid, d.nationality_country_sk AS old_nat, d.birth_year AS original_birth_year
)
INSERT INTO gold.dim_person (person_pid, birth_year, sex_code, nationality_country_sk, previous_nationality_sk,
                             is_rwandan, source_system_count, valid_from, valid_to, is_current, attr_hash, etl_run_id)
SELECT p.person_pid,
       coalesce(e.original_birth_year, p.birth_year),          -- SCD Type 0: keep the original value
       p.sex, p.nationality_country_sk, e.old_nat, p.is_rwandan, p.source_system_count,
       (SELECT started_at FROM run), '9999-12-31', true, p.scd2_hash, current_setting('ridwip.run_id')::bigint
FROM _p p JOIN expired e ON e.person_pid = p.person_pid;

-- New persons: the first version is valid from the beginning of time, so historical facts resolve.
INSERT INTO gold.dim_person (person_pid, birth_year, sex_code, nationality_country_sk, previous_nationality_sk,
                             is_rwandan, source_system_count, valid_from, valid_to, is_current, attr_hash, etl_run_id)
SELECT p.person_pid, p.birth_year, p.sex, p.nationality_country_sk, NULL, p.is_rwandan, p.source_system_count,
       '1900-01-01', '9999-12-31', true, p.scd2_hash, current_setting('ridwip.run_id')::bigint
FROM _p p
WHERE NOT EXISTS (SELECT 1 FROM gold.dim_person d WHERE d.person_pid = p.person_pid);

-- Bridge person <-> nationality: rebuilt from the current versions (small, derived, idempotent).
TRUNCATE gold.bridge_person_nationality;
INSERT INTO gold.bridge_person_nationality (person_sk, nationality_sk, nationality_role, allocation_weight, etl_run_id)
SELECT person_sk, nationality_country_sk, 'CURRENT', 1, current_setting('ridwip.run_id')::bigint
FROM gold.dim_person WHERE is_current AND person_sk > 0
UNION ALL
SELECT person_sk, previous_nationality_sk, 'PREVIOUS', 1, current_setting('ridwip.run_id')::bigint
FROM gold.dim_person
WHERE is_current AND person_sk > 0 AND previous_nationality_sk IS NOT NULL
  AND previous_nationality_sk <> nationality_country_sk;
