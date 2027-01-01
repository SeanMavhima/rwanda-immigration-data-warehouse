# Architecture views: the 19 mandatory diagrams

> All diagrams describe the **proposed** target architecture and the prototype in this repository. Components marked *(prototype)* run here. Components marked *(target)* are designs that need institutional confirmation. Editable `.mmd` copies are in [../../diagrams](../../diagrams).

---

## D1. System context diagram

```mermaid
flowchart LR
  subgraph EXT["External actors (UNCONFIRMED integrations)"]
    IREMBO["IREMBO e-services<br/>(application channel)"]
    NPIU["NPIU API/PNR domain<br/>(flight-level aggregates only)"]
    PAY["Payment / revenue systems<br/>(file drop)"]
    NDH["National Data Hub /<br/>interoperability platform"]
    NISR["NISR & ministries<br/>(statistical outputs)"]
  end
  subgraph DGIE["DGIE operational systems (mocked)"]
    VS["Visa"]; PS["Passport"]; RP["Residence & work permits"]; NS["Nationality"]; BS["Border management"]
  end
  RIDWIP(["RIDWIP<br/>analytical warehouse & intelligence platform"])
  USERS["DGIE users<br/>management · analysts · stewards · auditors"]
  VS & PS & RP & NS & BS -->|read-only extract / CDC| RIDWIP
  IREMBO -.->|via DGIE systems| VS
  NPIU -->|per-flight counts| RIDWIP
  PAY -->|signed CSV + manifest| RIDWIP
  RIDWIP -->|aggregates under DSA| NDH
  RIDWIP -->|suppressed statistics| NISR
  USERS -->|HTTPS + MFA| RIDWIP
```

RIDWIP sits *beside* the operational systems and never writes back to them (engineering rule 9). Every inbound arrow is read-only, and every outbound arrow carries aggregates under a data-sharing agreement. The IREMBO relationship is shown as indirect because the integration contract is UNKNOWN (U4).

## D2. Stakeholder diagram

```mermaid
flowchart TB
  DG["Director General<br/>(accountable executive)"] --> DSG["Directorates<br/>(visa, passport, permits, border, nationality)"]
  DG --> DPO["Data Protection Officer"]
  DG --> CIO["ICT / CISO"]
  CIO --> DWA["Platform & DW administrators"]
  CIO --> DE["Data engineers"]
  DSG --> DO["Data owners (per domain)"]
  DO --> ST["Data stewards"]
  DSG --> AN["Analysts / BI developers"]
  DSG --> MV["Management viewers"]
  DPO --> AUD["Internal audit / security auditor"]
  subgraph EXTS["External oversight & partners"]
    NCSA["NCSA (data protection authority)"]; RISA["RISA (gov ICT & data hub)"]; NISR2["NISR"]; MININTER["Parent ministry"]
  end
  DPO -.-> NCSA
  CIO -.-> RISA
  AN -.-> NISR2
  DG -.-> MININTER
```

The full stakeholder matrix (SH-01..16), with interests and influence, is in [../requirements/02-stakeholders-processes-usecases-rtm.md](../requirements/02-stakeholders-processes-usecases-rtm.md). The diagram shows accountability lines. Dashed lines are external oversight and partner relationships.

## D3. Business process diagram (from application to management indicator)

```mermaid
flowchart LR
  A["Applicant submits<br/>(IREMBO / office)"] --> B["Fee paid"]
  B --> C["Case reviewed<br/>(operational system)"]
  C --> D{"Decision"}
  D -->|approved| E["Document issued"]
  D -->|rejected| F["Applicant notified"]
  E --> G["Travel / border crossing"]
  C & D & E & G -. "events extracted nightly" .-> H["RIDWIP Bronze → Silver → Gold"]
  H --> I["Ops mart: backlog, processing time, approval rate"]
  I --> J["Management review<br/>(monthly performance)"]
  J -->|"resourcing decisions (human)"| C
```

The analytical loop is advisory. It measures the operational process, and people decide on resourcing. No arrow goes from RIDWIP into a case decision (ADR-013). Detailed processes BP-01..08 are in the requirements document.

