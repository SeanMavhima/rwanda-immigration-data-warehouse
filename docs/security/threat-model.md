# Threat Model: STRIDE (RIDWIP prototype)

Method: STRIDE per element of the data-flow diagram D8/D14. **Trust boundaries:**
- TB1 user ↔ reverse proxy/API
- TB2 API ↔ database
- TB3 integration zone ↔ source systems / SFTP / broker
- TB4 ETL ↔ warehouse
- TB5 admin/management ↔ all

Status: **I** = implemented and tested, **D** = designed, **G** = known gap.

| ID | Element / boundary | STRIDE | Threat | Control | Status |
|---|---|---|---|---|---|
| T01 | Login (TB1) | S | Credential stuffing or password guessing | PBKDF2 hashes, TOTP MFA, 5-failure lockout, generic errors, audit | I. Per-IP rate limiting is G |
| T02 | JWT (TB1) | S/T | Forged or altered token | HS256 signature, `iss`/`exp` required, 30-min TTL | I. No revocation list (G); asymmetric keys (D) |
| T03 | Browser | I | XSS steals the token from sessionStorage | React escaping, CSP on the API, no `dangerouslySetInnerHTML` except the escaped SQL highlighter | Partly I. httpOnly cookie + frontend CSP (D) |
| T04 | Query explorer (TB2) | T/E | SQL injection, DDL/DML, scope change via `set_config` | Lexical guard, READ ONLY transaction, ridwip_query_ro grants, blocked functions | I (parametrised tests) |
| T05 | Query explorer | D | Expensive query or `pg_sleep` exhausts the DB | statement_timeout, row cap, pg_sleep blocked | I. Per-user concurrency quota is G |
| T06 | Query explorer | I | Analyst re-identifies a person by querying Gold | CLS hides person_pid; no pepper; audit of SQL text | I. Rare-combination inference is a residual risk (DPIA R1) |
| T07 | Analytics API | I | Small counts reveal individuals | `gold.suppress` n<10 on fine marts | I |
| T08 | Analytics API | E | User reads another region's rows | RLS through `ridwip.org_scope`, transaction-local, fails closed | I |
| T09 | API ↔ DB (TB2) | E | API role compromise gives full data | Login role has no data grants; per-request `SET LOCAL ROLE`; pool reset hook | I |
| T10 | API ↔ DB | I | Sniffing on the network | TLS `verify-full` | G in the prototype (localhost) / D |
| T11 | Payment SFTP (TB3) | T | Tampered or substituted payment file | SHA-256 manifest verified before load; rejected file logged | I (tested) |
| T12 | Event feed (TB3) | T/R | Replayed or duplicated messages | Idempotent on `message_id` | I. mTLS broker auth (D) |
| T13 | Source replica (TB3) | I | Connector pulls undeclared sensitive columns (for example a new biometric column) | Allow-list contract; drift events raised | I (tested) |
| T14 | ETL (TB4) | T | ETL user rewrites history in Bronze | Bronze is INSERT-only for ETL; UPDATE revoked | I (tested) |
| T15 | Audit log | R/T | Actor denies an action; insider edits the log | Hash chain, append-only triggers, `verify_chain` | I. Superuser bypass: external WORM sink (D) |
| T16 | Pepper | I | Pepper leak lets an attacker reverse tokens by brute force over a document-number space | HSM/KMS custody (D); pepper not in the repo (I, dev default only) | D |
| T17 | Backups | I | Stolen backup file | Encrypted backups, separate keys (D) | G in the prototype |
| T18 | Admin (TB5) | E | Admin grants themselves analyst access silently | Role changes audited (`user.update`); auditor reviews | I (audit) / D (four-eyes approval) |
| T19 | Dependencies | T | Vulnerable library | pip-audit, npm audit, Trivy in CI | D (not run) |
| T20 | Forecast / analytics | – (ethical) | Model output used to target individuals or nationalities | Aggregate series only; no person-level features; ADR-013 | I |

**Top residual risks to address before production:** T10 and T17 (encryption), T16 (pepper custody), T01 rate limiting, T03 token storage, T15 external audit sink.
