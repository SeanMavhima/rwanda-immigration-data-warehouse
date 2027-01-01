-- =============================================================================
-- SILVER 030: ENTITY RESOLUTION AND GOLDEN RECORD
-- -----------------------------------------------------------------------------
-- Deterministic matching on keyed tokens (no clear-text identifiers are used):
--   DOC    HMAC(issuing country : document number)  visa, permit, passport (issued), border
--   NID    HMAC('NID:' national id)                  passport system; border (Rwandan ID-card crossings)
--   NMDOB  sha256(name token | birth date)           visa, permit, passport (needs DOB)
-- Records sharing any token belong to one person (connected components through
-- iterative label propagation). person_uid is STABLE across runs: a component
-- keeps the smallest existing uid, and merges of previously separate persons
-- are logged in silver.person_merge_log.
-- Limitations (documented): no probabilistic or fuzzy matching. A traveller who
-- uses an ID card at land borders and a passport elsewhere stays two persons
-- unless another token links them. Precision and recall are measured against
-- synthetic ground truth in tests/pipeline/test_pipeline_end_to_end.py.
-- =============================================================================

TRUNCATE silver.identity_token;

INSERT INTO silver.identity_token (source_system, source_person_id, token_type, token)
SELECT DISTINCT * FROM (
  SELECT 'visa', applicant_id::text, 'DOC', doc_token FROM silver.visa_applicant WHERE doc_token IS NOT NULL
  UNION ALL
  SELECT 'visa', applicant_id::text, 'NMDOB', encode(sha256(convert_to(name_token || '|' || birth_date, 'UTF8')), 'hex')
    FROM silver.visa_applicant WHERE name_token IS NOT NULL AND birth_date IS NOT NULL
  UNION ALL
  SELECT 'permit', resident_id::text, 'DOC', doc_token FROM silver.permit_resident WHERE doc_token IS NOT NULL
  UNION ALL
  SELECT 'permit', resident_id::text, 'NMDOB', encode(sha256(convert_to(name_token || '|' || birth_date, 'UTF8')), 'hex')
    FROM silver.permit_resident WHERE name_token IS NOT NULL AND birth_date IS NOT NULL
  UNION ALL
  SELECT 'passport', citizen_id::text, 'NID', nid_token FROM silver.passport_citizen
  UNION ALL
  SELECT 'passport', citizen_id::text, 'NMDOB', encode(sha256(convert_to(name_token || '|' || birth_date, 'UTF8')), 'hex')
    FROM silver.passport_citizen WHERE name_token IS NOT NULL AND birth_date IS NOT NULL
  UNION ALL
  SELECT 'passport', citizen_id::text, 'DOC', passport_token FROM silver.passport_application WHERE passport_token IS NOT NULL
  UNION ALL
  SELECT DISTINCT 'border', doc_token, 'DOC', doc_token FROM silver.border_crossing
  UNION ALL
  SELECT DISTINCT 'border', doc_token, 'NID', nid_token FROM silver.border_crossing WHERE nid_token IS NOT NULL
) t (source_system, source_person_id, token_type, token);

DO $$
DECLARE
  v_run      bigint := current_setting('ridwip.run_id')::bigint;
  v_changed  bigint;
  v_iter     int := 0;
  c_new      constant bigint := 1000000000000000;   -- labels for nodes without a uid yet
