-- =============================================================================
-- SILVER 020: BORDER CROSSINGS: validate, standardise, de-duplicate
-- -----------------------------------------------------------------------------
-- * Unknown post codes are NOT rejected. They flow to Gold with the Unknown
--   border-post member (late-arriving dimension) and are measured by DQ07.
-- * Late-arriving records (recorded > 24h after the event) are accepted and
--   flagged. Gold places them in the correct historical partition.
-- * De-duplication of double scans: a crossing with the same document, post and
--   direction within 5 minutes of an earlier crossing is marked duplicate_of
--   and excluded from Gold. The record itself is kept for audit.
-- =============================================================================

CREATE TEMP TABLE _bc_src ON COMMIT DROP AS
SELECT DISTINCT ON (source_pk) bronze_id, source_pk, payload AS p
FROM bronze.border_crossing WHERE bronze_id > ops.get_wm('silver:border_crossing')
ORDER BY source_pk, bronze_id DESC;

CREATE TEMP TABLE _bc ON COMMIT DROP AS
SELECT s.*, array_remove(ARRAY[
         CASE WHEN nationality_iso3 IS NULL THEN 'invalid_nationality' END,
         CASE WHEN doc_token IS NULL THEN 'missing_document_number' END,
         CASE WHEN direction NOT IN ('IN','OUT') THEN 'invalid_direction' END,
         CASE WHEN transport_mode NOT IN ('AIR','ROAD','FOOT','LAKE') THEN 'invalid_transport_mode' END,
         CASE WHEN event_ts > recorded_at + interval '5 minutes' THEN 'event_after_recording' END], NULL) AS reasons
FROM (
  SELECT bronze_id, source_pk,
         (p->>'event_id')::uuid                                  AS event_id,
         upper(trim(p->>'post_code'))                            AS post_code,
         upper(trim(p->>'direction'))                            AS direction,
         (p->>'event_ts')::timestamptz                           AS event_ts,
         upper(trim(p->>'doc_type'))                             AS doc_type,
         silver.doc_tok(silver.country(p->>'doc_country'), p->>'doc_number') AS doc_token,
         CASE WHEN upper(trim(p->>'doc_type')) = 'ID' AND silver.country(p->>'doc_country') = 'RWA'
              THEN silver.tok('NID:' || silver.norm_id(p->>'doc_number')) END AS nid_token,
         silver.country(p->>'doc_country')                       AS doc_country,
         silver.country(p->>'nationality')                       AS nationality_iso3,
         (p->>'traveller_dob')::date                             AS birth_date,
         silver.code('border_sys','sex', p->>'traveller_sex')::char(1) AS sex,
         upper(trim(p->>'transport_mode'))                       AS transport_mode,
         (p->>'created_at')::timestamptz                         AS recorded_at
  FROM _bc_src) s;

INSERT INTO silver.quarantine (etl_run_id, entity, source_pk, bronze_id, reasons)
SELECT current_setting('ridwip.run_id')::bigint, 'border_crossing', source_pk, bronze_id, reasons
FROM _bc WHERE cardinality(reasons) > 0;

-- Crossing events are immutable facts: a re-delivered event id is ignored.
INSERT INTO silver.border_crossing (event_id, post_code, direction, event_ts, event_local_date, doc_type, doc_token,
       nid_token, doc_country, nationality_iso3, birth_date, sex, transport_mode, recorded_at, is_late_arrival, bronze_id, etl_run_id)
SELECT event_id, post_code, direction, event_ts, (event_ts AT TIME ZONE 'Africa/Kigali')::date, doc_type, doc_token,
       nid_token, doc_country, nationality_iso3, birth_date, sex, transport_mode, recorded_at,
       (recorded_at - event_ts) > interval '24 hours', bronze_id, current_setting('ridwip.run_id')::bigint
FROM _bc WHERE cardinality(reasons) = 0
ON CONFLICT (event_id) DO NOTHING;

-- Double-scan detection for rows loaded in this run.
WITH dup AS (
  SELECT d.event_id,
         (SELECT e.event_id FROM silver.border_crossing e
          WHERE e.doc_token = d.doc_token AND e.post_code = d.post_code AND e.direction = d.direction
            AND e.event_ts BETWEEN d.event_ts - interval '5 minutes' AND d.event_ts
            AND (e.event_ts < d.event_ts OR e.event_id < d.event_id)
            AND e.duplicate_of IS NULL AND e.event_id <> d.event_id
          ORDER BY e.event_ts LIMIT 1) AS original_id
  FROM silver.border_crossing d
  WHERE d.etl_run_id = current_setting('ridwip.run_id')::bigint AND d.duplicate_of IS NULL
)
UPDATE silver.border_crossing b SET duplicate_of = dup.original_id
FROM dup WHERE b.event_id = dup.event_id AND dup.original_id IS NOT NULL;

SELECT ops.set_wm('silver:border_crossing', (SELECT max(bronze_id) FROM _bc_src)) WHERE EXISTS (SELECT 1 FROM _bc_src);
