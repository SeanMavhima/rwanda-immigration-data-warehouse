# Security Architecture (RIDWIP prototype)

> **Scope and honesty statement.** This document separates controls that are **implemented and tested** in the prototype (I) from controls that are **designed only** (D) and controls that **depend on DGIE or national infrastructure** (E, which is UNKNOWN). The prototype runs on one workstation over localhost with synthetic data. It is not hardened for production and is not an approved DGIE system. Diagrams D14 (security architecture) and D15 (authentication flow) are in `docs/architecture/02-architecture-views.md`.

## 1. Zero Trust posture

| Zero Trust tenet | How RIDWIP applies it | Status |
|---|---|---|
| Never trust the network | Every API call needs a signed, short-lived JWT. The database is reachable only from the API and ETL hosts (designed segmentation) | I (JWT) / D (segmentation) |
| Verify explicitly | Password plus TOTP MFA at login. Token signature, expiry and issuer are checked on every request | I |
| Least privilege | Separate DB roles per function. The request runs under `SET LOCAL ROLE` for the user's DB role, so the API login role itself has no data access (tested) | I |
| Assume breach | Pseudonymisation in Silver/Gold, so a leaked Gold table has no names or document numbers. Hash-chained audit trail. Per-request scope | I |
| Continuous evaluation | Permissions are re-read at each login. Token TTL is 30 min. There is no token revocation list (a gap) | Partly I |

## 2. Identity, authentication and MFA

- **Prototype (I):** local accounts in `app.user_account`. Passwords use PBKDF2-HMAC-SHA256 with 310,000 iterations and a 16-byte salt, compared in constant time. MFA uses TOTP (RFC 6238, 6 digits, 30 s). An account locks for 15 min after 5 failures. Errors are generic ("Invalid credentials or one-time code"). Every login outcome is audited (`auth.login`, with reason). Tokens are JWT HS256 with `exp`, `iss=ridwip-prototype` and `jti`, plus claims for roles, permissions, DB role and organisational scope.
- **Production (E/D):** delegate to the government identity provider through OIDC or SAML with hardware-backed MFA (U8, Q-SEC-02). Prefer asymmetric token signing (RS256/ES256) with key rotation. Keep tokens in memory or in httpOnly cookies (the prototype frontend uses sessionStorage, which is weaker against XSS). Add refresh-token rotation and a revocation list.
- **Demo accounts** are deterministic so they are easy to reproduce: a shared password and TOTP secrets derived from a fixed seed. They must **never** exist outside a demonstration (see the deployment guide).

## 3. Authorisation: RBAC, ABAC, row- and column-level security

### 3.1 Application roles -> permissions -> database roles (I)

| App role | Key permissions | DB role at query time |
|---|---|---|
| Platform Admin | users:manage, system:health, catalog/pipelines:view | ridwip_analyst (see note) |
| DW Admin | pipelines:run, query:execute, sources:view, system:health | ridwip_analyst |
| Data Engineer | pipelines:run, query:execute, dq:view, sources:view | ridwip_analyst |
| Data Analyst | query:execute, export:csv, dq:view, catalog:view | ridwip_analyst |
| BI Developer | query:execute, export:csv, catalog:view | ridwip_analyst |
| Management Viewer | dashboard:view, export:csv | ridwip_viewer (marts only) |
| Data Governance Officer | catalog:edit, dq:view, sources/pipelines:view | ridwip_steward |
| Security Auditor | audit:view, users:view, system:health | ridwip_auditor (audit schema, no business data) |

The query explorer always runs as **ridwip_query_ro**, whatever the user's role. *Residual risk:* the Platform Admin maps to the analyst DB role. Its permissions do not include `query:execute`, so in practice it reaches only aggregate dashboard endpoints. Production should give it a DB role with no Gold access at all.

Every API endpoint declares a permission (`require("perm")`). A denial returns 403 and is audited as `authz.denied`. `tests/api/test_analytics.py` checks the RBAC matrix for the director, auditor and admin accounts.

### 3.2 ABAC: organisational scope and row-level security (I)
Each user carries an attribute `org_scope` (the border-post codes they may see, or `ALL`). For each request the API sets `ridwip.org_scope` with `set_config(..., is_local => true)`, so it lasts one transaction only. Policies `org_scope_read` on `gold.fact_border_movement` and `gold.fact_application` filter rows through `gold.allowed_org_sks()`. The design **fails closed**: with no scope set, a user sees zero rows (tested). The query guard blocks `set_config` and `current_setting`, so a user cannot widen their own scope from the query explorer. Demo user `analyst_rubavu` is limited to the Rubavu posts (RBG, RBP).

### 3.3 Column-level security (I)
Column grants mean `ridwip_query_ro` cannot select `person_sk`, and no business role can select `person_pid` in `gold.dim_person`; both are tested. Viewer roles see only `mart_*` and `semantic`.

### 3.4 Pseudonymisation, masking and aggregation (I)
- **Tokenisation:** `silver.tok()` is HMAC-SHA256 (pgcrypto) keyed by a secret pepper in the session GUC `ridwip.pepper`. Without the pepper the call raises an error (fails closed, tested). Raw passport, national ID and other document numbers never leave Bronze. `tests/security/test_db_security.py::test_no_raw_document_numbers_in_silver` scans Silver for raw number patterns.
- **Generalisation:** date of birth becomes birth year and age band in Gold. Names stay in Bronze, for audit and replay only.
- **Aggregation and suppression:** marts with fine cells (post × nationality × month) pass through `gold.suppress()`, which hides counts below 10 and sets `is_suppressed`. The API never returns person-level fields (tested).
- **Re-identification** is reserved to `ridwip_dpo`, the only role that may read `silver.person_xref` (for data-subject rights).
- **No biometrics:** biometric columns are excluded by the source allow-list and the PII register lists no allowed layer for them. Schema drift that adds `biometric_ref` is detected and kept out of Bronze (tested).

