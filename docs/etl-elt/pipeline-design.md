# ETL/ELT pipeline design: from source record to dashboard

> Implemented and tested end to end on synthetic data (`tests/pipeline`). Diagram D9 in [../architecture/02-architecture-views.md](../architecture/02-architecture-views.md) shows the task graph.

## 1. Pattern

RIDWIP is **ELT after a thin ETL edge**:
- *Extract + light transform at the edge.* Connectors read only contract columns, verify file integrity and drop non-allow-listed event fields, so minimisation happens *before* data lands.
- *Load raw.* Records go into append-only Bronze (JSONB), unchanged.
- *Transform in the database.* Set-based SQL in `transformation/sql/` builds Silver and then Gold, where PostgreSQL's optimiser, transactions and constraints do the heavy lifting.

Why not dbt now? The SQL is already modular and versioned. A dbt project would add a toolchain without new capability at this size. `transformation/dbt/README.md` describes how the same models map to dbt if DGIE prefers it (ADR-007).

## 2. Stage-by-stage specification

| # | Stage | What happens | Why | Input -> Output | Technology | Error handling and retry | Logging, validation, lineage |
|---|---|---|---|---|---|---|---|
| 1 | **Source system** | An operational transaction is committed (application, decision, crossing, payment, flight message) | The system of record | none -> source row | Mock PostgreSQL schemas, CSV drop, JSONL topic | n/a | Source keeps its own audit |
| 2 | **Extraction** | `PostgresWatermarkConnector` selects the **contract columns** `WHERE change_column >= watermark − lookback` (default 24 h) through a server-side cursor in 50k-row batches. The file connector verifies SHA-256 and the row count against a manifest. The event consumer drops duplicate `message_id`s and any non-allow-listed field | Incremental, minimised, read-only. Never a full table scan of the primary in incremental mode | source -> `SourceRecord(pk, changed_at, payload)` | Python, psycopg 3 | Transient DB errors are retried (2 retries, exponential back-off). A rejected file is recorded and skipped; the run continues | `ops.etl_task_run` rows in/out. `ops.schema_drift_event` records added or missing columns. `ops.file_receipt` records each file's status |
| 3 | **Ingestion** | `COPY` into UNLOGGED `staging.<entity>`, then `INSERT ... SELECT ... ON CONFLICT (source_pk, record_hash) DO NOTHING` into Bronze | Bulk speed (COPY) plus idempotency: a re-delivered identical record is ignored | records -> `bronze.<entity>` rows with `etl_run_id`, `record_hash` | PostgreSQL COPY | The whole batch is one transaction, so a failure rolls back cleanly | Bronze rows carry run id and ingestion time (lineage to the run) |
| 4 | **Raw / staging** | Bronze keeps every distinct version of every source record (insert-only; ETL has no UPDATE/DELETE privilege on Bronze) | Re-processing, audit, recovery after logic bugs | - | JSONB | - | 90-day retention placeholder (RAW-90D), then purge or archive |
| 5 | **Validation** | Per-entity rules build a `reasons[]` array: invalid or unmapped code, missing document, impossible dates (decision before submission, validity inverted), invalid direction or mode | Bad data must not silently enter the model | Bronze delta -> `_entity` temp table + reasons | SQL | Invalid rows go to `silver.quarantine` with their reasons and Bronze id; the batch continues | Quarantine counts feed reconciliation and DQ13 |
| 6 | **Data cleaning** | Trim, upper-case, unaccent names before tokenising, cast types, normalise IDs (`silver.norm_id` removes spaces and punctuation) | Consistent comparisons | - | SQL functions | - | - |
| 7 | **Transformation** | Typed columns, derived fields (local Kigali date, late-arrival flag, processing days) | Analytical readiness | - | SQL | - | - |
| 8 | **Deduplication** | Latest Bronze version per `source_pk` (`DISTINCT ON ... ORDER BY bronze_id DESC`). Border double scans (same document, post and direction within 5 minutes) are flagged `duplicate_of` and excluded from Gold | One row per business event | - | SQL with an index-backed window probe | - | DQ05 measures the double-scan rate. Duplicates are kept in Silver for audit |
| 9 | **Standardisation** | Source codes -> conformed codes via `ref.code_map` (for example alpha-2 `NG` -> `NGA`, `MALE` -> `M`, per-system status codes -> conformed statuses) | Conformed dimensions | - | Reference data | An unmapped code is a validation failure (quarantine) | `ref.code_map` is versioned reference data |
| 10 | **Entity resolution** | Identity tokens (DOC, NID, NMDOB) are built; connected components are found by iterative label propagation; stable `person_uid`s are kept; merges are logged; a golden record is built by survivorship (passport > permit > visa > border) | Count people, not records; link services | Silver entities -> `silver.person`, `person_xref`, `person_merge_log` | SQL (PL/pgSQL loop) | Deterministic and convergent (stops when no label changes) | Precision 1.00 / recall 0.76–0.91 against synthetic truth (tests) |
| 11 | **Data integration** | Silver entities joined into one model (applications from four sources unified into one `_apps` set) | One enterprise view | Silver -> in-transaction staging sets | SQL | - | `gov.lineage_edge` |
| 12 | **Data warehouse** | Dimensions (SCD 0/1/2/3, unknown members, bridge), then facts with point-in-time lookups; monthly partitions ensured; upserts on natural keys | Dimensional model for BI | Silver -> Gold | SQL | Each task is one transaction. A failure leaves Gold at the previous consistent state | `etl_run_id` on every Gold row |
| 13 | **Data quality gate** | 14 rules (completeness, validity, consistency, accuracy, uniqueness, integrity, timeliness) with thresholds and severity | Stop bad data reaching users | Gold/Silver -> `ops.dq_result` | SQL rules in `ops.dq_rule` | An **error-severity** rule below its threshold fails the run, and marts are **not** refreshed (tested) | DQ page in the console |
| 14 | **Reconciliation** | Counts per entity: source = Bronze (distinct) = Silver + quarantine -> Gold | Prove completeness | -> `ops.reconciliation` | Python + SQL | A mismatch is flagged (not fatal) for steward follow-up | Run detail page |
| 15 | **Data mart** | `REFRESH MATERIALIZED VIEW CONCURRENTLY` in dependency order | Fast dashboards, no reader blocking | Gold -> `mart_*` | PostgreSQL | Only after the DQ gate passes | - |
| 16 | **Semantic layer** | Governed metric definitions (`semantic.metric`); the API builds SQL from whitelisted identifiers only | One definition per KPI | marts/Gold -> metric result | FastAPI + psycopg `sql` composition | Unknown metric or dimension -> HTTP 400 | Every export is audited |
| 17 | **Dashboard / report** | The console renders KPI cards, charts and tables; CSV export is permission-gated | Decision support | API JSON -> UI | Next.js | Errors are shown inline | `audit.event` |

