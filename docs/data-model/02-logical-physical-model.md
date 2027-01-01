# Logical and physical data model

> Executable DDL: [database/](../../database) (applied in order by `database/migrate.py` from `database/migrations/manifest.json`).
> Every table, column, key, index, partition, classification, retention code and lineage edge is listed in the generated [03-table-dictionary.md](03-table-dictionary.md).

## 1. Layers and schemas

| Schema | Layer | Contents | Who can read |
|---|---|---|---|
| `staging` | landing | UNLOGGED copies of each extract batch (truncated per batch) | ETL |
| `bronze` | raw | Append-only JSONB payload, `source_pk`, `record_hash` (MD5 of the canonical JSON), `etl_run_id`, `ingested_at`. UNIQUE(`source_pk`, `record_hash`) makes re-delivery idempotent | ETL (insert/select only), DPO via break-glass |
| `silver` | cleansed + integrated (3NF) | Typed, standardised entities, identity tokens, person resolution, quarantine | ETL, steward (aggregates), DPO |
| `ref` | reference data | Countries, geography, posts, services, categories (effective-dated), statuses, document types, FX, code maps | ETL, steward, analyst |
| `gold` | dimensional EDW | 16 dimensions (incl. role-playing views), 4 facts, 1 bridge, 5 fact views | Analyst (person keys hidden from query role) |
| `mart_*` | data marts | Materialised aggregates + scope-filtered, suppressing views | Viewer, analyst |
| `semantic` | metrics layer | `semantic.metric` (14 governed definitions) | All BI roles |
| `gov` | governance | Catalogue, columns, lineage, glossary, DSAs, sources, retention, PII registry, access and subject requests | Steward, DPO, auditor |
| `ops` | operations | Runs, tasks, watermarks, contracts, drift, reconciliation, DQ rules/results, file receipts | ETL, engineer, auditor |
| `audit` | accountability | `audit.event` hash chain, verification function | Auditor (read), `audit.log_event` (definer) for writers |
| `app` | application | Users, roles, permissions, query history | API service role, auditor (no secrets) |

## 2. Logical model: Gold galaxy

See diagram **D11** in [../architecture/02-architecture-views.md](../architecture/02-architecture-views.md). Grain of each fact:

| Fact | Grain (one row per...) | Type | Measures | Key dimensions |
|---|---|---|---|---|
| `fact_application` | application (any service), updated as milestones arrive | Accumulating snapshot | `application_count`, `is_decided`, `is_approved`, `is_rejected`, `processing_days`, `within_charter_target`, `fee_amount_usd` | date (submitted, decision, issued: role-playing), service, service category (SCD2, point-in-time), person, nationality, organisation, channel, status, age band |
| `fact_border_movement` | de-duplicated crossing event | Transaction | `movement_count`, `is_late_arrival` | date, time, border post (SCD2), organisation, person, nationality, document type, movement profile (junk), age band |
| `fact_revenue` | payment transaction (incl. reversals) | Transaction | `amount_original`, `amount_usd`, `amount_rwf`, `is_reversal` | date, service, channel; degenerate `payment_nk`, `application_nk` |
| `fact_flight_movement` | flight × direction (final transmission) | Periodic aggregate (pre-aggregated upstream) | `passengers_total`, `crew_total` | date, time, border post (airport), carrier, other airport |

**Point-in-time dimension lookups.** For SCD2 dimensions the fact load picks the version valid at the business event time, for example:

```sql
-- transformation/sql/gold/020_facts.sql (excerpts)
LEFT JOIN gold.dim_service_category sc ON sc.category_code = a.category_code
      AND (a.submitted_at AT TIME ZONE 'Africa/Kigali')::date >= sc.valid_from
      AND (a.submitted_at AT TIME ZONE 'Africa/Kigali')::date <= sc.valid_to
...
LEFT JOIN LATERAL (
     SELECT d.person_sk, d.nationality_country_sk, d.birth_year FROM gold.dim_person d
     WHERE d.person_pid = sp.person_pid AND a.submitted_at >= d.valid_from AND a.submitted_at < d.valid_to
     LIMIT 1) dp ON true
```

A visa submitted in 2023 therefore keeps the 50 USD fee version of category `V-AU`, while one submitted in 2024 resolves to the 0 USD version (an illustrative SCD2 demonstration).

**Unknown members.** Every dimension has a `-1` member. A fact whose post code, nationality or person cannot be resolved still loads, so no event is lost. DQ07 measures how many such facts there are.

## 3. Physical design decisions

