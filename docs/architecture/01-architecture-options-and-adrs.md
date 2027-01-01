# Architecture options, recommendation and decision records

> **Status: PROPOSED.** This is a development prototype built on synthetic data. It is not an approved DGIE system. Hosting, products and integration contracts must be confirmed by DGIE, RISA and NCSA (see unknowns U1–U10 in [../research/01-institutional-legal-research.md](../research/01-institutional-legal-research.md)).

## 1. Decision drivers

| Driver | What it means for the design | Source |
|---|---|---|
| Data sovereignty and residency | Personal data stays in Rwanda unless the NCSA authorises a transfer. No architecture may *depend* on a foreign cloud region | Law 058/2021 (research S8–S10), assumption A2 |
| Sensitivity | Immigration, nationality and refugee data are highly sensitive. The analytical store must be separate from operational systems and hold minimised, pseudonymised data | Engineering rules 7–9 |
| Institutional ownership | DGIE must be able to operate, audit and change the platform with local skills, without a single-vendor lock-in | A6 |
| Interoperability | Integrate through the government interoperability platform and data hub (National Data Sharing Policy 2025) using documented contracts | S19–S21 |
| Scale (illustrative) | Tens of millions of movement rows per year are plausible for a national border system. Volumes are UNKNOWN (U3); the design must scale out without a redesign | A3 |
| Availability and DR | Management reporting is not life-critical. A proposed RPO of 15 minutes and RTO of 4 hours is sufficient (BC-01..04) | Requirements |
| Cost | Prefer open-source components with large communities. Licence spend needs a business case | A6 |
| Auditability | Every figure traces back to its source records, and every access is logged | LR-04, SR-06 |

## 2. Options evaluated

Scores run 1 (poor) to 5 (strong) against the drivers. Weights reflect a national government context.

| Criterion (weight) | A. Traditional 3-tier EDW | B. Cloud-native DW (SaaS) | C. Lakehouse (object storage + open tables) | D. Medallion on a relational EDW | E. Data Vault 2.0 core | F. Hybrid on-prem + private cloud |
|---|---|---|---|---|---|---|
| Sovereignty / residency (×3) | 5 | 2 (needs an in-country region; UNKNOWN) | 4 if self-hosted | 5 | 5 | 5 |
| Security and fine-grained access (×3) | 4 | 4 | 3 (RLS/CLS depend on the engine) | 5 (database-enforced RLS/CLS) | 4 | 4 |
| Skills / operability (×2) | 4 | 4 | 2 (Spark, object storage, catalogue) | 4 | 2 (hubs/links/satellites) | 3 |
| Scalability (×2) | 3 | 5 | 5 | 3 -> 4 with partitioning and scale-out options | 4 | 4 |
| Cost (×1) | 4 | 2 (consumption pricing) | 3 | 5 | 3 | 3 |
| Interoperability / open standards (×2) | 4 | 3 | 5 | 4 | 4 | 4 |
| Auditability and lineage (×2) | 3 | 3 | 4 | 4 (append-only Bronze, lineage registry) | 5 | 4 |
| Time to value (×1) | 3 | 5 | 2 | 4 | 2 | 3 |
| **Weighted total (/80)** | 64 | 55 | 58 | **73** | 61 | 64 |

Notes on each option:

- **A. Traditional three-tier EDW.** Staging, then an integrated warehouse, then marts, often on a commercial RDBMS. It is proven, but it tends to fuse raw and cleansed data, which weakens reprocessing and lineage.
- **B. Cloud-native SaaS warehouse.** It scales and starts fast. Its suitability depends entirely on whether an in-country region and a legal basis for processing exist, which are both UNKNOWN. It also creates consumption-cost and exit-cost exposure. It is not excluded for *non-personal* aggregates in future.
- **C. Lakehouse.** Object storage plus open table formats (Iceberg or Delta) and a distributed engine. It is attractive at petabyte scale and for unstructured data. Here it adds Spark, object storage and catalogue operations that the volumes do not yet justify, and fine-grained row security is engine-specific.
- **D. Medallion on a relational EDW (recommended).** Bronze (raw, append-only), Silver (conformed, pseudonymised 3NF) and Gold (Kimball star schemas), with marts and a semantic layer on PostgreSQL. It gives clear quality contracts between layers, database-enforced security and a single skill set. It scales through partitioning, read replicas and, later, a columnar or MPP engine behind the same semantic layer (ADR-005).
- **E. Data Vault 2.0.** Excellent for auditable integration of many volatile sources. It is harder for a new team to operate and query, and it needs a mart layer anyway. Deferred (ADR-002).
- **F. Hybrid on-premises + private cloud.** This is a *deployment* pattern rather than a data architecture. It is the recommended *hosting* model: primary in a government data centre, DR in a second in-country site or an approved private cloud (ADR-008).

