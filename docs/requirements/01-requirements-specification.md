# Initial Requirements Specification (PROPOSED)

> **Status: PROPOSED, NOT VALIDATED BY DGIE.** Every requirement below was derived from public sources and from good practice. None of them has been approved by DGIE. The `Validation` column is `Proposed` for all requirements. It becomes `Validated` only after a sign-off workshop with the responsible stakeholder (see [03-stakeholder-questions.md](03-stakeholder-questions.md)).

Priority uses MoSCoW: **M**ust, **S**hould, **C**ould, **W**on't (this release).
"Prototype" shows whether the development prototype in this repository implements the requirement (Yes = implemented and tested, Partial = partly implemented, No = design only).

## A. Functional requirements

| ID | Description | Business justification | Responsible stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| FR-01 | Ingest visa application and decision records from the visa source on a schedule | Visa trends are a core management indicator | Visa & Permits Dept | M | A batch run loads all records changed since the last watermark. Row counts reconcile with the source within 0 discrepancies | Source access (U1), DSA | Source schema unknown | Yes |
| FR-02 | Ingest passport application and issuance records | Passport issuance trends | Passport Dept | M | Same as FR-01 | U1 | Same | Yes |
| FR-03 | Ingest residence and work permit applications and decisions | Permit trends and processing times | Visa & Permits Dept | M | Same as FR-01 | U1 | Same | Yes |
| FR-04 | Ingest border entry and exit movement events | Movement volumes by post and nationality | Border Management | M | Events loaded within the agreed latency. Duplicates removed by event natural key | U1, U10 | High volumes; clock drift at posts | Yes |
| FR-05 | Ingest flight-level API aggregates (no individual PNR data) | Air-arrival planning | NPIU | S | Only aggregate counts per flight per day are stored | Law 006/2024 review | Scope creep into PNR | Yes |
| FR-06 | Ingest payment and revenue transactions per service | Revenue reporting and reconciliation | Finance | M | Daily revenue reconciles to the source total (± 0) | Revenue system interface | Currency handling | Yes |
| FR-07 | Ingest citizenship application aggregates and decisions | Nationality service performance | Nationality Dept | S | Applications and decisions available by month and route | Organic Law 002/2021 | Sensitive data | Yes |
| FR-08 | Resolve one person across services to a pseudonymous key | Cross-service analytics without exposing identity | Data Governance | M | The same synthetic person across visa, permit and border produces one `person_key`. No raw identifier exists in Gold | Matching rules; legal basis | False matches | Yes |
| FR-09 | Maintain slowly changing dimensions for person attributes and reference data | Historical accuracy (for example, the nationality at the time of the event) | DW team | M | Changing a nationality creates a new SCD2 row and leaves facts tied to the old version | - | - | Yes |
| FR-10 | Provide an executive dashboard of aggregated KPIs | Management decision support | Senior management | M | KPIs listed in the reporting requirements, filterable by period and service | Gold marts | Misinterpretation | Yes |
| FR-11 | Provide pipeline monitoring (runs, durations, row counts, errors) | Operational assurance | ICT / DE | M | Each run shows its status, rows in and out, and an error message | Orchestrator | - | Yes |
| FR-12 | Provide data quality monitoring by dimension (completeness, validity and so on) | Trust in figures | Data Governance | M | Each rule shows its pass rate, failed rows and trend | DQ engine | - | Yes |
| FR-13 | Provide a metadata catalogue and business glossary | Shared understanding | Data Governance | M | Every Gold table and column has an owner, a description and a classification | - | Stale metadata | Yes |
| FR-14 | Provide lineage from source to dashboard metric | Auditability | Data Governance | M | For each Gold table, its upstream tables and the transforming job are visible | - | - | Yes |
| FR-15 | Provide a read-only SQL query explorer for authorised analysts | Ad-hoc analysis | Analysts | S | Only SELECT runs. DDL and DML are blocked. Timeout enforced. EXPLAIN available | Read-only role | Data exfiltration | Yes |
| FR-16 | Provide user and role management | Access control | Platform Admin | M | An admin can assign roles. Each change is audited | IdP (U8) | - | Yes |
| FR-17 | Export aggregated reports (CSV) subject to permission | Reporting | Management | S | Export is allowed only for roles holding `export` permission. The export is audited | - | Leakage | Yes |
| FR-18 | Publish approved aggregate datasets to the national data sharing platform | National Data Sharing Policy | Data Governance / RISA | C | An OpenAPI endpoint serves approved aggregates. Each consumer is linked to a DSA | Platform contract (U-INT-04) | Contract unknown | Partial (API only) |
| FR-19 | Forecast monthly application demand per service | Workforce planning | Planning / M&E | C | A forecast with documented MAPE on a holdout period. No individual-level output | 24+ months of history | Misuse as a decision tool | Yes (baseline) |
| FR-20 | Support data subject rights requests (access, rectification) traceable to a pseudonymous key | Law 058/2021 | DPO | M | The DPO can find where a subject's pseudonymous records reside via a re-identification service held by the DPO only | Key vault | Re-identification misuse | Partial (procedure + lookup table design) |

