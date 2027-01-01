# Security and Legal Control Mapping

Each security (SR) and legal (LR) requirement is mapped to its implementation, its evidence, and an honest status.
- **Met (prototype):** works and has an automated test.
- **Partial:** part of it works.
- **Design:** documented, not built.
- **Blocked:** needs a DGIE or national decision.

| Req | Control | Evidence | Status |
|---|---|---|---|
| SR-01 MFA for all users | Password + TOTP at login; lockout | `backend/app/security/auth.py`; `tests/api/test_analytics.py` (login with OTP, 401s) | Met (prototype). Production IdP: Blocked (U8) |
| SR-02 RBAC, least privilege | 8 app roles -> permissions -> 5 business DB roles; login role has no data access | `080_governance_audit_app.sql` seed; `095_security.sql`; RBAC tests | Met (one residual: Platform Admin's DB role, see security architecture §3.1) |
| SR-03 Row-level security | `org_scope_read` policies + `gold.allowed_org_sks()`, fails closed | `test_rls_limits_rows_to_org_scope`, `test_rls_fails_closed_without_scope`, API org-scope test | Met |
| SR-04 Column-level security | Column grants on `gold.dim_person` | `test_query_role_cannot_read_person_keys`, `test_analyst_cannot_read_person_pid` | Met |
| SR-05 TLS and encryption at rest | nginx TLS config, `hostssl` pg_hba, volume encryption | `infrastructure/nginx/`, `security/postgresql/` (templates) | **Design**: not active in the localhost prototype |
| SR-06 Immutable audit | Hash chain + append-only triggers + `verify_chain()` | `test_audit_log_is_append_only`, `test_audit_chain_detects_tampering` | Met (external WORM sink: Design) |
| SR-07 Secrets not in code | Environment / `.env`, excluded by `.gitignore`; dev defaults labelled | `common/config.py`, `.env.example` | Partial: no vault (Design) |
| SR-08 Query explorer guard | Lexical guard + READ ONLY + query_ro role + timeout + row cap | `tests/security/test_query_guard.py`, API DDL-block and row-cap tests | Met |
| LR-01 Data in Rwanda only | No external services or calls; hosting-neutral design | Architecture ADRs; no outbound integrations in the code | Design: depends on hosting (Blocked, U5) |
| LR-02 DPIA before production | Draft DPIA | `docs/security/dpia.md` | Partial (draft; DPO sign-off Blocked) |
| LR-03 Processing register | Draft RoPA | `docs/governance/processing-register.md` | Partial (draft) |
| LR-04 API/PNR purpose limitation | Only **flight-level aggregate** events consumed; no passenger-level API/PNR in the warehouse | `ingestion/streaming/api_event_consumer.py` `ALLOWED_FIELDS` | Met for the prototype scope; legal confirmation Blocked (U7) |
| LR-05 Retention with automated purge | `gov.retention_policy`; `ops.apply_retention()` for Bronze; monthly Airflow DAG | `095_security.sql`, `tests/governance/test_retention.py` | **Partial**: Bronze purge works and is tested; the schedule (Airflow) is not executed; periods are placeholders; archival not built |
| LR-06 DSA per external feed | `gov.data_sharing_agreement`, 4 templates | catalogue | Partial (templates only) |

## Data-residency assessment
- **Requirement:** personal data stays in Rwanda (LR-01; Law 058/2021, research S10/S11).
- **Prototype position:** every component (PostgreSQL, Python services, Next.js) is open source and self-hostable. Nothing calls an external SaaS, cloud API, CDN or AI service at runtime. The frontend loads no external fonts or scripts.
- **Options:**
  - (a) a government data centre (preferred, A2);
  - (b) an approved in-country private cloud;
  - (c) a foreign public cloud, which is **not assumed authorised**. It would need the cross-border assessment below and an authorisation.
- **Decision owner:** DGIE ICT, DPO and the national ICT authority. Status: UNKNOWN (U5).

## Cross-border transfer assessment (template)
Use this if any component, backup copy, support access or managed service would place or make accessible personal data outside Rwanda.

| Question | Answer required |
|---|---|
| What data, which layer? | Bronze/Silver/Gold contain personal or pseudonymous data. Marts with suppression are aggregate |
| Destination country and its protection level | |
| Legal mechanism / authorisation from the supervisory authority | |
| Remote support access (also counts as a transfer) | |
| Encryption with keys held only in Rwanda? | |
| DPIA update | |

Default for the prototype design: **no transfer**. Backups and the DR site are in-country (BC-04).

## Breach management
See `security-architecture.md` §11 for the procedure. Evidence available to an investigation: `audit.event` (verifiable chain), `app.query_history`, `ops.etl_run`/`ops.etl_task_run`, and DB logs.
