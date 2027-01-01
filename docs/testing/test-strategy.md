# Test Strategy and Test Inventory

All automated tests run with `python -m pytest` from the repository root against a local PostgreSQL. The `warehouse` session fixture (`tests/conftest.py`):
1. builds throw-away databases `ridwip_source_test` and `ridwip_dw_test`;
2. generates synthetic data (scale `RIDWIP_TEST_SCALE`, default `tiny`);
3. runs a full pipeline;
4. seeds the demo users.

**No test touches a real system.** Status column: **Auto** = automated and passing at the last run; **Manual** = a scripted procedure, run by hand; **Design** = defined but not executed in this prototype.

## 1. Test levels

| Level | What is tested | Where | Status |
|---|---|---|---|
| Unit | TOTP (RFC 6238 vectors), PBKDF2, canonical JSON / record hash; query guard (allowed and blocked SQL); forecasting (accuracy on a known series, intervals, fallbacks) | `tests/unit/`, `tests/security/test_query_guard.py`, `tests/analytics/test_forecast.py` | Auto |
| Integration (pipeline) | Full run reconciles source -> Bronze -> Silver + quarantine -> Gold; idempotent re-run; deterministic full refresh; incremental with SCD2 and late arrivals; back-dated source rows (extraction lookback, and reconciliation of rows beyond it); schema drift; tampered file rejection; bridge table | `tests/pipeline/test_pipeline_end_to_end.py` | Auto |
| Database | RLS, CLS, grants per role, append-only audit and tamper detection, tokenisation fails closed without the pepper, no PII in Gold/marts, no raw document numbers in Silver, suppression | `tests/security/test_db_security.py` | Auto |
| Governance: retention | Old superseded Bronze versions purged; latest and recent versions kept; business roles cannot execute the purge | `tests/governance/test_retention.py` | Auto |
| Data quality | Every rule runs; rules pass on clean data; injected defects are detected; quality gate blocks mart refresh; catalogue coverage, classification and lineage of Gold | `tests/dq/test_rules.py` | Auto |
| Entity-resolution accuracy | Precision ≥ 0.99, recall ≥ 0.70 against the generator's ground truth (measured: precision 1.000; recall 0.905 tiny / 0.763 small) | `test_entity_resolution_links_same_person` | Auto |
| API | Login with OTP; 401/403; all analytics endpoints; no person fields; unknown dimension -> 400; org scope; query explorer execute/analyze/DDL block/CLS/row cap; export audited; security headers; pool does not leak role or scope | `tests/api/test_analytics.py` | Auto |
| Security / access control | RBAC matrix (director, auditor, admin, analyst, scoped analyst) and the DB tests above | API + DB suites | Auto |
| Performance | Query latency Q1–Q6 at medium, large and 10M-row stress scale, scoped and unscoped; pipeline timings; API load. Results: `docs/testing/performance-results.md` | `tests/performance/benchmark.py` | Manual (harness) |
| Load | 20 concurrent API users for 30 s, mixed dashboard endpoints | `benchmark.py --api-load` | Manual (harness) |
| Stress | 10M fact rows (cloned), mart refresh and queries | `benchmark.py --stress-rows 10000000` | Manual (harness) |
| DR: rebuild from Bronze (BC-03) | Truncate Silver/Gold, full refresh from Bronze, compare row counts and content hashes | `test_full_refresh_is_deterministic` | Auto |
| DR: backup and restore | `pg_dump -Fc` -> restore into a new DB -> compare row counts -> `audit.verify_chain()` | `deployment/backup/` scripts + §3 | **Partial**: client tools (`pg_dump`, `pg_restore`) are not installed on the build machine, so backup and restore have **not** been executed. The verifier `verify_restore.py` **was** tested against a `CREATE DATABASE ... TEMPLATE` clone: 89 tables, 48,724 rows, 0 differences, chain valid. After 3 rows were deleted from the clone it reported the difference and exited 1 |
| Frontend | TypeScript compile (`npx tsc`), production build (`next build`), screenshots of every page per role | manual | Manual (done during development); no automated UI tests (Playwright recommended) |
| UAT | Scenario scripts for each stakeholder role (§4) | this document | Design (needs DGIE users) |

**Data scales** (border events): tiny 400, small 1,000, medium 100,000, large 1,000,000, stress 10,000,000 fact rows. Applications, payments and events scale proportionally. The 1k "small" scale is the default dev scale and the 1M "large" scale is the largest generated dataset; the stress scale clones fact rows instead of generating new people.

## 2. Running
```bash
python -m pytest                       # all 145 tests (~100 s)
python -m pytest tests/unit tests/security/test_query_guard.py tests/analytics   # no DB needed
RIDWIP_TEST_SCALE=small python -m pytest tests/pipeline
python tests/performance/benchmark.py --scales medium large --api-load --users 20 --seconds 30 --stress-rows 10000000
```

## 3. DR drill procedure (to execute where PostgreSQL client tools exist)
1. `deployment/backup/backup.sh` (or `.ps1`) -> `backups/ridwip_dw_<timestamp>.dump` plus a SHA-256 file.
2. `deployment/backup/restore.sh <dump> ridwip_dw_restore`.
3. `python deployment/backup/verify_restore.py ridwip_dw ridwip_dw_restore` compares row counts for every table in bronze, silver, gold, the marts, gov and audit, and runs `audit.verify_chain()` on the copy.
4. Record the elapsed time (RTO evidence) and the backup age (RPO evidence).

**Pass criteria:** identical counts, a valid audit chain, dashboards served from the restored DB.

## 4. UAT scenarios (for DGIE users)

| ID | Role | Scenario | Expected |
|---|---|---|---|
| UAT-01 | Management viewer | Log in with MFA; open the dashboard; filter the date range; export CSV | KPIs and trends shown; no person-level data; export recorded in audit |
| UAT-02 | Management viewer | Try to open the query explorer | Access denied (403) |
| UAT-03 | Analyst (regional) | View the border page | Only scoped posts appear |
| UAT-04 | Analyst | Query `gold.dim_person.person_pid` | Permission denied |
| UAT-05 | Data engineer | Trigger an incremental run; inspect tasks and reconciliation | Run succeeds; reconciliation balanced |
| UAT-06 | Governance officer | Review failing DQ rules and the quarantine backlog | Rules listed with owner and threshold |
| UAT-07 | Security auditor | Verify the audit chain; review exports | Chain valid; events listed |
| UAT-08 | Platform admin | Create a user, assign a role and scope | User can log in with the assigned permissions |
| UAT-09 | Any | Five wrong passwords | Account locked for 15 min |

Acceptance criteria for each requirement are in `docs/requirements/01-requirements-specification.md`; the traceability is in `02-stakeholders-processes-usecases-rtm.md`.

## 5. Limitations of the testing
- Synthetic data cannot reproduce real data defects, distributions or volumes.
- Single-machine performance figures are not production capacity figures.
- No penetration test, no dependency scan, no automated UI tests.
- TLS, encryption at rest, IdP integration and Docker deployment are untested because they are not implemented here.