## D4. High-level architecture diagram

```mermaid
flowchart LR
  subgraph SRC["1 · Sources"]
    S1[(visa_sys)]; S2[(passport_sys)]; S3[(permit_sys)]; S4[(nationality_sys)]; S5[(border_sys)]; S6[/payment CSV/]; S7[/flight events/]
  end
  subgraph ING["2 · Ingestion"]
    C1["Watermark / CDC connector"]; C2["File connector<br/>SHA-256 manifest"]; C3["Event consumer<br/>allow-list"]
  end
  subgraph DW["PostgreSQL warehouse"]
    STG["3 · staging<br/>UNLOGGED"] --> BR["4 · bronze<br/>append-only raw"]
    BR --> SV["5–6 · silver<br/>cleansed · integrated · pseudonymised"]
    SV --> GD["7 · gold<br/>conformed star schemas"]
    GD --> MT["8 · marts<br/>ops · border · revenue · strategic"]
    MT --> SEM["9 · semantic metrics"]
  end
  subgraph APP["10–11 · BI & analytics"]
    API["FastAPI<br/>RBAC · audit"] --> UI["Next.js console"]
    API --> FC["Forecast service"]
  end
  subgraph GOV["12 · Governance & security"]
    CAT["catalogue · lineage · glossary · DSAs"]; AUD2["hash-chained audit"]; DQ["DQ rules & gate"]
  end
  S1 & S2 & S3 & S4 & S5 --> C1
  S6 --> C2
  S7 --> C3
  C1 & C2 & C3 --> STG
  SEM --> API
  GD --> API
  DW --- GOV
  ORC["Orchestrator<br/>(runner / Airflow)"] -.controls.-> ING & DW
```

Each numbered box is one of the 12 required layers (see the mapping table in [01-architecture-options-and-adrs.md](01-architecture-options-and-adrs.md)). Every layer boundary is also a security boundary: each schema has its own grants.

## D5. Three-tier architecture diagram

```mermaid
flowchart TB
  subgraph T1["Presentation tier"]
    BROWSER["Browser"] --> NEXT["Next.js server<br/>(static console + /api proxy)"]
  end
  subgraph T2["Application tier"]
    FAST["FastAPI (uvicorn workers)<br/>auth · RBAC · semantic layer · query guard"]
    ORCH["Pipeline orchestrator"]
  end
  subgraph T3["Data tier"]
    PG[("PostgreSQL primary<br/>warehouse")]
    REP[("Read replica<br/>(target)")]
    SRCDB[("Source replicas<br/>(read-only)")]
  end
  NEXT -->|HTTPS /api| FAST
  FAST -->|pooled, role-scoped| PG
  FAST -. "BI reads (target)" .-> REP
  ORCH -->|ridwip_etl| PG
  ORCH -->|read-only| SRCDB
  PG -->|streaming replication| REP
```

The presentation tier holds no data and no secrets. The application tier owns authentication and maps each user to a database role. The data tier enforces row- and column-level security itself.

## D6. Physical infrastructure diagram (target)

```mermaid
flowchart TB
  subgraph DC1["Primary government data centre (in-country)"]
    LB1["Load balancer / WAF"]
    subgraph APPN["App nodes (2+ VMs or K8s nodes)"]
      W1["web + api"]; W2["web + api"]
    end
    ETL1["ETL / orchestration node"]
    DB1[("PostgreSQL primary<br/>NVMe, 16–32 vCPU, 64–128 GB RAM")]
    DB2[("Sync standby (HA)")]
    BK["Backup server<br/>pgBackRest repo (encrypted)"]
    MON["Monitoring<br/>Prometheus · Grafana · logs"]
    HSM["Secrets / KMS (Vault or HSM)"]
  end
  subgraph DC2["DR site (second in-country site or approved private cloud)"]
    DB3[("Async replica")]
    BK2["Immutable backup copy"]
    APPDR["Cold / warm app nodes"]
  end
  LB1 --> W1 & W2
  W1 & W2 --> DB1
  ETL1 --> DB1
  DB1 -->|sync| DB2
  DB1 -->|async WAL| DB3
  BK -->|replicate| BK2
  DB1 -->|WAL + base backups| BK
```

