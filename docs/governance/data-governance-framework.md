# Data Governance and Data Quality Framework (RIDWIP prototype)

> Status: prototype design with a working implementation on **synthetic data only**. Role titles, owners and retention periods are **proposals or placeholders** until DGIE, the DPO and the national data-protection authority (NCSA) confirm them. These items are marked UNKNOWN. Nothing here describes how DGIE currently governs data.

## 1. Principles

| # | Principle | Where it is enforced |
|---|---|---|
| G1 | Personal data is restricted by default | Pattern-based register `gov.pii_column` classifies every column at catalogue sync. Unmatched columns default to INTERNAL; names and identifiers are classed HIGHLY_RESTRICTED |
| G2 | Data minimisation and purpose limitation | Source allow-list (ADR-011): undeclared source columns never reach Bronze. Biometrics are excluded entirely. Names never leave Bronze; DOB becomes birth year in Gold |
| G3 | Separation of operational and analytical systems | The warehouse reads replicas, files and events only (ADR-002); it never writes back to a source |
| G4 | Every number is traceable | `etl_run_id` on every Silver and Gold row, plus `gov.lineage_edge` and `ops.reconciliation` |
| G5 | Quality is measured, not assumed | 14 executable rules in `ops.dq_rule`, with results kept per run. Error-severity failures block mart refresh |
| G6 | Access is approved, time-bound and audited | `gov.access_request` (with expiry); every API data access writes to the hash-chained `audit.event` |
| G7 | Align with national frameworks | NISR National Data Governance Framework 2025 (research S20, not yet read in full); Law 058/2021 on personal data protection (S10) |

## 2. Roles and responsibilities (proposed)

| Role | Responsibility | Prototype mapping |
|---|---|---|
| Data Owner (head of each business unit) | Accountable for a source domain: approves access, purpose and retention | `gov.data_source.data_owner` ("proposed" values) |
| Data Steward (per domain) | Defines business rules, reviews quarantine and DQ failures, keeps glossary terms current | `ops.dq_rule.owner_role`, `gov.glossary_term.steward`; app role `GOVERNANCE_OFFICER` -> DB role `ridwip_steward` |
| Data Custodian (ICT / platform team) | Operates the platform, pipelines, backups and security controls | `PLATFORM_ADMIN`, `DW_ADMIN`, `DATA_ENGINEER` |
| Data Governance Officer | Owns the catalogue, glossary, DQ thresholds and access approvals | `ridwip_steward` may update `gov.glossary_term`, `gov.dataset`, `gov.access_request`, `ops.dq_rule (is_active, threshold_pct)` and acknowledge drift events |
| Data Protection Officer | DPIA, processing register, data-subject rights, breach notification | DB role `ridwip_dpo`, the only role able to read `silver.person_xref` (re-identification) and `gov.data_subject_request`. The prototype has no DPO application user (it is DB only) |
| Security Auditor | Reviews the audit trail and access, and verifies chain integrity | `ridwip_auditor`, which reads `audit.*` and runs `audit.verify_chain()` |
| Data Governance Council (proposed) | Approves policies, classification scheme, sharing agreements | Not modelled; process only |

## 3. Metadata, catalogue and glossary

- **Technical catalogue.** `gov.sync_catalogue()` reads `pg_catalog` after every pipeline run (task `catalogue_sync`). It fills `gov.dataset` (layer, type, description, classification, retention code, row estimate) and `gov.column_catalog` (type, nullability, classification, PII category). On the test warehouse the catalogue lists **822 columns**: 80 HIGHLY_RESTRICTED, 147 RESTRICTED, 297 CONFIDENTIAL and 298 INTERNAL. `tests/dq/test_rules.py::test_catalogue_covers_gold` and `::test_every_gold_dataset_has_classification_and_lineage` fail if a Gold table is missing from the catalogue or lacks a classification or lineage.
- **Classification scheme.** There are five levels: PUBLIC (aggregates cleared for publication; none are cleared in the prototype), INTERNAL, CONFIDENTIAL, RESTRICTED and HIGHLY_RESTRICTED. The scheme is a proposal and must be aligned with the national classification policy (UNKNOWN, Q-SEC-01).
- **PII register** (`gov.pii_column`) lists regex patterns, a category and the layers each class may appear in:

| Pattern (examples) | Category | Class | Allowed layers |
|---|---|---|---|
| full_name, surname, given_names | direct identifier | HIGHLY_RESTRICTED | source, bronze |
| passport_no, doc_number, national_id | direct identifier | HIGHLY_RESTRICTED | source, bronze (tokenised in Silver) |
| email, phone | direct identifier | HIGHLY_RESTRICTED | source, bronze |
| date_of_birth, traveller_dob | quasi-identifier | RESTRICTED | source, bronze, silver |
| `*_token` | token | RESTRICTED | silver |
| person_sk, person_pid | token | CONFIDENTIAL | gold (hidden from viewer roles) |
| biometric, fingerprint, face_template, iris | sensitive | HIGHLY_RESTRICTED | **none** |

  `tests/security/test_db_security.py::test_no_pii_columns_in_gold_or_marts` checks every column in Gold, the marts and semantic against the direct-identifier patterns.