## B. Non-functional requirements

| ID | Description | Justification | Stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| NFR-01 | Availability of dashboards (proposed SLO 99.5% in business hours) | Management reliance | ICT | S | Measured monthly from health checks | Infra | Single point of failure | No |
| NFR-02 | Usability: dashboards understandable without SQL | Adoption | Management | M | UAT task success ≥ 90% | Training | - | Partial |
| NFR-03 | Maintainability: all transformations version-controlled and tested | Sustainability | DE | M | CI runs tests on every change | Git | - | Yes |
| NFR-04 | Portability: no proprietary lock-in in the core | Sovereignty, cost | ICT | M | Runs on open-source PostgreSQL on any approved host | - | - | Yes |
| NFR-05 | Localisation: English UI, with Kinyarwanda and French labels possible later | Official languages | Management | C | i18n keys used in the UI | - | - | No |
| NFR-06 | Observability: metrics, logs and traces for every service | Operations | ICT | S | Prometheus metrics endpoint, structured JSON logs | Monitoring stack | - | Partial |

## C. Technical requirements

| ID | Description | Justification | Stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| TR-01 | PostgreSQL ≥ 15 as the warehouse engine (prototype) | Open source, partitioning, RLS | DBA | M | All DDL runs on PG 15–17 | - | Scale limits beyond tens of TB | Yes |
| TR-02 | Python 3.11+ ingestion and transformation services | Ecosystem, skills | DE | M | Pipelines run from the CLI and the orchestrator | - | - | Yes |
| TR-03 | FastAPI backend with an OpenAPI 3.1 contract | Interoperability | Backend | M | `/openapi.json` available | - | - | Yes |
| TR-04 | Containerised deployment (Docker Compose for dev; Kubernetes optional) | Reproducibility | DevOps | M | `docker compose up` brings up the stack | Docker | - | Partial (not executed on build host) |
| TR-05 | Idempotent pipelines: a re-run produces no duplicates | Safety | DE | M | Running the same batch twice leaves Gold row counts unchanged | - | - | Yes |
| TR-06 | Schema evolution: new source columns do not break ingestion | Resilience | DE | M | An extra column lands in Bronze `payload` JSONB, and a schema drift event is logged | - | - | Yes |

## D. Data requirements

| ID | Description | Justification | Stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| DR-01 | Countries use ISO 3166-1 alpha-3 codes | Interoperability | Data Governance | M | 100% of country FKs resolve | Reference data | Legacy codes | Yes |
| DR-02 | Timestamps stored in UTC with the Africa/Kigali presentation | Consistency | DE | M | All `*_at` columns are `timestamptz` | - | - | Yes |
| DR-03 | No raw passport number, national ID, name or biometric data in Gold | Law 058/2021, minimisation | DPO | M | Automated test scans Gold columns. Zero matches against the PII column registry | - | - | Yes |
| DR-04 | Bronze is append-only and keeps the source payload for audit | Lineage | DE | M | No UPDATE or DELETE grants on Bronze for pipeline roles | - | Storage growth | Yes |
| DR-05 | Every Gold row is traceable to a pipeline run ID | Lineage | Data Governance | M | `etl_run_id` NOT NULL on facts | - | - | Yes |
| DR-06 | Reference data (visa types, fees) is versioned with effective dates | Policy changes | Visa Dept | M | SCD2 on `dim_visa_type` | - | - | Yes |

## E. Reporting requirements

| ID | Description | Justification | Stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| RR-01 | Applications received, processed, pending, approved and rejected by service and month | Performance | Management | M | Totals reconcile to the fact tables | FR-01..03 | - | Yes |
| RR-02 | Average and percentile (P50/P90) processing days by service | Service charter | Management | M | Matches a SQL reference query | - | - | Yes |
| RR-03 | Entries and exits by border post, nationality group and month | Border planning | Border Mgmt | M | - | FR-04 | Small-cell disclosure | Yes |
| RR-04 | Revenue by service, channel and month | Finance | Finance | M | - | FR-06 | - | Yes |
| RR-05 | Data quality and pipeline health scorecard | Trust | Data Governance | M | - | FR-11, FR-12 | - | Yes |
| RR-06 | Small-cell suppression: counts < 10 shown as "<10" on general dashboards | Re-identification risk | DPO | M | No published cell below the threshold | - | Utility loss | Yes |

## F. Security requirements