The sizing figures are starting points to be validated against real volumes (U3). The prototype runs on a single workstation, and the measured figures are in [../testing/performance-results.md](../testing/performance-results.md).

## D7. Network topology diagram (target)

```mermaid
flowchart LR
  U["DGIE users<br/>(government WAN / VPN)"] -->|TLS 1.2+| DMZ
  subgraph DMZ["DMZ zone"]
    WAF["WAF / reverse proxy<br/>TLS termination"]
  end
  subgraph APPZ["Application zone"]
    WEB["Next.js"]; APIZ["FastAPI"]
  end
  subgraph DATAZ["Data zone (no inbound from users)"]
    PGZ[("Warehouse DB :5432")]
  end
  subgraph INTZ["Integration zone"]
    ETLZ["ETL workers"]; SFTP["SFTP landing"]; MQ["Message broker (target)"]
  end
  subgraph SRCZ["Operational systems zone (DGIE)"]
    OPS[("Source replicas")]
  end
  subgraph MGMT["Management zone"]
    BAST["Bastion + PAM"]; MONZ["Monitoring"]
  end
  WAF -->|443| WEB -->|8000| APIZ -->|5432| PGZ
  ETLZ -->|5432 read-only| OPS
  ETLZ -->|5432| PGZ
  SFTP --> ETLZ
  MQ --> ETLZ
  BAST -.->|SSH / psql, MFA, recorded| PGZ
  MONZ -.->|metrics scrape| APIZ & PGZ
```

Default-deny firewalls apply between zones, and only the listed flows are allowed. Users can never reach the data zone directly. Administrator access goes through a bastion with privileged-access management and session recording.

## D8. Source-to-target data flow diagram

```mermaid
flowchart LR
  subgraph SRC["Source"]
    A1["visa_sys.applicant<br/>(email excluded by contract)"]
    A2["visa_sys.visa_application"]
    B1["border_sys.crossing_event<br/>(officer_id excluded)"]
    P1["payments_YYYYMM.csv"]
    F1["api_flight/*.jsonl"]
  end
  subgraph BRZ["Bronze (raw JSONB)"]
    BA1[bronze.visa_applicant]; BA2[bronze.visa_application]; BB1[bronze.border_crossing]; BP1[bronze.payment_txn]; BF1[bronze.api_flight_msg]
  end
  subgraph SLV["Silver"]
    SA1["silver.visa_applicant<br/>doc_token · name_token"]; SA2[silver.visa_application]; SB1["silver.border_crossing<br/>doc_token · nid_token · duplicate_of"]; SP1[silver.payment]; SF1[silver.api_flight]
    SPR["silver.person + person_xref<br/>(entity resolution)"]
    Q["silver.quarantine"]
  end
  subgraph GLD["Gold"]
    DP[dim_person SCD2]; FA[fact_application]; FB[fact_border_movement]; FR[fact_revenue]; FF[fact_flight_movement]
  end
  A1-->BA1-->SA1-->SPR
  A2-->BA2-->SA2-->FA
  B1-->BB1-->SB1-->FB
  SB1-->SPR
  P1-->BP1-->SP1-->FR
  F1-->BF1-->SF1-->FF
  SPR-->DP
  DP-->FA & FB
  BA2 & BB1 -. invalid .-> Q
```

Column-level lineage of every transformation is registered in `gov.lineage_edge` and can be browsed in the console (Data lineage page). Quarantined rows keep their Bronze id, so each rejection can be traced and replayed.

## D9. ETL/ELT pipeline diagram