- **Business glossary.** `gov.glossary_term` holds 10 seeded terms, each with a definition, steward and related metric (Application, Decision, Pending application, Processing time, Border movement, Late-arriving record, Nationality group, Pseudonymous person key, Small-cell suppression, Revenue). Semantic metric definitions live in `semantic.metric`. Both appear on the *Glossary* page.
- **Lineage.** `gov.lineage_edge` stores table-level edges source -> bronze -> silver -> gold -> mart, each with its transformation file. Row-level lineage comes from `etl_run_id` plus `bronze_id`/`source_pk`. The *Lineage* page draws the graph. **Column-level lineage is not implemented**; a later phase could use OpenLineage or dbt docs.

## 4. Data quality

### 4.1 Dimensions and rules (implemented, executed every run)

| Rule | Dimension | Layer / table | Threshold | Severity | Steward |
|---|---|---|---|---|---|
| DQ01_VISA_DOB_COMPLETE | completeness | silver.visa_applicant | 97 % | warn | Visa & Permits |
| DQ14_CITIZEN_SEX_COMPLETE | completeness | silver.passport_citizen | 99.5 % | info | Passport |
| DQ04_VISA_FEE_ACCURACY | accuracy | silver.visa_application vs effective-dated fee schedule | 98 % | warn | Finance |
| DQ03_VISA_DECISION_SEQUENCE | consistency | decision before submission (quarantine) | 99 % | error | Visa & Permits |
| DQ10_PAYMENT_APPLICATION_LINK | consistency | silver.payment -> application | 98 % | warn | Finance |
| DQ05_BORDER_DOUBLE_SCAN | uniqueness | silver.border_crossing duplicates | 98 % | warn | Border Mgmt |
| DQ11_MOVEMENT_EVENT_UNIQUE | uniqueness | gold.fact_border_movement | 100 % | error | Governance |
| DQ02_VISA_NATIONALITY_VALID | validity | bronze.visa_applicant country codes | 99 % | error | Visa & Permits |
| DQ09_PERMIT_VALIDITY_RANGE | validity | permit valid_to > valid_from | 99.5 % | warn | Visa & Permits |
| DQ13_QUARANTINE_RATE | validity | overall quarantine rate | 98 % | warn | Governance |
| DQ06_BORDER_TIMELINESS | timeliness | share of late-arriving crossings | 97 % | warn | Border Mgmt |
| DQ07_BORDER_POST_KNOWN | referential integrity | fact rows with unknown post (−1) | 99.5 % | error | Border Mgmt |
| DQ08_APP_PERSON_RESOLVED | referential integrity | fact_application person resolved | 99 % | error | Governance |
| DQ12_VISA_APPLICANT_RI | referential integrity | application -> applicant | 99 % | error | Visa & Permits |

Each rule is a SQL statement that returns `(checked, failed)`. `ops.run_dq_rules(run_id)` executes the active rules and writes `ops.dq_result` (pass percentage, pass/fail, run id). **Quality gate:** if any *error*-severity rule fails, the runner skips `refresh_marts`, so dashboards keep showing the last good data instead of wrong data. `tests/dq/test_rules.py::test_quality_gate_blocks_on_failure` demonstrates the gate. Validation in Silver sends records that violate structural rules to `silver.quarantine` with a reason array. Nothing is dropped silently.

### 4.2 DQ dashboard
The *Data quality* page shows the latest score per rule, colour-coded with the reserved status palette plus an icon and label. It also shows the trend across runs, failures by dimension, and the quarantine backlog by reason. The executive dashboard shows an overall DQ score card.

### 4.3 Tooling choice
The rules are plain SQL in the database so that they run anywhere PostgreSQL runs and add no extra dependency to the prototype. The same rules translate directly to **dbt tests** (generic `not_null`, `unique` and `relationships`, plus singular tests for DQ03/DQ04), **Soda** checks (`failed rows` checks) or **Great Expectations** expectations. dbt tests are recommended if DGIE adopts dbt (see `transformation/dbt/README.md`). Great Expectations is recommended only where profiling or data docs are needed. None of these three tools is installed or run in this prototype.

## 5. Master and reference data

- **Reference data** (`ref` schema): ISO 3166 countries with regional groupings, Rwanda provinces/districts, border posts (type and province), services and categories with **effective-dated fees**, status code maps per source system, document types and FX rates. Each source's local codes are mapped to standard codes in `ref.code_map`; unmapped codes go to the Unknown member (−1), which DQ07 counts. Reference values in the prototype are illustrative. Official fee schedules are UNKNOWN, and so are post lists and codes (U10) and must come from DGIE.
- **Person master** (MDM-lite): deterministic entity resolution over HMAC tokens (document, national ID, name+DOB) with label propagation builds `silver.person` and `silver.person_xref`. On synthetic data, precision is 1.000 and recall is 0.905 (tiny) / 0.763 (small), as measured in `tests/pipeline/test_pipeline_end_to_end.py`. The recall gap comes from travellers who use different documents with no shared token. Raising recall would need probabilistic matching plus human review, which is out of scope (ADR-012).

