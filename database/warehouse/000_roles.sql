-- =============================================================================
-- RIDWIP: CLUSTER ROLES (run as a superuser / DBA)
-- Least-privilege role model. Group roles are NOLOGIN; only service accounts log in.
-- Human users authenticate to the application (MFA). The API service then
-- assumes the mapped group role per request with SET LOCAL ROLE, so database
-- privileges, not only application code, enforce access.
-- Passwords are supplied by the migration runner from environment variables
-- (placeholders :'etl_password' etc. are substituted by database/migrate.py).
-- =============================================================================

DO $$
DECLARE r text;
BEGIN
  FOREACH r IN ARRAY ARRAY[
      'ridwip_owner',      -- owns all warehouse objects; never used interactively
      'ridwip_analyst',    -- Gold (except restricted columns) + marts + catalogue
      'ridwip_viewer',     -- marts (aggregated, suppressed) only
      'ridwip_steward',    -- governance catalogue, DQ results, marts
      'ridwip_auditor',    -- audit and operational logs only, no business data
      'ridwip_dpo',        -- re-identification vault (silver.person_xref) for data subject rights
      'ridwip_query_ro'    -- query explorer: SELECT on marts and approved Gold views
  ] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('CREATE ROLE %I NOLOGIN', r);
    END IF;
  END LOOP;

  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ridwip_etl') THEN
    CREATE ROLE ridwip_etl LOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ridwip_api') THEN
    CREATE ROLE ridwip_api LOGIN;
  END IF;
END $$;

-- ETL must see and maintain every row regardless of organisational RLS scope.
ALTER ROLE ridwip_etl BYPASSRLS;
ALTER ROLE ridwip_etl PASSWORD :'etl_password';
ALTER ROLE ridwip_api PASSWORD :'api_password';
ALTER ROLE ridwip_api NOBYPASSRLS;

-- Per-role safety limits (defence in depth on top of application timeouts).
ALTER ROLE ridwip_query_ro SET statement_timeout = '15s';
ALTER ROLE ridwip_query_ro SET default_transaction_read_only = on;
ALTER ROLE ridwip_viewer   SET statement_timeout = '30s';
ALTER ROLE ridwip_analyst  SET statement_timeout = '60s';
ALTER ROLE ridwip_api      SET statement_timeout = '60s';
ALTER ROLE ridwip_api      SET idle_in_transaction_session_timeout = '30s';

-- The API service may ASSUME these roles (SET ROLE) but does not INHERIT their
-- privileges, so a bug that skips SET ROLE gets no business data.
GRANT ridwip_analyst, ridwip_viewer, ridwip_steward, ridwip_auditor, ridwip_query_ro
   TO ridwip_api WITH INHERIT FALSE, SET TRUE;