After the marts, `analyze_stats` refreshes planner statistics and `catalogue_sync` updates `gov.dataset` and `gov.column_catalog` (row estimates, columns).

## 3. Load modes

| Mode | How | When |
|---|---|---|
| **Batch, incremental** (default) | Watermark per entity (`ops.watermark`), minus a lookback window (§7). The overlap is absorbed by Bronze idempotency. Silver processes only Bronze rows above its own watermark | Daily or hourly schedule |
| **Full refresh** | `prepare_full_refresh` truncates Silver and Gold, resets watermarks, then reprocesses all of Bronze plus a fresh extract. Results are identical to the incremental history (tested: `test_full_refresh_is_deterministic`) | After logic changes, or for recovery |
| **Change Data Capture** | The prototype uses *query-based* CDC (an updated_at watermark). Production target: **log-based CDC** (PostgreSQL logical replication, or Debezium for other RDBMS) that emits the same `SourceRecord`, so the downstream stages are unchanged. Log-based CDC also captures deletes, which a watermark cannot | When sources allow replication slots (A1) |
| **Event-driven** | `ApiEventConsumer` reads a topic (JSONL segments in the prototype; a Kafka or RabbitMQ client in production), at-least-once with dedupe by `message_id` (`ops.processed_message`) | Flight aggregates, which arrive per flight |