### 3.1 Keys
- **Surrogate keys** are `GENERATED ALWAYS AS IDENTITY` (not sequences that callers set), so applications cannot forge keys.
- **Natural keys** are kept for reconciliation: `UNIQUE (source_system, application_nk)` on `fact_application`, and `UNIQUE (event_id, movement_date)` on the movement fact. The partition key must be part of every unique constraint on a partitioned table.
- The **pseudonymous person key** is `person_pid = 'P-' || left(hmac(person_uid, pepper || ':pid'), 20)`. It is stable across runs and cannot be reversed without the pepper.

### 3.2 Partitioning
- `gold.fact_border_movement` is `PARTITION BY RANGE (movement_date)`, with **monthly** partitions created on demand by `ops.ensure_month_partitions()` during each load.
  - Benefits: partition pruning for time-bounded queries, cheap archival (`DETACH PARTITION`), and smaller indexes per partition.
  - Monthly granularity keeps the partition count manageable: 12 per year, about 120 for 10 years. Weekly partitions would multiply planning overhead without a pruning benefit for monthly reporting.
- `fact_application` is not partitioned. Its volume per year is far lower than movements (illustratively), and it is updated in place as an accumulating snapshot. Partition it by `submitted_date_key` only if it grows past tens of millions of rows.
- Bronze tables are candidates for partitioning by `ingested_at` in production, so that the 90-day retention becomes a partition drop instead of a `DELETE`.

### 3.3 Indexing strategy

| Index | Why |
|---|---|
| `fact_border_movement (border_post_sk, date_key)`, `(nationality_sk, date_key)` | The most common filters (post, nationality) combined with a time range |
| `fact_border_movement BRIN (movement_date)` | Tiny index for naturally ordered time data; complements partition pruning inside a partition |
| `fact_border_movement (person_sk)` | Unique-traveller counts and drill-through for authorised roles |
| `dim_person (person_pid) WHERE is_current` (unique, partial) | Enforces exactly one current version, and gives a fast current lookup |
| `dim_person (person_pid, valid_from, valid_to)` | Point-in-time lookups during fact load |
| `silver.border_crossing (doc_token, post_code, direction, event_ts)` | The double-scan detection window probe |
| Unique indexes on every materialised view | Required for `REFRESH MATERIALIZED VIEW CONCURRENTLY`, so readers are never blocked |
| `ops.*`, `audit.event (occurred_at)` | Operational lookups, audit queries by time |

Indexes are deliberately **not** created on low-selectivity flags (`is_late_arrival`, `direction`). Those are served by the junk dimension or by sequential scans of a pruned partition.

### 3.4 Storage, constraints and integrity
- Every FK is declared, including those from the partitioned fact (supported since PostgreSQL 12), and they are validated on load.
- CHECK constraints encode business rules that must never be violated in Gold, for example `decision_at >= submitted_at` on `fact_application`, `direction IN ('IN','OUT')`, and an allocation weight between 0 and 1. Rules that *may* be violated by source data are enforced earlier, in Silver, which sends violations to quarantine with reasons instead of failing the batch.
- The staging tables are UNLOGGED: they are fast, they are not replicated, and they are rebuilt each batch.
- Text identifiers use `varchar(n)`. Fixed-width `char(n)` is used only for ISO codes and hashes. A defect in which `char(3)` padded `'IN'` to `'IN '` was found during visual testing and corrected.

## 4. Data marts

### 4.1 Immigration Operations mart (`mart_ops`)

| Object | Grain | Purpose |
|---|---|---|
| `mv_application_monthly` -> view `application_monthly` | month × service × category × channel × organisation | Received, decided, approved, rejected, pending, total processing days, within target, fees |
| `mv_processing_time_monthly` -> view `processing_time_monthly` | month × service | Decided count, mean, P50, P90, % within (illustrative) charter target |

```sql
-- Backlog and approval rate for the last 12 months (what the Operations page runs)
SELECT service_code, sum(received) AS received, sum(pending) AS pending,
       round(100.0 * sum(approved) / nullif(sum(decided), 0), 1) AS approval_rate
FROM mart_ops.application_monthly
WHERE month_start > (SELECT max(month_start) FROM mart_ops.application_monthly) - interval '12 months'
GROUP BY service_code ORDER BY received DESC;
```

### 4.2 Border Movement Analytics mart (`mart_border`)

| Object | Grain | Purpose |
|---|---|---|
| `mv_movement_daily` -> `movement_daily` | day × post × direction × mode × nationality group | Volumes, late records |
| `mv_movement_monthly_nationality` -> `movement_by_nationality` | month × post × direction × nationality | Nationality trends, **with small-cell suppression** (`movements` is NULL and `is_suppressed` is true when < 10) |
| `mv_hourly_profile` -> `hourly_profile` | post × weekday × hour | Average movements per day (staffing) |
| `mv_flight_daily` -> `flight_daily` | day × airport × direction | Flights and passengers (from aggregates) |