```mermaid
flowchart TB
  P0["prepare_full_refresh<br/>(full mode only)"] --> E["extract_* (8 relational entities)<br/>watermark ≥, allow-list columns, drift report"]
  P0 --> FI["ingest_payment_files<br/>SHA-256 + row-count check"]
  P0 --> EV["consume_api_events<br/>dedupe by message_id"]
  E --> SS["silver_standardise<br/>codes · types · tokens · quarantine"]
  FI --> SS
  EV --> SS
  E --> BD["silver_border_dedup<br/>5-minute double-scan rule"]
  SS & BD --> ER["silver_entity_resolution<br/>label propagation · golden record"]
  ER --> GDIM["gold_dimensions<br/>SCD 0/1/2/3"]
  GDIM --> GF["gold_facts<br/>point-in-time lookups · partitions"]
  GF --> DQG{"dq_checks<br/>quality gate"}
  GF --> REC["reconcile<br/>source=bronze=silver+quarantine→gold"]
  DQG -->|pass| RM["refresh_marts (CONCURRENTLY)"]
  REC --> RM
  DQG -->|critical fail| STOP["run failed · marts NOT refreshed"]
  RM --> AN["analyze_stats"] --> CS["catalogue_sync"]
```

Each task runs in its own transaction, with retries on transient errors (connection loss, serialisation, deadlock) and exponential back-off. Task status and row counts go to `ops.etl_task_run`, and start and finish events go to the audit chain. Stage-by-stage detail is in [../etl-elt/pipeline-design.md](../etl-elt/pipeline-design.md).

## D10. Entity relationship diagram (Silver, integrated layer)

```mermaid
erDiagram
  PERSON ||--o{ PERSON_XREF : "resolved from"
  PERSON_XREF ||--o{ IDENTITY_TOKEN : "carries"
  VISA_APPLICANT ||--o{ VISA_APPLICATION : submits
  PASSPORT_CITIZEN ||--o{ PASSPORT_APPLICATION : submits
  PERMIT_RESIDENT ||--o{ PERMIT_APPLICATION : submits
  PASSPORT_CITIZEN ||--o{ CITIZENSHIP_CASE : "applies (applicant_ref)"
  BORDER_CROSSING }o--|| COUNTRY : nationality
  VISA_APPLICANT }o--|| COUNTRY : nationality
  PAYMENT }o--o| VISA_APPLICATION : "settles (application_ref)"
  PAYMENT {
    varchar payment_ref PK
    varchar application_ref
    numeric amount
    char currency
  }
  PERSON {
    bigint person_uid PK
    varchar person_pid UK "pseudonymous"
    char sex
    date birth_date
    char nationality_iso3 FK
    text_array source_systems
  }
  PERSON_XREF {
    varchar source_system PK
    text source_person_id PK
    bigint person_uid FK
  }
  IDENTITY_TOKEN {
    varchar source_system
    text source_person_id
    varchar token_type "DOC|NID|NMDOB"
    char token "HMAC-SHA256"
  }
  VISA_APPLICANT {
    bigint applicant_id PK
    char doc_token
    char name_token
    date birth_date
    char nationality_iso3 FK
  }
  VISA_APPLICATION {
    bigint app_id PK
    bigint applicant_id FK
    varchar category_code
    varchar status_code
    timestamptz submitted_at
    timestamptz decision_at
    numeric fee_amount
  }
  BORDER_CROSSING {
    uuid event_id PK
    varchar post_code
    varchar direction "IN|OUT"
    timestamptz event_ts
    char doc_token
    char nid_token
    uuid duplicate_of
    boolean is_late_arrival
  }
  COUNTRY {
    char iso3 PK
    char iso2
    varchar region
    boolean is_eac
  }
```

Silver is the integrated "single version" in 3NF. No clear-text names or document numbers exist at this layer; identities are represented by keyed tokens only. The complete physical model and DDL are in [../data-model/02-logical-physical-model.md](../data-model/02-logical-physical-model.md) and [../../database](../../database).

## D11. Star schema diagrams (Gold galaxy)

