-- =============================================================================
-- RIDWIP: INDEXING AND REFERENTIAL INTEGRITY STRATEGY
-- -----------------------------------------------------------------------------
-- Principles
--  * Facts: B-tree on the FKs most used for filtering (date first, then the
--    common slicers). Composite (date_key, X) indexes serve range + filter queries.
--  * Partitioned facts: indexes are created on the parent and cascade to every
--    partition, so the planner can combine partition pruning with index scans.
--  * BRIN on append-ordered timestamps: tiny indexes for very large tables.
--  * No indexes on low-selectivity booleans; partial indexes instead.
-- =============================================================================

-- fact_application
CREATE INDEX fact_app_submitted_ix  ON gold.fact_application (submitted_date_key, service_sk);
CREATE INDEX fact_app_decision_ix   ON gold.fact_application (decision_date_key) WHERE is_decided;
CREATE INDEX fact_app_org_ix        ON gold.fact_application (organisation_sk);
CREATE INDEX fact_app_person_ix     ON gold.fact_application (person_sk);
CREATE INDEX fact_app_pending_ix    ON gold.fact_application (service_sk, submitted_date_key) WHERE NOT is_decided;

-- fact_border_movement (cascades to partitions)
CREATE INDEX fact_bm_post_date_ix   ON gold.fact_border_movement (border_post_sk, date_key);
CREATE INDEX fact_bm_nat_date_ix    ON gold.fact_border_movement (nationality_sk, date_key);
CREATE INDEX fact_bm_person_ix      ON gold.fact_border_movement (person_sk);
CREATE INDEX fact_bm_date_brin      ON gold.fact_border_movement USING brin (movement_date);

ALTER TABLE gold.fact_border_movement
  ADD CONSTRAINT fact_bm_date_fk     FOREIGN KEY (date_key)            REFERENCES gold.dim_date(date_key),
  ADD CONSTRAINT fact_bm_time_fk     FOREIGN KEY (time_key)            REFERENCES gold.dim_time(time_key),
  ADD CONSTRAINT fact_bm_post_fk     FOREIGN KEY (border_post_sk)      REFERENCES gold.dim_border_post(border_post_sk),
  ADD CONSTRAINT fact_bm_org_fk      FOREIGN KEY (organisation_sk)     REFERENCES gold.dim_organisation(organisation_sk),
  ADD CONSTRAINT fact_bm_person_fk   FOREIGN KEY (person_sk)           REFERENCES gold.dim_person(person_sk),
  ADD CONSTRAINT fact_bm_nat_fk      FOREIGN KEY (nationality_sk)      REFERENCES gold.dim_country(country_sk),
  ADD CONSTRAINT fact_bm_doc_fk      FOREIGN KEY (document_type_sk)    REFERENCES gold.dim_document_type(document_type_sk),
  ADD CONSTRAINT fact_bm_profile_fk  FOREIGN KEY (movement_profile_sk) REFERENCES gold.dim_movement_profile(movement_profile_sk),
  ADD CONSTRAINT fact_bm_age_fk      FOREIGN KEY (age_band_sk)         REFERENCES gold.dim_age_band(age_band_sk);

-- fact_revenue
CREATE INDEX fact_rev_date_ix ON gold.fact_revenue (date_key, service_sk);

-- fact_flight_movement
CREATE INDEX fact_flt_date_ix ON gold.fact_flight_movement (date_key);

-- dimension lookups used by the loaders
CREATE INDEX dim_service_category_lookup_ix ON gold.dim_service_category (category_code, valid_from, valid_to);
CREATE INDEX dim_border_post_lookup_ix      ON gold.dim_border_post (post_code, valid_from, valid_to);