BEGIN
  CREATE TEMP TABLE _node ON COMMIT DROP AS
  SELECT n.source_system, n.source_person_id,
         coalesce(x.person_uid, c_new + row_number() OVER (ORDER BY n.source_system, n.source_person_id)) AS label
  FROM (SELECT DISTINCT source_system, source_person_id FROM silver.identity_token) n
  LEFT JOIN silver.person_xref x USING (source_system, source_person_id);
  ALTER TABLE _node ADD PRIMARY KEY (source_system, source_person_id);
  ANALYZE _node;

  LOOP
    v_iter := v_iter + 1;
    CREATE TEMP TABLE _tok_label ON COMMIT DROP AS
      SELECT t.token, min(n.label) AS label
      FROM silver.identity_token t JOIN _node n USING (source_system, source_person_id)
      GROUP BY t.token;
    UPDATE _node n SET label = m.label
    FROM (SELECT t.source_system, t.source_person_id, min(tl.label) AS label
          FROM silver.identity_token t JOIN _tok_label tl USING (token)
          GROUP BY 1, 2) m
    WHERE n.source_system = m.source_system AND n.source_person_id = m.source_person_id AND m.label < n.label;
    GET DIAGNOSTICS v_changed = ROW_COUNT;
    DROP TABLE _tok_label;
    EXIT WHEN v_changed = 0 OR v_iter >= 50;
  END LOOP;
  RAISE NOTICE 'entity resolution converged after % iteration(s)', v_iter;

  -- One uid per component: the existing smallest uid, or a new one.
  CREATE TEMP TABLE _comp ON COMMIT DROP AS
  SELECT label, CASE WHEN label < c_new THEN label ELSE nextval('silver.person_uid_seq') END AS person_uid
  FROM (SELECT DISTINCT label FROM _node) l;

  -- Previously distinct persons that are now linked: log the merge.
  INSERT INTO silver.person_merge_log (merged_uid, survivor_uid, run_id)
  SELECT DISTINCT x.person_uid, c.person_uid, v_run
  FROM _node n JOIN _comp c USING (label)
  JOIN silver.person_xref x USING (source_system, source_person_id)
  WHERE x.person_uid <> c.person_uid;

  INSERT INTO silver.person_xref AS t (source_system, source_person_id, person_uid, first_seen_run, last_assigned_run)
  SELECT n.source_system, n.source_person_id, c.person_uid, v_run, v_run
  FROM _node n JOIN _comp c USING (label)
  ON CONFLICT (source_system, source_person_id) DO UPDATE
    SET person_uid = EXCLUDED.person_uid, last_assigned_run = v_run
    WHERE t.person_uid <> EXCLUDED.person_uid;

  DELETE FROM silver.person p USING silver.person_merge_log m
  WHERE m.run_id = v_run AND p.person_uid = m.merged_uid;
END $$;

-- ---------------------------------------------------------------------------
-- Golden record with survivorship: passport (1) > permit (2) > visa (3) > border (4),
-- and the most recent value within a source.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE _attr ON COMMIT DROP AS
SELECT x.person_uid, a.*
FROM (
  SELECT 'passport'::text AS src, citizen_id::text AS sid, 1 AS prio, sex, birth_date, 'RWA'::char(3) AS nat, source_updated_at AS ts
    FROM silver.passport_citizen
  UNION ALL
  SELECT 'permit', resident_id::text, 2, sex, birth_date, nationality_iso3, source_updated_at FROM silver.permit_resident
  UNION ALL
  SELECT 'visa', applicant_id::text, 3, sex, birth_date, nationality_iso3, source_updated_at FROM silver.visa_applicant
  UNION ALL
  (SELECT DISTINCT ON (doc_token) 'border', doc_token, 4, sex, birth_date, nationality_iso3, event_ts
     FROM silver.border_crossing ORDER BY doc_token, event_ts DESC)
) a (src, sid, prio, sex, birth_date, nat, ts)
JOIN silver.person_xref x ON x.source_system = a.src AND x.source_person_id = a.sid;

CREATE TEMP TABLE _golden ON COMMIT DROP AS
SELECT person_uid,
       (array_agg(sex ORDER BY prio, ts DESC) FILTER (WHERE sex IS NOT NULL))[1]               AS sex,
       (array_agg(birth_date ORDER BY prio, ts DESC) FILTER (WHERE birth_date IS NOT NULL))[1] AS birth_date,
       (array_agg(nat ORDER BY prio, ts DESC) FILTER (WHERE nat IS NOT NULL))[1]               AS nationality_iso3,
       array_agg(DISTINCT src ORDER BY src)                                                    AS source_systems
FROM _attr GROUP BY person_uid;

INSERT INTO silver.person AS t (person_uid, person_pid, sex, birth_date, nationality_iso3, source_systems, attr_hash, updated_run)
SELECT person_uid,
       'P-' || left(encode(public.hmac(person_uid::text, current_setting('ridwip.pepper') || ':pid', 'sha256'), 'hex'), 20),
       sex, birth_date, nationality_iso3, source_systems,
       md5(concat_ws('|', sex, birth_date, nationality_iso3, array_to_string(source_systems, ','))),
       current_setting('ridwip.run_id')::bigint
FROM _golden
ON CONFLICT (person_uid) DO UPDATE SET
  sex = EXCLUDED.sex, birth_date = EXCLUDED.birth_date, nationality_iso3 = EXCLUDED.nationality_iso3,
  source_systems = EXCLUDED.source_systems, attr_hash = EXCLUDED.attr_hash, updated_run = EXCLUDED.updated_run
WHERE t.attr_hash <> EXCLUDED.attr_hash;