```mermaid
erDiagram
  FACT_APPLICATION }o--|| DIM_SERVICE : service_sk
  FACT_APPLICATION }o--|| DIM_SERVICE_CATEGORY : "service_category_sk (SCD2)"
  FACT_APPLICATION }o--|| DIM_PERSON : "person_sk (restricted)"
  FACT_APPLICATION }o--|| DIM_COUNTRY : "nationality_sk (role: nationality)"
  FACT_APPLICATION }o--|| DIM_ORGANISATION : organisation_sk
  FACT_APPLICATION }o--|| DIM_CHANNEL : channel_sk
  FACT_APPLICATION }o--|| DIM_APPLICATION_STATUS : status_sk
  FACT_APPLICATION }o--|| DIM_DATE : "submitted / decision / issued (role-playing)"
  FACT_APPLICATION }o--|| DIM_AGE_BAND : age_band_sk
  FACT_BORDER_MOVEMENT }o--|| DIM_DATE : date_key
  FACT_BORDER_MOVEMENT }o--|| DIM_TIME : time_key
  FACT_BORDER_MOVEMENT }o--|| DIM_BORDER_POST : "border_post_sk (SCD2)"
  FACT_BORDER_MOVEMENT }o--|| DIM_COUNTRY : nationality_sk
  FACT_BORDER_MOVEMENT }o--|| DIM_DOCUMENT_TYPE : document_type_sk
  FACT_BORDER_MOVEMENT }o--|| DIM_MOVEMENT_PROFILE : "junk: direction × mode"
  FACT_BORDER_MOVEMENT }o--|| DIM_PERSON : person_sk
  FACT_REVENUE }o--|| DIM_SERVICE : service_sk
  FACT_REVENUE }o--|| DIM_DATE : date_key
  FACT_FLIGHT_MOVEMENT }o--|| DIM_DATE : date_key
  FACT_APPLICATION {
    bigint application_sk PK
    int submitted_date_key FK
    int decision_date_key FK
    bool is_approved
    numeric processing_days
    bool within_charter_target
    numeric fee_amount_usd
  }
  FACT_BORDER_MOVEMENT {
    date movement_date PK "partition key"
    bigint movement_sk PK
    uuid event_id "degenerate"
    smallint movement_count
    bool is_late_arrival
  }
  FACT_REVENUE {
    bigint revenue_sk PK
    varchar payment_nk "degenerate"
    numeric amount_usd
    numeric amount_rwf
    bool is_reversal
  }
  FACT_FLIGHT_MOVEMENT {
    bigint flight_movement_sk PK
    varchar direction
    int passengers_total
    int crew_total
  }
```

There are four fact tables that share conformed dimensions (a galaxy or fact-constellation schema):

- `fact_application` is an **accumulating snapshot**: one row per application, updated as milestones occur.
- `fact_border_movement` is a **transaction** fact, range-partitioned monthly.
- `fact_revenue` is a **transaction** fact.
- `fact_flight_movement` is a **periodic aggregate** received from the NPIU domain.

## D12. Data Vault diagram (evaluated, deferred)

```mermaid
flowchart LR
  HP(("HUB_PERSON<br/>person_hk")) --- LPA{{"LINK_PERSON_APPLICATION"}} --- HA(("HUB_APPLICATION<br/>application_hk"))
  HP --- LPC{{"LINK_PERSON_CROSSING"}} --- HC(("HUB_CROSSING<br/>event_hk"))
  HC --- LCP{{"LINK_CROSSING_POST"}} --- HB(("HUB_BORDER_POST"))
  HP --- SP1["SAT_PERSON_VISA<br/>(source: visa_sys)"]
  HP --- SP2["SAT_PERSON_PASSPORT<br/>(source: passport_sys)"]
  HA --- SA1["SAT_APPLICATION_STATUS<br/>(effectivity)"]
  HC --- SC1["SAT_CROSSING_DETAIL"]
```

The brief asks for this diagram only "if selected". Data Vault was **not selected** for the prototype (ADR-002). The diagram shows how the same domain would be modelled if DGIE later confirms many volatile sources, so the option can be costed. The Gold star schemas would then be built from the Vault instead of from Silver.

## D13. API integration diagram