## 6. Retention, archival and deletion

| Code | Applies to | Period | Action | Legal basis |
|---|---|---|---|---|
| RAW-90D | Bronze raw payloads | 90 days for superseded versions | delete | PLACEHOLDER: UNKNOWN (Q-LEG-03) |
| SILVER-7Y | Silver | 7 years | archive | PLACEHOLDER |
| GOLD-10Y | Gold pseudonymised facts | 10 years | archive | PLACEHOLDER |
| AGG-INDEF | Marts (no personal data) | indefinite | retain | Aggregates |
| AUDIT-7Y | Audit events | 7 years | archive | PLACEHOLDER |
| OPS-2Y | Operational logs | 2 years | delete | PLACEHOLDER |
| REF-INDEF | `ref` reference data and `semantic` metric definitions | indefinite (versioned) | retain | Reference data |

- **Implemented and tested:** `ops.apply_retention()` deletes Bronze versions older than RAW-90D only where a newer version of the same `source_pk` exists, so the latest version always survives. Only the ETL role may execute it. `tests/governance/test_retention.py` checks that old superseded versions are purged, old latest versions and recent versions are kept, and business roles cannot execute the function.
- **Scheduling:** the pipeline runner does not call `apply_retention()`. A monthly Airflow DAG (`ridwip_retention_monthly` in `orchestration/airflow/dags/ridwip_daily.py`) is provided but **not executed**; without Airflow, the function must be called by cron or by hand. Archival (detaching old monthly partitions of the facts and moving them to cold storage) is designed but not implemented. Silver, Gold and audit purges are not implemented, because the periods are placeholders.
- Catalogue labelling: `gov.sync_catalogue()` assigns `ref` and `semantic` objects the REF-INDEF code (earlier versions wrongly labelled them OPS-2Y).
- Audit records are append-only (UPDATE, DELETE and TRUNCATE blocked by triggers `audit_immutable` and `audit_no_truncate`). Audit archival must preserve the hash chain by exporting it together with its last hash.

## 7. Access approval

1. A user submits `gov.access_request` (dataset, purpose, requested role, `expires_at`).
2. The data owner or steward approves or rejects it (`decided_by`, `decided_at`). The status moves through submitted -> approved / rejected -> revoked.
3. A platform admin grants the app role in `app.user_role`. User creation and role changes are audited (`user.create`, `user.update`).
4. Quarterly access review: the auditor compares `app.user_role` with approved, unexpired requests and with `audit.event` usage.

*Prototype status:* the table, constraints and steward grants exist. **There is no UI or API for submitting or approving access requests.** Admin role assignment works through the *Users & roles* page. The link between approval and grant, and automatic expiry, are design only.

## 8. Data-subject rights

`gov.data_subject_request` records each request (access, rectification, erasure, objection, restriction) with `received_at`, `due_at` and outcome. The workflow:

1. The DPO validates the requester's identity outside the platform.
2. The DPO computes the subject's tokens with the pepper, looks up `person_pid` via `silver.person_xref` (DPO-only access) and lists the records that hold it.
3. **Rectification** is applied in the source system. The warehouse picks it up on the next incremental run (SCD2 keeps the history).
4. **Erasure or restriction** in an analytical warehouse that sits downstream of an authoritative register needs a legal decision (UNKNOWN, Q-LEG-05). The design option is to suppress the person's rows from Gold through an exclusion list and keep aggregates.

*Prototype status:* table and grants only. There is no DSR tooling. The legal applicability of each right to immigration records (law-enforcement and public-interest exemptions) is UNKNOWN.

## 9. Reconciliation

Every run writes `ops.reconciliation` per entity: source extracted = Bronze distinct = Silver + quarantined -> Gold. Mismatches are flagged for steward follow-up and shown on the *Pipelines* run-detail page. Payment files are also checked against the SHA-256 manifest before load, and a tampered file is rejected (tested).

## 10. Data sharing

`gov.data_sharing_agreement` holds four **template** agreements: internal source feeds, payment feed, NPIU aggregate events, and aggregate publication to the national data-sharing platform. All have status `placeholder`. External sharing is **not implemented**. Any publication must use the marts only, with small-cell suppression (n < 10) applied.

## 11. Open governance questions
Q-GOV-01: who are the actual data owners and stewards? Q-GOV-02: has the national classification scheme been adopted? Q-LEG-03: what are the statutory retention periods? Q-LEG-05: which data-subject rights apply? Q-GOV-03: who chairs the governance council? See `docs/requirements/03-stakeholder-questions.md`.