```sql
-- Seasonality: average daily entries by month of year, land vs air
SELECT extract(month FROM movement_date) AS month_of_year, transport_mode,
       round(sum(movements)::numeric / count(DISTINCT movement_date), 1) AS avg_daily_entries
FROM mart_border.movement_daily
WHERE direction = 'IN'
GROUP BY 1, 2 ORDER BY 1, 2;
```

### 4.3 Management and Strategic Reporting mart (`mart_strategic`)
- `mv_monthly_indicator` holds a narrow `(month_start, indicator_code, value)` table of 13 national indicators (applications and approvals per service, movements in and out, revenue). It is the single source for the strategic KPI page and for forecasting.
- `kpi_summary` compares the last 12 months with the prior 12 months.

```sql
SELECT indicator_code, last_12m, prior_12m, change_pct FROM mart_strategic.kpi_summary ORDER BY indicator_code;
```

### 4.4 Revenue mart (`mart_revenue`) *(additional)*
`mv_revenue_daily`: day × service × channel, with transactions, reversals, USD and RWF. Fiscal year (July–June) comes from `dim_date`.

### 4.5 Why marts are materialised and then wrapped in views
- **Materialised views** pre-compute expensive aggregates once per load. They are refreshed `CONCURRENTLY`, so dashboards never wait on a lock.
- **Security-barrier views** on top apply organisational scope (`gold.org_scope_allows(org_code)`) and suppression *after* materialisation. A materialised view cannot carry row-level security itself, so the view is the enforcement point. The viewer role is granted the views and never the materialised views.

## 5. Sample records (entirely fictional, from the synthetic generator)

Source (`visa_sys.applicant`, the operational mock; names and numbers are generated, and the `F9` prefix is fictional):

| applicant_id | full_name | date_of_birth | nationality_code | passport_no |
|---|---|---|---|---|
| 100000 | Fatou Schmidt | 2007-05-25 | ITA | F93189885 |
| 100001 | Brian Okello | 1974-04-20 | NG *(alpha-2 defect)* | F94634662 |

Silver (`silver.visa_applicant`): names and numbers are replaced by keyed tokens (truncated here), and codes are conformed:

| applicant_id | name_token | doc_token | birth_date | nationality_iso3 |
|---|---|---|---|---|
| 100000 | 2a3ebbdfe59c... | 9d606e765415... | 2007-05-25 | ITA |
| 100001 | 156f94f9581b... | e9c2e5eb50b6... | 1974-04-20 | NGA *(standardised)* |

Gold (`gold.dim_person`): an SCD2 history created by a nationality correction in the daily increment. The old nationality moves to the Type 3 column:

| person_sk | person_pid | birth_year | sex | nationality_country_sk | previous_nationality_sk | valid_from | valid_to | is_current |
|---|---|---|---|---|---|---|---|---|
| 292 | P-44ff2607f8f1f2c9c7c3 | 1988 | M | 64 | - | 1900-01-01 | 2026-12-18 17:22 | false |
| 445 | P-44ff2607f8f1f2c9c7c3 | 1988 | M | 58 | 64 | 2026-12-18 17:22 | 9999-12-31 | true |

Gold (`gold.fact_application`):

| application_sk | source_system | application_nk | service_sk | submitted_date_key | decision_date_key | is_approved | processing_days | within_target | fee_usd |
|---|---|---|---|---|---|---|---|---|---|
| 260 | visa_sys | 10000000 | 1 | 20241206 | 20241206 | true | 0.43 | true | 50.00 |
| 261 | visa_sys | 10000001 | 1 | 20250411 | 20250412 | true | 1.26 | true | 0.00 |

Mart (`mart_ops.application_monthly`), aggregated, with no person keys:

| month_start | service | category | channel | org | received | decided | approved | pending | fees_usd |
|---|---|---|---|---|---|---|---|---|---|
| 2026-11-01 | VISA | V-TOUR | ONLINE | HQ | 1 | 1 | 1 | 0 | 50.00 |
| 2026-11-01 | VISA | V-AU | ARRIVAL | KGL | 1 | 1 | 1 | 0 | 0.00 |

## 6. What is deliberately absent from analytical layers

These are never in Gold or the marts (tested by `tests/security/test_db_security.py`):
- names;
- passport, ID and other document numbers;
- national IDs;
- e-mail addresses and phone numbers;
- full dates of birth (Gold has the birth year only, and marts use age bands);
- officer identifiers;
- biometric data of any kind;
- PNR attributes;
- refugee case data.

Gold also holds no free-text fields copied from sources.