```mermaid
sequenceDiagram
  autonumber
  participant SRC as Source system (replica)
  participant ETL as ETL connector
  participant NPIU as NPIU aggregate publisher
  participant DW as Warehouse (bronze)
  participant API as RIDWIP API
  participant NDH as National Data Hub (target)
  ETL->>SRC: SELECT contract columns WHERE updated_at >= watermark
  SRC-->>ETL: rows (server-side cursor batches)
  ETL->>DW: COPY → staging, then INSERT … ON CONFLICT DO NOTHING
  NPIU-->>ETL: flight message {message_id, flight_no, passengers_total, …}
  ETL->>ETL: drop non-allow-listed fields, dedupe message_id
  ETL->>DW: insert bronze.api_flight_msg
  NDH->>API: GET /api/analytics/metric/{code} (mTLS + client credentials, target)
  API->>API: authorise, apply DSA scope, suppress small cells
  API-->>NDH: aggregate JSON (OpenAPI 3.1 contract)
```

Inbound integration is pull-based from read replicas, or log-based CDC in the target design, so source systems are never coupled to warehouse availability. Outbound sharing goes through the same governed API and semantic layer as the console. The OpenAPI contract is published at `/api/openapi.json`.

## D14. Security architecture diagram

```mermaid
flowchart TB
  subgraph ID["Identity"]
    IDP["IdP (target: government AD/SSO)<br/>prototype: local PBKDF2 + TOTP"]
  end
  subgraph EDGE["Edge"]
    TLS["TLS 1.2+ · WAF · rate limits"]
  end
  subgraph APPS["Application controls"]
    JWT["JWT (30 min) · RBAC permissions"]
    QG["Query guard (lexical) · timeouts · row caps"]
    SUP["Small-cell suppression"]
    AL["Audit logging"]
  end
  subgraph DBS["Database controls"]
    ROLES["NOLOGIN functional roles<br/>SET LOCAL ROLE per request"]
    RLS["Row-level security<br/>org scope GUC"]
    CLS["Column privileges<br/>(person keys hidden)"]
    PSEUDO["HMAC pseudonymisation<br/>pepper from KMS"]
    AUDT["Hash-chained audit.event<br/>UPDATE/DELETE blocked"]
  end
  subgraph INFRA["Infrastructure"]
    ENC["Encryption at rest (LUKS/TDE)"]; SEG["Network zones"]; BKP["Encrypted immutable backups"]; SIEM["SIEM / monitoring"]
  end
  IDP --> TLS --> JWT --> QG --> ROLES --> RLS --> CLS
  JWT --> AL --> AUDT
  PSEUDO --- CLS
  AUDT --> SIEM
```

Defence in depth: each layer assumes the one before it may fail. The controls that are *implemented and tested* in the prototype are local MFA, JWT, RBAC, the query guard, `SET LOCAL ROLE`, RLS, CLS, HMAC pseudonymisation, the hash-chained audit and suppression. TLS, WAF, KMS, disk encryption and SIEM are *target* controls; see [../security/security-architecture.md](../security/security-architecture.md).

## D15. User authentication flow

```mermaid
sequenceDiagram
  autonumber
  actor U as User
  participant UI as Next.js console
  participant API as FastAPI /api/auth
  participant DB as app.user_account
  participant AU as audit.event
  U->>UI: username, password, 6-digit TOTP
  UI->>API: POST /api/auth/login
  API->>DB: fetch hash, MFA secret, lockout state
  alt locked (≥5 failures, 15 min)
    API->>AU: auth.login failure (locked)
    API-->>UI: 401
  else verify PBKDF2-SHA256 (310k) and TOTP (±30 s)
    API->>DB: reset counters, last_login_at
    API->>AU: auth.login success
    API-->>UI: JWT (HS256, 30 min, iss=ridwip-prototype)
  end
  UI->>API: GET /api/auth/me (Bearer)
  API-->>UI: roles, permissions, db_role, org_scope
  Note over UI: navigation filtered by permission, the server re-checks on every call
```

The token is kept in `sessionStorage` in the prototype. The production design moves it to an HttpOnly SameSite cookie issued by a backend-for-frontend, and federates login to the government identity provider (U8).

## D16. SQL query execution flow

