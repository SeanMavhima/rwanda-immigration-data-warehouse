# RIDWIP core deliverables: requirements, design, tables, data movement, queries

This document answers the five required parts of the project in one place:

1. [Requirements](#1-requirements)
2. [Design, and the data it uses](#2-design-and-the-data-it-uses)
3. [Tables and block diagrams, with their relationships](#3-tables-and-block-diagrams-with-their-relationships)
4. [Data movement process](#4-data-movement-process)
5. [How a query works](#5-how-a-query-works)

Each part gives the essentials here and links to the detailed document behind it. Diagrams are written in Mermaid, so they render on GitHub and in the VS Code Markdown preview. Rendered SVG versions of the formal diagrams are in [../diagrams/](../diagrams/README.md).

> RIDWIP is an academic prototype. It is not an official DGIE system and uses no DGIE data. Every person-level record is synthetic. Public facts (offices, border posts, missions, holidays) come from cited public sources.

---

## 1. Requirements

### 1.1 The problem
The Directorate General of Immigration and Emigration (DGIE) runs separate systems for visas, passports, permits, citizenship, border crossings, payments and consular services abroad. Management has no single place to see:
- how many applications arrive and how fast they are decided;
- how many people cross each border post;
- how much revenue each service earns;
- how the 112 service points (offices, border posts, missions) are performing.

RIDWIP is a data warehouse that integrates those systems into one trusted, pseudonymised, aggregate view for decision makers.

### 1.2 Requirement groups
The full specification has 69 requirements, each with a justification, owner, MoSCoW priority, acceptance test and implementation status. Summary:

| Group | Count | Examples | Implemented in the prototype |
|---|---|---|---|
| Functional (FR) | 20 | Ingest each source (FR-01..07); resolve one person across services to a pseudonymous key (FR-08); SCD history (FR-09); dashboards, DQ, catalogue, lineage, query explorer (FR-10..15) | 18 full, 2 partial |
| Non-functional (NFR) | 6 | Usable without SQL; version-controlled and tested; no vendor lock-in | 2 full, 2 partial |
| Technical (TR) | 6 | PostgreSQL ≥ 15; FastAPI with OpenAPI; idempotent re-runs; schema drift tolerated | 5 full, 1 partial |
| Data (DR) | 6 | ISO 3166 alpha-3 countries; UTC timestamps; **no raw passport number, ID or name in Gold**; append-only Bronze; run ID on every fact | 6 of 6 |
| Reporting (RR) | 6 | Applications by status and month; P50/P90 processing days; movements by post and nationality; revenue; **small-cell suppression below 10** | 6 of 6 |
| Security (SR) | 8 | MFA; RBAC; row-level security by organisation unit; hidden person keys; hash-chained audit; guarded SQL explorer | 7 of 8 |
| Legal (LR) | 6 | Data stays in Rwanda (Law 058/2021); DPIA; retention; API/PNR purpose limitation (Law 006/2024) | 3 full, 2 partial |
| Integration (IR) | 4 | Pull from read replicas; checksummed file drops; idempotent event consumer; REST for aggregates | 3 full, 1 partial |
| Performance (PR) | 3 | Dashboard P95 < 2 s on 1M-row facts; nightly batch < 1 h | 2 of 3 (measured) |
| Continuity (BC) | 4 | RPO/RTO targets; rebuild the warehouse from Bronze | 1 full, 1 partial |

### 1.3 Business questions the warehouse must answer
| # | Question | Answered by |
|---|---|---|
| Q1 | How many visa, passport and permit applications did we receive, approve and reject per month and service? | `mart_ops.application_monthly` |
| Q2 | How many days does each service take (average, P50, P90), and what share meets the service-charter target? | `mart_ops.processing_time_monthly` |
| Q3 | How many entries and exits were there per border post, nationality and month? At what hours are posts busiest? | `mart_border.movement_daily`, `hourly_profile` |
| Q4 | How much revenue did each service and channel earn, in RWF and USD? | `mart_revenue.revenue_daily` |
| Q5 | How large is the backlog at each office, and how much of it is past the target? | `gold.fact_application_backlog_monthly` |
| Q6 | How long do passports printed in Kigali take to reach and be collected at each mission abroad? | `mart_network.mission_dispatch_monthly` |
| Q7 | How long do people wait at each office's queue? | `mart_network.office_queue_monthly` |
| Q8 | Can the figures be trusted? | DQ results, reconciliation, lineage |

### 1.4 Constraints applied to every requirement
- No real data and no connection to government systems.
- No biometrics, names or raw document numbers in analytical layers.
- No profiling of individuals or nationalities, and no automated decisions.
- Aggregates below 10 are shown as "<10" on general dashboards.

**Detail:** [requirements/01-requirements-specification.md](requirements/01-requirements-specification.md) (full list), [requirements/02-stakeholders-processes-usecases-rtm.md](requirements/02-stakeholders-processes-usecases-rtm.md) (stakeholders, use cases, traceability matrix), [requirements/03-stakeholder-questions.md](requirements/03-stakeholder-questions.md) (open questions for DGIE).

---

## 2. Design, and the data it uses

### 2.1 Design approach
RIDWIP uses a **medallion architecture** (Bronze, Silver, Gold) with **Kimball star schemas** in Gold:

| Decision | Choice | Why |
|---|---|---|
| Overall pattern | Medallion layers on one PostgreSQL warehouse | Each layer has one job, and any layer can be rebuilt from the one below |
| Integrated layer (Silver) | Normalised (3NF) and cleansed | Removes duplicates and conflicts once, before modelling |
| Presentation layer (Gold) | Kimball dimensional model: conformed dimensions shared by all facts | Simple, fast queries; consistent KPIs across departments |
| Marts | Materialised aggregates behind views | Dashboards read small pre-computed tables; the view adds security filters |
| Load style | ELT: load raw, then transform with SQL inside the database | The database's optimiser and transactions do the heavy work |
| Identity | HMAC tokens and a pseudonymous `person_pid` | People can be counted across services without being identifiable |
| Data Vault | Evaluated, deferred | Too much overhead for the current number of sources (ADR in the architecture doc) |

### 2.2 Where the design's data comes from
The design draws on data from several places. Public reference data is real and cited; person-level transactions are synthetic.

| Data | Origin | Real or synthetic | Where it lives |
|---|---|---|---|
| DGIE offices, 25 border posts, airports and lake ports | DGIE public website (migration.gov.rw) | Real public list; volumes fictional | `ref.org_unit`, `ref.border_post` |
| 50 missions abroad, 13 honorary consulates, accreditation to 146 countries | MINAFFET website, mission websites, published accreditation lists | Real public facts, each with its source | `ref.mission_accreditation`, `ref.reference_source` |
| One-stop border post dates (Rusizi II, Kagitumba, Gatuna, Rusumo) | MININFRA news, TradeMark Africa | Real public facts | SCD2 versions of `dim_border_post` |
| Public holidays and Umuganda days 2022–2027 | gov.rw, Office Holidays, Swiss FDFA | Real | `ref.public_holiday`, `dim_date` |
| Countries and codes | ISO 3166-1 | Real standard | `ref.country` |
| World map geometry | Natural Earth (bundled locally) | Real, public domain | Console world map |
| Applications, crossings, payments, consular cases, queue tickets, flights | `synthetic-data/generate.py` (seeded, scales from 400 to 1M events) | **Synthetic** | Mock source database `ridwip_source` |
| Fees and FX rates | Illustrative values | **Illustrative** | `ref.service_category`, `ref.fx_rate` |

The single source of truth for the network reference data is [common/network.py](../common/network.py). The research behind it, with every URL and a confidence rating, is in [research/02-service-network-research.md](research/02-service-network-research.md).

### 2.3 Taking data from any source
The design does not depend on where data comes from. Every source, whatever its format, is turned into the same record shape and goes through the same loader:

```python
# ingestion/connectors/base.py
@dataclass(frozen=True)
class SourceRecord:
    source_pk: str                    # the record's key in its source
    source_updated_at: datetime | None
    payload: dict[str, Any]           # the record, as JSON

class Connector(Protocol):
    entity: str
    source_system: str
    def batches(self) -> Iterator[list[SourceRecord]]: ...
```

| Source type | Connector | Status |
|---|---|---|
| Relational database (replica) | `postgres_watermark.py`: reads only allow-listed columns changed since the last watermark | Implemented |
| CSV / secure file drop | `csv_file.py`: checks a SHA-256 manifest and row count before loading | Implemented |
| JSON events / message stream | `api_event_consumer.py`: drops duplicate message IDs and non-allow-listed fields | Implemented |
| REST API, XML, Kafka, government interoperability platform | Same `Connector` interface | Designed |

To add a new source: write a connector that yields `SourceRecord` batches, register its column contract in `ops.source_contract`, and add a Silver standardisation step. Nothing downstream changes.

### 2.4 Architecture block diagram

```mermaid
flowchart LR
  subgraph SRC["Source systems (mock)"]
    S1[Visa]:::s
    S2[Passport]:::s
    S3[Permits]:::s
    S4[Citizenship]:::s
    S5[Border crossings]:::s
    S6[Consular cases<br/>at 50 missions]:::s
    S7[Queue tickets]:::s
    S8[Payments CSV]:::s
    S9[Flight events JSON]:::s
  end
  subgraph ING["Ingestion"]
    C[Connectors<br/>contract + checksum + dedup]
  end
  subgraph DW["PostgreSQL warehouse"]
    B[(Bronze<br/>raw JSONB,<br/>append-only)]
    SV[(Silver<br/>cleansed 3NF,<br/>tokenised)]
    G[(Gold<br/>star schemas)]
    M[(Marts<br/>aggregates)]
    SEM[(Semantic<br/>23 metrics)]
    GOV[(ops / gov / audit<br/>DQ, lineage, catalogue)]
  end
  subgraph APP["Applications"]
    API[FastAPI<br/>auth, RBAC, RLS scope]
    UI[Next.js console<br/>dashboards, maps, SQL explorer]
  end
  SRC --> C --> B --> SV --> G --> M --> SEM --> API --> UI
  G -.-> API
  GOV -.- B & SV & G
  classDef s fill:#eef,stroke:#669
```

**Detail:** [architecture/01-architecture-options-and-adrs.md](architecture/01-architecture-options-and-adrs.md), [architecture/02-architecture-views.md](architecture/02-architecture-views.md), [data-model/01-modelling-approach-and-conceptual-model.md](data-model/01-modelling-approach-and-conceptual-model.md), [etl-elt/source-catalogue.md](etl-elt/source-catalogue.md).

---

## 3. Tables and block diagrams, with their relationships

### 3.1 Schemas (one per layer or purpose)

| Schema | Layer | What it holds | Main tables |
|---|---|---|---|
| `staging` | Landing | Temporary copies of each batch | one UNLOGGED table per entity |
| `bronze` | Raw | Every version of every source record, unchanged | `bronze.visa_application`, `bronze.border_crossing`, … |
| `silver` | Integrated | Cleansed, typed, de-duplicated entities; resolved persons; quarantined rows | 18 tables, e.g. `silver.person`, `silver.border_crossing`, `silver.quarantine` |
| `ref` | Reference | Countries, geography, organisation units, posts, services, fees, FX, holidays, code maps | 15 tables |
| `gold` | Dimensional | 18 dimensions, 10 facts, 3 bridges, 5 fact views | see 3.3–3.5 |
| `mart_ops`, `mart_border`, `mart_revenue`, `mart_strategic`, `mart_network` | Marts | Pre-aggregated materialised views plus secured views | 13 materialised views |
| `semantic` | Metrics | Governed metric definitions | `semantic.metric` |
| `ops`, `gov`, `audit`, `app` | Control | Runs, watermarks, DQ, catalogue, lineage, audit chain, users and roles | — |

Every table and column, with keys, types, classification and retention, is in the generated [data-model/03-table-dictionary.md](data-model/03-table-dictionary.md).

### 3.2 Silver: how source records become one person
Different systems hold the same person under different IDs. Silver links them.

```mermaid
erDiagram
  PERSON ||--o{ PERSON_XREF : "is known in sources as"
  PERSON_XREF ||--o{ IDENTITY_TOKEN : "has match tokens"
  PERSON ||--o{ PERSON_MERGE_LOG : "absorbed (merges)"
  PERSON_XREF ||--o| VISA_APPLICANT : "source_person_id"
  VISA_APPLICANT ||--o{ VISA_APPLICATION : applicant_id
  VISA_APPLICATION }o--|| APPLICATION_STATUS : "status_code (ref)"
  VISA_APPLICANT }o--|| COUNTRY : "nationality_iso3 (ref)"
  BORDER_CROSSING }o--|| COUNTRY : "nationality_iso3 (ref)"
  BORDER_CROSSING |o--o| BORDER_CROSSING : "duplicate_of (double scan)"
  PAYMENT }o--|| SERVICE : "service_code (ref)"
  PERSON {
    text person_uid PK
    text person_pid "pseudonymous key used in Gold"
    char sex
    date birth_date
    char nationality_iso3
  }
  PERSON_XREF {
    text source_system PK
    text source_person_id PK
    text person_uid FK
  }
  IDENTITY_TOKEN {
    text source_system PK
    text source_person_id PK
    text token_type PK "DOC, NID, NMDOB"
    text token PK "HMAC, not reversible"
  }
  BORDER_CROSSING {
    uuid event_id PK
    text post_code
    text direction
    timestamptz event_ts
    text doc_token
    uuid duplicate_of
  }
```

Rows that fail validation go to `silver.quarantine` with their reasons, linked to the run (`etl_run_id → ops.etl_run`).

### 3.3 Gold star 1: applications and revenue

```mermaid
erDiagram
  FACT_APPLICATION }o--|| DIM_SERVICE : service_sk
  FACT_APPLICATION }o--|| DIM_SERVICE_CATEGORY : "service_category_sk (SCD2: fees by date)"
  FACT_APPLICATION }o--|| DIM_PERSON : "person_sk (SCD2, hidden from viewers)"
  FACT_APPLICATION }o--|| DIM_COUNTRY : "nationality_sk"
  FACT_APPLICATION }o--|| DIM_ORGANISATION : organisation_sk
  FACT_APPLICATION }o--|| DIM_CHANNEL : channel_sk
  FACT_APPLICATION }o--|| DIM_APPLICATION_STATUS : status_sk
  FACT_APPLICATION }o--|| DIM_AGE_BAND : age_band_sk
  FACT_APPLICATION }o--|| DIM_DATE : "submitted / decision / issued date (role-playing)"
  FACT_REVENUE }o--|| DIM_SERVICE : service_sk
  FACT_REVENUE }o--|| DIM_CHANNEL : channel_sk
  FACT_REVENUE }o--|| DIM_DATE : date_key
  FACT_APPLICATION_BACKLOG_MONTHLY }o--|| DIM_ORGANISATION : organisation_sk
  FACT_APPLICATION_BACKLOG_MONTHLY }o--|| DIM_SERVICE : service_sk
  FACT_APPLICATION_BACKLOG_MONTHLY }o--|| DIM_DATE : snapshot_date_key
  FACT_PERMIT_STOCK_MONTHLY }o--|| DIM_SERVICE_CATEGORY : service_category_sk
  FACT_PERMIT_STOCK_MONTHLY }o--|| DIM_COUNTRY : nationality_sk
  FACT_PERMIT_STOCK_MONTHLY }o--|| DIM_DATE : snapshot_date_key
  DIM_PERSON ||--o{ BRIDGE_PERSON_NATIONALITY : person_sk
  BRIDGE_PERSON_NATIONALITY }o--|| DIM_COUNTRY : nationality_sk
  FACT_APPLICATION {
    bigint application_sk PK
    text application_nk "natural key"
    int application_count
    bool is_approved
    numeric processing_days
    bool within_charter_target
    numeric fee_amount_usd
  }
  FACT_REVENUE {
    bigint revenue_sk PK
    text payment_nk "degenerate"
    numeric amount_usd
    numeric amount_rwf
    bool is_reversal
  }
  FACT_APPLICATION_BACKLOG_MONTHLY {
    date snapshot_month PK
    int organisation_sk PK
    int service_sk PK
    int backlog_open "semi-additive"
    int backlog_over_target
  }
```

### 3.4 Gold star 2: border and flights

```mermaid
erDiagram
  FACT_BORDER_MOVEMENT }o--|| DIM_DATE : date_key
  FACT_BORDER_MOVEMENT }o--|| DIM_TIME : time_key
  FACT_BORDER_MOVEMENT }o--|| DIM_BORDER_POST : "border_post_sk (SCD2)"
  FACT_BORDER_MOVEMENT }o--|| DIM_ORGANISATION : organisation_sk
  FACT_BORDER_MOVEMENT }o--|| DIM_PERSON : "person_sk (hidden from viewers)"
  FACT_BORDER_MOVEMENT }o--|| DIM_COUNTRY : nationality_sk
  FACT_BORDER_MOVEMENT }o--|| DIM_DOCUMENT_TYPE : document_type_sk
  FACT_BORDER_MOVEMENT }o--|| DIM_MOVEMENT_PROFILE : "junk: direction x mode"
  FACT_BORDER_MOVEMENT }o--|| DIM_AGE_BAND : age_band_sk
  FACT_FLIGHT_MOVEMENT }o--|| DIM_DATE : date_key
  FACT_FLIGHT_MOVEMENT }o--|| DIM_TIME : time_key
  FACT_FLIGHT_MOVEMENT }o--|| DIM_BORDER_POST : "border_post_sk (airport)"
  FACT_BORDER_MOVEMENT {
    date movement_date PK "monthly partition key"
    bigint movement_sk PK
    uuid event_id "degenerate"
    smallint movement_count
    bool is_late_arrival
  }
  FACT_FLIGHT_MOVEMENT {
    bigint flight_movement_sk PK
    varchar direction
    int passengers_total "aggregate only, no PNR"
    int crew_total
  }
```

### 3.5 Gold star 3: service network (offices and missions)

```mermaid
erDiagram
  FACT_CONSULAR_SERVICE }o--|| DIM_ORGANISATION : "organisation_sk (mission)"
  FACT_CONSULAR_SERVICE }o--|| DIM_CONSULAR_REQUEST_TYPE : request_type_sk
  FACT_CONSULAR_SERVICE }o--|| DIM_SERVICE : service_sk
  FACT_CONSULAR_SERVICE }o--|| DIM_COUNTRY : nationality_sk
  FACT_CONSULAR_SERVICE }o--|| DIM_CHANNEL : channel_sk
  FACT_CONSULAR_SERVICE }o--|| DIM_DATE : "requested / appointment / completed"
  FACT_DOCUMENT_DISPATCH }o--|| DIM_ORGANISATION : "organisation_sk (destination mission)"
  FACT_DOCUMENT_DISPATCH }o--|| DIM_DATE : "printed / dispatched / received / collected"
  FACT_OFFICE_VISIT }o--|| DIM_ORGANISATION : organisation_sk
  FACT_OFFICE_VISIT }o--|| DIM_SERVICE : service_sk
  FACT_OFFICE_VISIT }o--|| DIM_CHANNEL : channel_sk
  FACT_OFFICE_VISIT }o--|| DIM_DATE : date_key
  FACT_OFFICE_VISIT }o--|| DIM_TIME : time_key
  FACT_SERVICE_COVERAGE }o--|| DIM_ORGANISATION : organisation_sk
  FACT_SERVICE_COVERAGE }o--|| DIM_SERVICE : service_sk
  FACT_SERVICE_COVERAGE }o--|| DIM_DATE : valid_from_date_key
  DIM_ORGANISATION ||--o{ BRIDGE_ORG_HIERARCHY : "ancestor_sk"
  DIM_ORGANISATION ||--o{ BRIDGE_ORG_HIERARCHY : "descendant_sk"
  DIM_ORGANISATION ||--o{ BRIDGE_MISSION_COUNTRY : "organisation_sk"
  BRIDGE_MISSION_COUNTRY }o--|| DIM_COUNTRY : "country_sk (served country)"
  FACT_CONSULAR_SERVICE {
    bigint consular_sk PK
    smallint request_count
    bool is_no_show
    numeric turnaround_days
  }
  FACT_DOCUMENT_DISPATCH {
    bigint dispatch_sk PK
    text pouch_ref "diplomatic bag"
    numeric transit_days
    numeric end_to_end_days
  }
  FACT_OFFICE_VISIT {
    date visit_date PK "monthly partition key"
    bigint visit_sk PK
    bool is_served
    numeric wait_minutes
  }
  BRIDGE_ORG_HIERARCHY {
    int ancestor_sk PK
    int descendant_sk PK
    smallint distance
  }
```

**How the organisation hierarchy works.** `dim_organisation` holds all 112 service points in a ragged tree: HQ → network (domestic, border, overseas) → province, border sector or continent → office, post or mission. `bridge_org_hierarchy` stores every ancestor–descendant pair. To roll any fact up to any level, join the fact's `organisation_sk` to `descendant_sk` and group by `ancestor_sk`.

### 3.6 Fact types and the bus matrix
| Fact | Kimball type | Grain (one row per…) |
|---|---|---|
| `fact_border_movement` | Transaction | De-duplicated crossing |
| `fact_revenue` | Transaction | Payment (including reversals) |
| `fact_office_visit` | Transaction | Queue ticket |
| `fact_flight_movement` | Transaction (pre-aggregated) | Flight × direction |
| `fact_application` | Accumulating snapshot | Application, updated at each milestone |
| `fact_consular_service` | Accumulating snapshot | Consular request at a mission |
| `fact_document_dispatch` | Accumulating snapshot | Passport pouch from Kigali to a mission |
| `fact_application_backlog_monthly` | Periodic snapshot | Office × service × month end |
| `fact_permit_stock_monthly` | Periodic snapshot | Permit category × nationality × month end |
| `fact_service_coverage` | Factless | Office × service capability period |

Which facts share which dimensions (the conformed "bus"):

| Dimension → / Fact ↓ | Date | Time | Organisation | Service | Channel | Country | Person | Border post |
|---|---|---|---|---|---|---|---|---|
| Application | ● | | ● | ● | ● | ● | ● | |
| Revenue | ● | | | ● | ● | | | |
| Border movement | ● | ● | ● | | | ● | ● | ● |
| Flight movement | ● | ● | | | | | | ● |
| Consular service | ● | | ● | ● | ● | ● | | |
| Document dispatch | ● | | ● | | | | | |
| Office visit | ● | ● | ● | ● | ● | | | |
| Backlog (monthly) | ● | | ● | ● | | | | |
| Permit stock (monthly) | ● | | | | | ● | | |
| Service coverage | ● | | ● | ● | | | | |

Because `dim_date`, `dim_organisation` and `dim_service` are shared, KPIs from different business processes can be placed side by side (drill-across). The `mart_network.network_cube` does exactly that across five processes.

**Detail:** [data-model/02-logical-physical-model.md](data-model/02-logical-physical-model.md) (keys, partitioning, indexes, marts), [data-model/04-enterprise-network-model.md](data-model/04-enterprise-network-model.md) (hierarchy, cube, bus matrix), [data-model/03-table-dictionary.md](data-model/03-table-dictionary.md), diagrams D10 and D11 in [../diagrams/](../diagrams/README.md).

---

## 4. Data movement process

### 4.1 The journey of one record

```mermaid
flowchart LR
  A["1 Source<br/>row committed"] --> B["2 Extract<br/>contract columns<br/>since watermark"]
  B --> C["3 Stage<br/>COPY into<br/>UNLOGGED table"]
  C --> D["4 Bronze<br/>append if new<br/>(source_pk, hash)"]
  D --> E{"5 Validate"}
  E -- fails --> Q["silver.quarantine<br/>with reasons"]
  E -- passes --> F["6-9 Clean, type,<br/>de-duplicate,<br/>map codes"]
  F --> G["10 Entity resolution<br/>tokens → person_pid"]
  G --> H["11-12 Gold<br/>dimensions, then facts<br/>(point-in-time lookups)"]
  H --> I{"13 DQ gate<br/>23 rules"}
  I -- error rule fails --> X["Run fails,<br/>marts NOT refreshed"]
  I -- passes --> J["14 Reconcile<br/>counts per entity"]
  J --> K["15 Refresh marts<br/>CONCURRENTLY"]
  K --> L["16-17 Semantic metric<br/>→ API → dashboard"]
```

### 4.2 What happens at each stage
| Stage | What moves | How | Safeguard |
|---|---|---|---|
| Extract | Changed rows from each source | Watermark on the change column, minus a 24 h lookback; 50,000-row batches through a server-side cursor | Only allow-listed columns leave the source; new columns are reported as schema drift |
| Files | Payment CSV | SHA-256 and row count checked against a manifest | Tampered files are rejected and logged in `ops.file_receipt` |
| Events | Flight messages (JSON lines) | Consumer reads the topic and keeps the final transmission per flight | Duplicate `message_id`s ignored; passenger-level fields dropped |
| Load to Bronze | Every record version | `COPY` to staging, then `INSERT … ON CONFLICT (source_pk, record_hash) DO NOTHING` | Re-delivering the same data adds nothing (idempotent) |
| Silver | Typed, cleansed entities | Set-based SQL in `transformation/sql/silver/` | Invalid rows quarantined, never silently dropped; double scans within 5 minutes flagged |
| Identity | Persons across systems | HMAC tokens on document, national ID, and name + birth date; connected components; survivorship | No raw identifier passes Silver |
| Gold | Dimensions then facts | Upsert on natural keys; SCD2 expire-and-insert; monthly partitions created on demand | Unknown members (`-1`) keep facts that cannot be matched yet |
| DQ gate | — | 23 rules on completeness, validity, consistency, uniqueness, integrity, timeliness | An error-severity failure stops the run before users see the data |
| Marts | Aggregates | `REFRESH MATERIALIZED VIEW CONCURRENTLY` | Readers are never blocked |

### 4.3 Orchestration (task graph)
The runner in [orchestration/runner.py](../orchestration/runner.py) executes these tasks in dependency order. Each task is one database transaction, so a failure leaves the warehouse at its last consistent state.

```mermaid
flowchart TD
  P[prepare_full_refresh] --> EX["extract_* (one per relational source)"]
  P --> PF[ingest_payment_files]
  P --> AE[consume_api_events]
  EX --> SS[silver_standardise]
  PF --> SS
  AE --> SS
  EX --> SBD[silver_border_dedup]
  EX --> SNS[silver_network_sources]
  SS --> SER[silver_entity_resolution]
  SBD --> SER
  SER --> GD[gold_dimensions]
  GD --> GF[gold_facts]
  GD --> GNF[gold_network_facts]
  SNS --> GNF
  GF --> GS[gold_snapshots]
  GNF --> GS
  GS --> DQ[dq_checks]
  GS --> RC[reconcile]
  DQ --> RM[refresh_marts]
  RC --> RM
  RM --> AS[analyze_stats] --> CS[catalogue_sync]
```

Run it with `python -m orchestration.runner --mode incremental` (daily) or `--mode full` (rebuild everything from Bronze; tested to give identical results). The same tasks exist as an Airflow DAG for production. At 1M border events a full refresh took 12.5 minutes and a daily increment 2.6 minutes.

**Detail:** [etl-elt/pipeline-design.md](etl-elt/pipeline-design.md) (17-stage specification, load modes, CDC, streaming), diagrams D8, D9 and D17 in [../diagrams/](../diagrams/README.md).

---

## 5. How a query works

Users reach the data in two ways. Both end in PostgreSQL with the database itself enforcing what the user may see.

### 5.1 Path 1: a dashboard tile (no SQL from the user)

```mermaid
sequenceDiagram
  actor U as Manager
  participant UI as Console (Next.js)
  participant API as FastAPI
  participant SEM as Semantic layer
  participant DB as PostgreSQL
  U->>UI: Opens Executive dashboard
  UI->>API: GET /api/analytics/metric/movements?by=direction&grain=month (JWT)
  API->>API: Verify JWT (password + TOTP login) and permission dashboard:view
  API->>SEM: Look up metric "movements" in semantic.metric
  SEM-->>API: Relation, measure, allowed dimensions
  API->>API: Build SQL from allow-listed names only, values as bind parameters
  API->>DB: SET TRANSACTION READ ONLY, SET LOCAL ROLE ridwip_viewer,<br/>set_config('ridwip.org_scope', ...), statement_timeout
  DB->>DB: Parse → check privileges → rewrite view (adds scope filter) → plan → execute
  DB-->>API: 22 rows (period, dimension, value)
  API->>API: RESET ROLE / RESET ALL before returning connection to pool
  API-->>UI: JSON
  UI-->>U: Line chart and table view
```

The SQL the semantic layer generates:
```sql
SELECT date_trunc('month', "movement_date")::date AS period,
       "direction" AS dimension, sum(movements) AS value
FROM "mart_border"."movement_daily"
WHERE true AND "movement_date" >= %s   -- date bound as a parameter
GROUP BY 1, 2 ORDER BY 1, 2;
```

What PostgreSQL does with it (real plan, dev warehouse):
```
GroupAggregate (rows=22)                         ← step 4: aggregate by month and direction
  -> Sort (rows=265)                              ← step 3: sort for grouping
     -> Index Scan on mv_movement_daily           ← step 2: read only rows from the date onward
          Index Cond: (movement_date >= '2026-01-01')
          Filter: CASE ... ridwip.org_scope ...   ← step 1: view rewritten with the security filter
Execution Time: 2.157 ms
```

### 5.2 Path 2: the SQL query explorer (analysts write SQL)

```mermaid
flowchart LR
  A["Analyst types SELECT"] --> B{"query_guard"}
  B -- "DDL, DML, multiple statements,<br/>set_config, pg_sleep, file reads" --> R["Rejected (HTTP 400)<br/>logged in app.query_history"]
  B -- "single read-only SELECT" --> C["Wrapped:<br/>SELECT * FROM (query) LIMIT n+1"]
  C --> D["READ ONLY transaction<br/>as ridwip_query_ro<br/>+ statement_timeout"]
  D --> E["PostgreSQL applies:<br/>column privileges (no person keys)<br/>row-level security on facts"]
  E --> F["Rows returned,<br/>truncated flag if over n"]
  F --> G["Audited in<br/>app.query_history and audit.event"]
```

The analyst can also ask for `EXPLAIN` to see the plan.

### 5.3 Inside PostgreSQL
| Step | What the engine does | How RIDWIP uses it |
|---|---|---|
| Parse | Text → parse tree | Syntax errors stop here |
| Analyse | Resolve names, check privileges | `SELECT person_pid FROM gold.dim_person` fails for the query role (column privilege) |
| Rewrite | Expand views, add row-level security policies | Mart views add the organisation-scope filter; policy `org_scope_read` is added to every fact query |
| Plan | Choose the cheapest plan from statistics | `analyze_stats` refreshes statistics after each load |
| Partition pruning | Skip partitions outside the date range | `fact_border_movement` and `fact_office_visit` are partitioned by month |
| Indexes | B-tree for filters, BRIN for time ranges | `(border_post_sk, date_key)`, `(nationality_sk, date_key)`, BRIN on `movement_date` |
| Join | Hash join of facts to dimensions | Star joins on Gold; marts are pre-joined, so dashboards need none |
| Aggregate | Sort + GroupAggregate or HashAggregate | Marts make most dashboard queries read a few hundred rows |

### 5.4 Why it is fast
- Dashboards read **materialised marts**, not raw facts. Executive KPI queries met the P95 < 2 s target at 1M fact rows.
- **Monthly partitions** mean a one-month query reads one partition.
- **Statistics are refreshed** after every load, so the planner's row estimates are accurate.
- Two slow cases found by testing, and how they were handled, are in [database/query-execution.md](database/query-execution.md) Part C.

**Detail:** [database/query-execution.md](database/query-execution.md) (the 12 steps, real EXPLAIN plans for joins, partition pruning, parallel query), [testing/performance-results.md](testing/performance-results.md), [security/security-architecture.md](security/security-architecture.md), diagram D16 in [../diagrams/](../diagrams/README.md).
