# Deployment and Operations Guide

> **Status:** the *native* procedure (§2) is how the prototype was actually built and tested, on Windows 11 with PostgreSQL 17.12, Python 3.13 and Node 24. The *Docker Compose* procedure (§3) and the production topology (§5) are **untested designs**. Everything here uses **synthetic data only**.

## 1. Prerequisites
- PostgreSQL 17 (server; the client tools `pg_dump`/`pg_restore` are needed for backups). Extensions `pgcrypto` and `unaccent` are part of the standard contrib package.
- Python 3.12+ (tested with 3.13): `pip install -r requirements-dev.txt`
- Node.js 20+ (tested with 24): `cd frontend && npm ci`
- A superuser account for the initial migration only.

## 2. Native setup (tested)
```bash
cp .env.example .env            # set RIDWIP_PG_* and real values for every "change-me"
python database/migrate.py --reset            # DEV ONLY: drops and recreates ridwip_source + ridwip_dw
python synthetic-data/generate.py --scale small   # tiny | small | medium | large
python -m orchestration.runner --mode full        # first load
python backend/app/seed_users.py                  # demo users (demo databases only!)

# API (port 8000) and console (port 3000)
cd backend && python -m uvicorn app.main:app --host 127.0.0.1 --port 8000
cd frontend && npm run build && npx next start -p 3000
```
Then open http://localhost:3000. Later loads: `python synthetic-data/generate.py --scale small --increment`, then `python -m orchestration.runner --mode incremental`. Migration status: `python database/migrate.py --status`.

### Demo accounts (synthetic demonstration only)
All use the password `Ridwip-Demo-2026!` and a TOTP code from `python backend/app/seed_users.py --otp <username>`. The TOTP secrets are deterministic on purpose, so these accounts are **insecure by design** and must never exist in a pilot or production database.

| Username | Role | Scope |
|---|---|---|
| admin | Platform Administrator | ALL |
| dwadmin | Data Warehouse Administrator | ALL |
| engineer | Data Engineer | ALL |
| analyst | Data Analyst | ALL |
| analyst_rubavu | Data Analyst | Rubavu posts (RBG, RBP) |
| analyst_west | Data Analyst | Western Province subtree (PRV-WST: PO-RBV and 7 district offices) |
| consul_europe | Data Analyst | Missions in Europe (CONT-EUR) |
| director_overseas | Management Viewer | Overseas network (NET-OVS) |
| bidev | BI Developer | ALL |
| director | Management Viewer | ALL |
| steward | Data Governance Officer | ALL |
| auditor | Security Auditor | ALL |

## 3. Docker Compose (untested)
`docker-compose.yml` defines these services:
- `db` (PostgreSQL 17 on an internal network, not published);
- `etl` (tools profile);
- `api`;
- `web`;
- `proxy` (nginx TLS, which needs certificates in `infrastructure/nginx/certs/`);
- an optional `monitoring` profile: Prometheus, postgres-exporter, blackbox exporter, Grafana.

The command sequence is in the file header. Docker was not available on the build machine, so expect to fix minor issues on first run (image tags, file permissions).

## 4. Configuration reference
All settings are environment variables (`.env.example`):
- `RIDWIP_ENV`: `production` makes the API refuse development secrets.
- `RIDWIP_PG_*`, `RIDWIP_SOURCE_DB`, `RIDWIP_DW_DB`
- `RIDWIP_ETL_PASSWORD`, `RIDWIP_API_PASSWORD`
- `RIDWIP_PEPPER`
- `RIDWIP_JWT_SECRET`, `RIDWIP_JWT_TTL_MINUTES`
- `RIDWIP_QUERY_TIMEOUT_MS`, `RIDWIP_QUERY_MAX_ROWS`
- `RIDWIP_API_POOL_SIZE`
- `RIDWIP_LANDING_DIR`
- `RIDWIP_API_URL` (frontend)

PostgreSQL settings applied in the prototype: `infrastructure/postgresql/postgresql.conf`. Production guidance: `postgresql.production.conf`.

## 5. Production topology (design)
Diagram D18 (deployment) and D7 (network) in `docs/architecture/02-architecture-views.md`:
- 2× API/console VMs behind the nginx reverse proxy in the DMZ;
- 1 orchestration VM (Airflow, `orchestration/airflow/dags/ridwip_daily.py`);
- a PostgreSQL primary plus a streaming replica in the second in-country site;
- pgBackRest repository;
- monitoring VM.

Secrets come from Vault or the HSM (`security/secrets-policy.md`). pg_hba template: `security/postgresql/pg_hba.conf`.

**Go-live gates:**
1. DPIA signed.
2. Data-sharing agreements signed.
3. TLS and encryption at rest active.
4. IdP integrated.
5. Demo users removed (`SELECT username FROM app.user_account` returns no demo accounts).
6. Restore drill passed.
7. Penetration test passed.

## 6. Scheduling
- Hourly incremental, weekly full refresh, monthly retention (Airflow DAGs; untested).
- Without Airflow, use cron or Windows Task Scheduler to call `python -m orchestration.runner --mode incremental`.
- Overlapping runs must be prevented, because watermarks assume one run at a time.

## 7. Backup, restore and DR
- Backup: `deployment/backup/backup.sh` / `backup.ps1` (pg_dump custom format plus SHA-256). **Not executed**: client tools were missing on the build machine.
- Restore: `restore.sh` / `restore.ps1` restore into a **new** database, then run `verify_restore.py` (counts per table plus an audit-chain check). The verifier was tested against a clone.
- Rebuild from Bronze (BC-03): `python -m orchestration.runner --mode full` reproduces Silver, Gold and the marts. Automated test `test_full_refresh_is_deterministic` compares row counts and mart content digests.
- DR drill: twice a year. Restore the latest backup in the DR site, verify it, point the console at it, and record the RTO/RPO achieved (`docs/testing/test-strategy.md` §3).

## 8. Routine operations
| Task | How |
|---|---|
| Pipeline status | Console -> *Pipelines* (runs, tasks, reconciliation), or `SELECT * FROM ops.etl_run ORDER BY run_id DESC` |
| DQ failures | Console -> *Data quality*; stewards adjust thresholds (`ops.dq_rule`) |
| Schema drift | Console -> *Sources* shows drift events; after the contract review a steward sets `acknowledged = true` in `ops.schema_drift_event` (SQL; no UI button) |
| Partitions | `ops.ensure_month_partitions()` runs inside the fact load. Check for future months each quarter |
| Statistics | `analyze_stats` task after each run (`ops.analyze_warehouse()`) |
| Audit verification | Console -> *Audit* (verifies the chain on page load), or `SELECT * FROM audit.verify_chain()` |
| Retention | `SELECT * FROM ops.apply_retention()` as `ridwip_etl` (monthly) |
| User off-boarding | Console -> *Users & roles* -> deactivate. Review `app.user_role` quarterly |
