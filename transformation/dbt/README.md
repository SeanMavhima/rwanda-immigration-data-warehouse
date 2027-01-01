# dbt migration path (not used in the prototype)

The prototype transforms data with plain, idempotent SQL files run by `orchestration/runner.py`:
- `transformation/sql/silver/010_standardise.sql`, `020_border_dedup.sql`, `030_entity_resolution.sql`
- `transformation/sql/gold/010_dimensions.sql`, `020_facts.sql`
- mart refresh: `ops.refresh_marts()` (materialised views, `database/marts/070_marts.sql`)

**dbt is not installed and no dbt project exists here.** This note explains how the SQL would map onto dbt if DGIE adopts it. dbt is recommended for documentation, generated lineage and declarative tests.

| Prototype object | dbt equivalent | Materialisation |
|---|---|---|
| `bronze.*` | `sources:` (source freshness on `ingested_at`) | n/a (loaded by connectors) |
| `silver.*` standardisation | `models/silver/*.sql` | `incremental` with `unique_key`, `on_schema_change: fail` |
| `silver.person` / `person_xref` (label propagation) | Python model or a pre-hook macro; the iterative SQL is not a natural fit for one SELECT | `table` |
| `gold.dim_*` SCD2 | `snapshots/` (`strategy: check`) feeding the dimension models | snapshot + `table` |
| `gold.fact_*` (partitioned) | `incremental` with `incremental_strategy: delete+insert` on the partition key | incremental |
| `mart_*` materialised views | `models/marts/*.sql` | `materialized_view` (dbt-postgres ≥ 1.6) |
| `ops.dq_rule` SQL rules | generic tests (`not_null`, `unique`, `relationships`, `accepted_values`) + singular tests for DQ03/DQ04; `severity: error` reproduces the quality gate | tests |
| `gov.lineage_edge` | `dbt docs generate` manifest | generated |
| `silver.tok()` pepper session setting | `on-run-start` hook calling `set_config('ridwip.pepper', env_var('RIDWIP_PEPPER'), false)` | hook |

The prototype's controls must survive a migration:
1. **The allow-list stays in the connectors.** dbt cannot stop a column from landing in Bronze.
2. **Grants and RLS stay in migrations** (`database/warehouse/095_security.sql`), not in dbt `grants:` alone.
3. **The quality gate** must still prevent the mart models from running when an error-severity test fails (`dbt build` stops dependent models on a test failure).