## 4. Data protection in transit and at rest

| Control | Prototype | Production design |
|---|---|---|
| TLS client -> reverse proxy | **Not implemented** (plain HTTP on localhost) | TLS 1.2+ (prefer 1.3) at nginx with the government PKI certificate and HSTS (`infrastructure/nginx/`) (D) |
| TLS API/ETL -> PostgreSQL | **Not implemented** (localhost) | `hostssl` only in pg_hba, `sslmode=verify-full` (D, `security/postgresql/`) |
| Encryption at rest | **Not implemented** | Volume encryption (LUKS/BitLocker) on DB and backup storage. Backups encrypted with keys held separately (D) |
| Field-level protection | HMAC tokens (I) | Same, with the pepper in an HSM or KMS (E) |
| Database password hashing | SCRAM-SHA-256 (I, set by initdb) | Same |

## 5. Secrets and key management

- **Prototype (I):** secrets come from environment variables or `.env`: DB passwords, `RIDWIP_JWT_SECRET` and `RIDWIP_PEPPER`. The dev defaults carry an explicit *dev-only...change-me* label. `.env` is excluded from version control by `.gitignore`.
- **Production (D/E):** a secrets vault (for example HashiCorp Vault, or the government KMS/HSM if one exists, UNKNOWN). The pepper is generated in and never leaves the HSM; key rotation is planned. *Pepper rotation changes every token*, so it needs a re-tokenisation run (full refresh from Bronze), which is a planned, audited operation. The JWT key rotates on a schedule. Database credentials are dynamic or short-lived where the vault supports it.

## 6. Auditing and immutable logs (I)

- `audit.event` is append-only. Triggers block UPDATE, DELETE and TRUNCATE. Each row stores `prev_hash` and `row_hash` = SHA-256(prev_hash ∥ event fields), so any edit breaks the chain. `audit.verify_chain()` reports `is_valid`, `events_checked` and `first_broken_event`. Tests show a superuser tamper is detected.
- Events audited: login success and failure, authorisation denials, query execute/blocked/denied, CSV export, pipeline trigger, user create/update.
- Query history is kept in `app.query_history` (SQL text, mode, status, duration).
- **Limits:** a database superuser can disable the triggers. Production must ship events to an external write-once store or SIEM (for example a syslog collector with WORM storage) and anchor the chain head externally on a schedule. pgAudit should be enabled for DB-level statement auditing (D).

## 7. Network segmentation (D)
Zones are shown in diagram D7: a user zone; a DMZ with the reverse proxy and WAF; an application zone (API, frontend server); a data zone (PostgreSQL primary and replica, orchestrator); an integration zone (SFTP, message broker, replica connectors) facing the source systems; and a management zone (bastion, monitoring, backup). Only the API and ETL subnets reach PostgreSQL on 5432. Sources are reached outbound through the integration zone only. No component has an internet egress path except for patching through a proxy. Status: designed, **not deployed**; hosting zones are UNKNOWN (U5).

## 8. API security
- **Implemented (I):** bearer-token authentication on all data endpoints. Permission checks. Parameterised SQL everywhere. Dimension names come from an allow-list (an unknown dimension returns 400, tested). Query guard (single statement, SELECT/WITH only, keyword and function block-list, wrapped LIMIT, READ ONLY transaction, `statement_timeout`). CORS limited to the frontend origin. Security headers: `X-Content-Type-Options`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`, and CSP on JSON responses.
- **Not implemented:** rate limiting and brute-force throttling per IP (only per-account lockout exists), request size limits at a proxy, WAF, mTLS for service-to-service calls. These are mapped to the reverse proxy and gateway (D).

## 9. Secure backups and disaster recovery
Logical backups (`pg_dump -Fc`) and restore scripts are in `deployment/backup/`. Production design: `pgBackRest` with full, differential and WAL archiving to an encrypted, separate repository, plus a streaming replica in a second in-country site. Targets follow BC-01/BC-02 (proposed): RPO ≤ 1 h for Bronze landing and ≤ 24 h for Gold; RTO ≤ 8 h for dashboards. WAL archiving would let RPO tighten to minutes if DGIE needs it. The warehouse can also be rebuilt from Bronze, since Bronze is a replayable history (diagram D19). Restore drills are part of `docs/testing/test-strategy.md`.

## 10. Vulnerability management (D)
Dependency scanning (`pip-audit`, `npm audit`) in CI, container image scanning (Trivy), monthly patching of the OS and PostgreSQL minor releases, CIS PostgreSQL benchmark review, and a yearly penetration test by an approved party. Prototype status: `npm audit` and `pip-audit` have **not** been run as part of this work.

## 11. Incident response and breach management (D)
1. **Detect:** alerts on failed-login bursts, audit-chain verification failure, exports above a threshold, DQ anomalies and unexpected roles (see `monitoring/alert-rules.yml`).
2. **Contain:** disable the account (`is_active = false`), rotate the JWT key (this invalidates all tokens), revoke DB role grants, isolate the host.
3. **Assess:** audit trail, query history, scope of the data (pseudonymised or not).
4. **Notify:** the DPO assesses notification duties to the supervisory authority (NCSA) and to the data subjects under Law 058/2021. *The statutory deadline must be confirmed by legal counsel* (UNKNOWN; secondary sources cite 48 hours for the authority, which is not verified here).
5. **Recover and learn:** restore from backup if integrity is affected, write a post-incident review, update the threat model.

## 12. Related documents
`dpia.md`, `threat-model.md`, `control-mapping.md`, and `../governance/processing-register.md`.