```mermaid
sequenceDiagram
  autonumber
  actor A as Analyst
  participant UI as Query explorer
  participant API as /api/query/execute
  participant G as Query guard
  participant PG as PostgreSQL
  A->>UI: SELECT … (Ctrl+Enter)
  UI->>API: {sql, mode: execute|explain|analyze}
  API->>G: single statement? SELECT/WITH? blocked keywords/functions?
  G-->>API: accepted (or 400 + audit "query.blocked")
  API->>PG: BEGIN READ ONLY, SET LOCAL ROLE ridwip_query_ro, set scope + statement_timeout
  PG->>PG: parse → rewrite (views, RLS quals) → plan (cost-based) → execute
  PG-->>API: rows (capped at max_rows+1) or JSON plan
  API->>API: write app.query_history + audit.event
  API-->>UI: columns, rows, duration, truncated flag / plan tree
```

What happens inside PostgreSQL at the parse, rewrite, plan and execute steps is explained with real plans in [../database/query-execution.md](../database/query-execution.md).

## D17. Data lineage diagram (example: border KPI)

```mermaid
flowchart LR
  S["border_sys.crossing_event"] -->|extract_border_crossing| B["bronze.border_crossing"]
  B -->|silver_border_dedup| SB["silver.border_crossing"]
  SB -->|silver_entity_resolution| SP["silver.person"]
  SP -->|gold_dimensions| DP["gold.dim_person"]
  SB -->|gold_facts| F["gold.fact_border_movement"]
  DP --> F
  RBP["ref.border_post"] -->|gold_dimensions| DBP["gold.dim_border_post"] --> F
  F -->|refresh_marts| MV["mart_border.mv_movement_daily"]
  MV --> V["mart_border.movement_daily<br/>(scope-filtered view)"]
  V --> M["metric: movements"]
  M --> D["dashboard: Executive / Border"]
```

The same graph is stored in `gov.lineage_edge` (about 60 edges) and drawn interactively on the console's Data lineage page, with upstream and downstream focus.

## D18. Deployment architecture

```mermaid
flowchart LR
  DEV["Developer"] -->|git push| CI["CI pipeline<br/>lint · pytest · npm build · SAST · image scan"]
  CI -->|signed images| REG["In-country container registry"]
  REG --> TEST["Test env<br/>(synthetic data)"]
  TEST -->|UAT sign-off + CAB| PROD
  subgraph PROD["Production (target)"]
    direction TB
    K["Compose / Kubernetes<br/>web · api · etl"] --> PGP[("PostgreSQL HA")]
    MIG["migrate.py (checksummed ledger)"] --> PGP
    SEC["Vault / KMS secrets"] -.-> K
  end
  PROD -.->|metrics, logs| OBS["Prometheus · Grafana · SIEM"]
```

Database changes ship as ordered, checksummed migrations (`database/migrations/manifest.json`). The runner refuses to apply a modified migration unless `--allow-drift` is given, and `--reset` is refused in production. The development environment is `docker-compose.yml`; see [../deployment/deployment-guide.md](../deployment/deployment-guide.md).

## D19. Disaster recovery architecture

```mermaid
flowchart TB
  subgraph PRIMARY["Primary site"]
    P[("PostgreSQL primary")] -->|WAL stream| HA[("Sync standby")]
    P -->|archive_command| WAL["WAL archive"]
    P -->|nightly full + 4-hourly incr| REPO["pgBackRest repo (AES-256)"]
  end
  subgraph DR["DR site (in-country)"]
    R[("Async replica<br/>lag alarm > 5 min")]
    REPO2["Repo copy (object lock / WORM)"]
  end
  P -->|async| R
  REPO -->|replicate| REPO2
  WAL --> REPO2
  OPS["Runbook: promote replica → repoint DNS → resume pipelines from watermarks"] -.-> R
```

Proposed objectives: **RPO 15 minutes, RTO 4 hours** (BC-01, BC-02). Recovery restores the database and then re-runs the pipeline from the stored watermarks. Bronze idempotency (`source_pk` + `record_hash`) makes the replay safe. Restore drills are scripted in `deployment/` and must run quarterly.