## 4. Required behaviours and where they are proven

| Behaviour | Mechanism | Test |
|---|---|---|
| Idempotent processing | Bronze UNIQUE(source_pk, record_hash); Silver/Gold upserts on natural keys; processed-message table | `test_pipeline_idempotent`, `test_full_refresh_is_deterministic` |
| Slowly changing dimensions | SCD2 expire-and-insert with `attr_hash` comparison; SCD1 overwrite; SCD3 previous column; SCD0 kept | `test_increment_scd2_and_late_arrivals`, `test_bridge_person_nationality` |
| Late-arriving facts | Accepted; `is_late_arrival` set when recorded more than 24 h after the event; the partition is created if needed; the point-in-time dimension version is used | same test (late rows land in the correct partition and are flagged) |
| Late-arriving dimensions | Unknown members (`-1`) keep the fact. A later run re-resolves keys through the upsert (unknown post codes are measured by DQ07) | DQ07 |
| Schema evolution | Source contracts. New columns are reported and *not* ingested until the contract is revised. Missing columns are reported. JSONB Bronze tolerates shape changes | `test_schema_drift_detected` |
| Data reconciliation | Per-entity counts each run | `test_first_full_run_reconciles` |
| File integrity | SHA-256 and row count against a manifest; tampered files rejected | `test_tampered_payment_file_rejected` |
| Quality gate | Failing error-severity rule -> run failed, marts not refreshed | `test_quality_gate_blocks_on_failure` |

## 5. Orchestration

- **Reference runner** (`orchestration/runner.py`, executed in this prototype):
  - topological ordering of the task graph;
  - one transaction per task, plus a separate autocommit connection for logging, so failure evidence survives a rollback;
  - retries of transient errors;
  - skipping of downstream tasks after a failure;
  - audit events at start and finish.
  - Command line: `python -m orchestration.runner --mode incremental|full [--no-dq-gate]`.
- **Airflow** (`orchestration/airflow/dags/ridwip_daily.py`): the same tasks as an Airflow DAG for production scheduling (SLA alerts, backfills, UI). It is **provided but not executed** in this environment.
- **Triggering from the console:** `POST /api/pipelines/run` (permission `pipelines:run`) starts the runner in a background thread. In production the API should call the scheduler's REST API instead, so the API never holds ETL credentials.

## 6. Streaming: when Kafka would be justified

Kafka (or another log broker) is justified if DGIE confirms a requirement for near-real-time border dashboards (for example, sub-five-minute queue monitoring at major posts). In that case:
- border events are published by the border system or by CDC;
- a consumer writes to Bronze using the same idempotent loader;
- a small "speed" mart is refreshed every few minutes.

Until that requirement exists, batch plus the event consumer covers every confirmed need at much lower operational cost (ADR-006).

## 7. Throughput (measured)

Throughput, measured per task at 100k and 1M border events, is reported in [../testing/performance-results.md](../testing/performance-results.md) §3.1. At 1M border events a full refresh took 12.5 min and a daily increment 2.6 min. The two largest costs are the fact load (FK checks, §4.2 there) and Border deduplication (per-row function calls, §5.1 there).

**Extraction lookback.** Incremental extraction re-reads `change_column >= watermark − RIDWIP_EXTRACT_LOOKBACK_HOURS` (default 24 h). This catches rows that are committed late with an older timestamp. Bronze idempotency absorbs the overlap, and the watermark never moves backwards. Rows back-dated beyond the window are still missed. Reconciliation reports them as `mismatch`, and log-based CDC is the production answer (performance results §4.7).