| ID | Description | Justification | Stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| SR-01 | Authentication with MFA (TOTP) for all users | Zero trust | Security | M | Login without a valid TOTP fails for MFA-enrolled users | IdP | - | Yes |
| SR-02 | Role-based access control with least privilege | Law 058/2021 | Security | M | Access-control tests pass for every role × endpoint | - | Role creep | Yes |
| SR-03 | Row-level security on sensitive facts by organisational unit | Need to know | Security | M | A border-post analyst sees only their posts' rows | - | - | Yes |
| SR-04 | Column-level security: the pseudonymous key hidden from viewer roles | Minimisation | DPO | M | `SELECT person_key` fails for `ridwip_viewer` | - | - | Yes |
| SR-05 | TLS 1.2+ in transit; encryption at rest | Confidentiality | Security | M | TLS config in deployment, plus disk or volume encryption | Infra | - | No (deployment config) |
| SR-06 | Immutable, hash-chained audit log | Accountability | Security Auditor | M | Tampering with any audit row breaks chain verification | - | - | Yes |
| SR-07 | Secrets never in source code | Security | DevOps | M | Secrets read from env or vault. A secret scan in CI | Vault | - | Yes |
| SR-08 | The query explorer blocks DDL, DML and multi-statements and enforces a timeout | Integrity | Security | M | Security tests pass | - | Bypass | Yes |

## G. Legal and regulatory requirements

| ID | Description | Justification | Stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| LR-01 | Personal data stored and processed in Rwanda only | Law 058/2021 (Art. 50, per secondary sources) | DPO / Legal | M | The deployment inventory lists in-country locations only | Hosting (U5) | - | No (deployment decision) |
| LR-02 | DPIA completed before production | Law 058/2021 | DPO | M | Signed DPIA | - | Delay | Partial (draft provided) |
| LR-03 | Processing register maintained | Law 058/2021 | DPO | M | Register entry per processing purpose | - | - | Partial (draft) |
| LR-04 | API/PNR data used only for purposes allowed by Law 006/2024 | Purpose limitation | NPIU / Legal | M | Only flight aggregates stored | Legal review | - | Yes |
| LR-05 | Retention schedule per table, with automated purge or archive | Storage limitation | DPO / Records | M | Retention job removes expired Bronze partitions | Legal retention periods (UNKNOWN) | - | Yes (mechanism; periods are placeholders) |
| LR-06 | Data sharing agreement per external feed | National Data Sharing Policy | Data Governance | M | Every source in the catalogue has a DSA reference | - | - | Yes |

## H. Integration requirements

| ID | Description | Justification | Stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| IR-01 | Pull from relational sources via read replica and watermark or CDC | Avoid load on OLTP | DBA | M | No direct queries on the primary OLTP | Replica | - | Yes (watermark) |
| IR-02 | Accept secure file drops (CSV, JSON, XML) with checksum manifests | Legacy and Excel feeds (S21) | DE | M | A file with a bad checksum is rejected and logged | SFTP | - | Yes |
| IR-03 | Accept events from a message queue for API aggregates | Event-driven feeds | DE | C | A consumer is idempotent on message ID | Broker | - | Partial (file-based event simulation) |
| IR-04 | Expose aggregates via REST (OpenAPI) | Data Hub | Backend | S | - | - | - | Yes |

## I. Performance and scalability requirements (proposed SLOs; validate against real workloads)

| ID | Description | Justification | Stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| PR-01 | Executive dashboard KPI queries P95 < 2 s on 1M-row facts | Usability | Management | S | Benchmark in [../testing/performance-results.md](../testing/performance-results.md) | Materialised views | - | Yes (measured) |
| PR-02 | Nightly batch completes in < 1 h at the "large" synthetic scale | Freshness | DE | S | Measured | - | - | Yes (measured) |
| PR-03 | Horizontal read scaling through replicas | Growth | DBA | C | Design | - | - | No |

## J. Business continuity requirements

| ID | Description | Justification | Stakeholder | Pri | Acceptance criteria | Dependencies | Risks | Prototype |
|---|---|---|---|---|---|---|---|---|
| BC-01 | RPO ≤ 24 h for Gold, ≤ 1 h for Bronze landing (proposed) | Recovery | ICT | M | Restore test proves it | Backups | - | Partial (backup scripts) |
| BC-02 | RTO ≤ 8 h for dashboards (proposed) | Continuity | ICT | S | DR drill | Secondary site | - | No |
| BC-03 | The warehouse can be rebuilt from Bronze | Resilience | DE | M | A full refresh rebuilds Silver and Gold identically | - | - | Yes |
| BC-04 | Encrypted off-site backups in a second in-country site | Data residency | ICT | M | - | Second site (U5) | - | No |