## 3. Recommendation

**A Medallion-layered enterprise data warehouse on PostgreSQL**, combining an Inmon-style integrated Silver layer with a Kimball galaxy (fact-constellation) Gold layer, **deployed in a hybrid in-country topology** (primary and DR sites).

The 12 layers required by the brief map onto the implementation as follows:

| # | Required layer | Implementation in this repository |
|---|---|---|
| 1 | Source systems | Mock schemas `visa_sys`, `passport_sys`, `permit_sys`, `border_sys`, `nationality_sys` + payment files + flight-aggregate events ([database/source](../../database/source)) |
| 2 | Data ingestion | Connectors: watermark/CDC-ready relational, SFTP-style CSV with SHA-256 manifest, event stream consumer ([ingestion](../../ingestion)) |
| 3 | Staging area | `staging.*` UNLOGGED landing tables, truncated per batch |
| 4 | Raw data layer | `bronze.*` append-only JSONB with record hash and run id |
| 5 | Cleansed and validated layer | `silver.*` standardised entities + `silver.quarantine` |
| 6 | Integrated data layer | `silver.person`, `person_xref`, `identity_token` (entity resolution, golden record) |
| 7 | Enterprise data warehouse | `gold.*` conformed dimensions and facts |
| 8 | Data marts | `mart_ops`, `mart_border`, `mart_revenue`, `mart_strategic` (materialised views + secured views) |
| 9 | Semantic and metrics layer | `semantic.metric` + the API's metric query builder |
| 10 | Business intelligence layer | Next.js console (dashboards). Superset or Power BI can connect to the marts with the same roles |
| 11 | Analytics and reporting layer | Forecast service, CSV exports, query explorer |
| 12 | Governance and security layer | `gov.*` catalogue, lineage, glossary, DSAs, retention; `audit.*` hash chain; roles, RLS and CLS |

## 4. Architecture decision records

Each ADR states the context, the decision, the alternatives considered and the consequences. Status values: *Accepted (prototype)* means it is implemented here and still needs institutional validation.

### ADR-001: Layered Medallion EDW on a relational engine
- **Context:** sensitive, structured, multi-source data; a need for lineage and reprocessing; local skills.
- **Decision:** Bronze -> Silver -> Gold -> marts -> semantic layer, in separate PostgreSQL schemas, each with its own grants.
- **Alternatives:** single-layer warehouse (fast, no reprocessing); lakehouse (operational overhead).
- **Consequences:** storage is duplicated across layers, mitigated by Bronze retention (RAW-90D placeholder) and partitioning. Any Gold figure can be rebuilt from Bronze.
- **Status:** Accepted (prototype).

### ADR-002: Kimball Gold with an Inmon-lite Silver; Data Vault deferred
- **Context:** BI users need simple star schemas. Integration needs a normalised layer. The number of sources is small (7 in the prototype).
- **Decision:** a 3NF Silver layer, conformed dimensions and four fact tables in Gold (galaxy schema).
- **Re-evaluate Data Vault when:** more than about 10 sources with frequent schema change are confirmed, or regulators require full bitemporal history of every source attribute.
- **Status:** Accepted (prototype).

### ADR-003: Pseudonymisation at the Silver boundary with a keyed HMAC
- **Decision:** document numbers, national IDs and name keys are replaced by HMAC-SHA256 tokens keyed with a secret pepper held outside the database (session GUC `ridwip.pepper`, sourced from a secrets manager in production). Raw identifiers never leave Bronze. Gold carries only surrogate keys and a derived pseudonymous `person_pid`.
- **Alternatives:** plain hashing (vulnerable to dictionary attacks on low-entropy IDs); encryption (reversible, so key custody becomes critical); tokenisation vault (strong, but an extra system).
- **Consequences:** re-identification needs both the pepper and Bronze access, which are restricted to the DPO and ETL. Rotating the pepper requires re-tokenising Silver (documented procedure).
- **Status:** Accepted (prototype). `silver.tok()` fails closed when the pepper is missing (tested).

### ADR-004: Database-enforced authorisation (RBAC + ABAC scope, RLS, CLS)
- **Decision:** the API logs in as a role with no data privileges and, per request, runs `SET LOCAL ROLE` to a mapped NOLOGIN role and sets the organisational scope GUC. Row-level security on facts and security-barrier mart views enforce scope. Column privileges hide restricted columns.
- **Why:** a bug in application code cannot widen access, and BI tools connecting directly get the same rules.
- **Status:** Accepted (prototype), tested in `tests/security`.

### ADR-005: PostgreSQL as the reference engine, with a scale-out path
- **Decision:** PostgreSQL 17 with declarative partitioning, BRIN and B-tree indexes, materialised views and parallel query.
- **Scale-out path (in order):** read replicas for BI -> Citus (distributed PostgreSQL, same SQL and roles) or a columnar store (for example ClickHouse) for very large marts behind the unchanged semantic layer.
- **Alternatives:** SQL Server or Oracle (capable, but licensed; acceptable if DGIE already operates them; the DDL is mostly portable).
- **Status:** Accepted (prototype). Measured performance is in [../testing/performance-results.md](../testing/performance-results.md).

### ADR-006: Batch-first ingestion; streaming only for genuine event feeds
- **Decision:** daily (or hourly) incremental batches by watermark. A log-based CDC connector (logical replication or Debezium) is the production replacement and emits the same `SourceRecord`. A message consumer is used for flight-level API aggregates only.
- **Why not Kafka now:** no requirement for sub-minute dashboards has been confirmed. Kafka adds a cluster to operate. Revisit if near-real-time border dashboards become a confirmed requirement.
- **Status:** Accepted (prototype).

### ADR-007: Reference orchestrator in Python; Airflow for production
- **Decision:** a small dependency-aware runner (`orchestration/runner.py`) executes the DAG with per-task transactions, retries, a quality gate and audit. An equivalent Airflow DAG is provided for production scheduling (`orchestration/airflow/dags/ridwip_daily.py`, not executed in this environment).
- **Status:** Accepted (prototype).

### ADR-008: Hybrid in-country hosting with an active–passive DR site
- **Decision:** primary site in a government data centre. A streaming replica plus WAL archive go to a second in-country site. Backups are encrypted and copied to an immutable store.
- **Status:** Proposed. The hosting environment is UNKNOWN (U5).

### ADR-009: Aggregate-only analytics and small-cell suppression
- **Decision:** dashboards, exports and the strategic mart expose only aggregates. Cells below 10 are suppressed (the threshold is a proposal to be agreed with the DPO and NISR practice). Case-level access stays in operational systems.
- **Status:** Accepted (prototype).

### ADR-010: Flight-level aggregates only from API/PNR
- **Decision:** the warehouse never stores passenger-level API or PNR data. The NPIU domain publishes per-flight counts, and an allow-list consumer drops any other field.
- **Status:** Accepted (prototype). The legal basis must be confirmed (Law 006/2024, M.O. 001/01).

### ADR-011: Contract-based extraction (allow-list) and schema-drift reporting
- **Decision:** only columns declared in `ops.source_contract` are extracted. New source columns are recorded in `ops.schema_drift_event` and ignored until the contract is revised with DPO review. Contract-excluded columns (for example applicant e-mail, officer ID) are never read.
- **Status:** Accepted (prototype). Tested by `test_schema_drift_detected`.

### ADR-012: Deterministic entity resolution only
- **Decision:** link records that share a keyed identity token (document, national ID, or name and date of birth). No probabilistic or fuzzy matching is used.
- **Consequences:** precision is 1.00 on synthetic ground truth. Recall is 0.76–0.91, because travellers who use different documents and carry no name in the border feed stay separate. Probabilistic matching would need human review and a DPIA update before it could be introduced.
- **Status:** Accepted (prototype).

### ADR-013: No autonomous decisions and no risk profiling
- **Decision:** analytics are descriptive, or predictive at aggregate level for planning. No model scores individuals, nationality is never a risk feature, and no output triggers an action on a person.
- **Status:** Accepted (mandatory).
