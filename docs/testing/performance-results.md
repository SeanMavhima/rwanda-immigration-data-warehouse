# Performance and Scalability Results

**Status:** measured on a single development workstation with synthetic data only. These figures show how the design behaves as volume grows and where it breaks. They are **not** capacity figures for a DGIE production environment, whose hardware, volumes and workload are UNKNOWN (stakeholder questions Q-INF, Q-DATA).

All raw evidence is in `tests/performance/results/`:

| File | Content |
|---|---|
| `benchmark_20261218_190455.json` | Final benchmark: medium, large, API load, 10M stress |
| `benchmark_20261218_171306.json` | Earlier benchmark (before the DQ10 and parallel-safety fixes) |
| `run_medium_and_aborted_large.log`, `large_run1_tasks_before_dq10_fix.json` | The first large run, stopped because of the DQ10 defect (§4.1) |
| `dq10_before_after.txt` | EXPLAIN ANALYZE of DQ10 before and after the rewrite |
| `fact_fk_experiment.txt` | Fact load with and without FK triggers |
| `rls_parallel_experiment.txt` | Query latency with RLS functions PARALLEL UNSAFE vs SAFE, at 10M rows |
| `api_load_after_pool_fix.txt` | API load test after the connection-pool fix |
| `noop_after_shortcircuit.txt` | First incremental run after the idle short-circuit was added |
| `backfill_and_idle_at_stress.txt` | Lookback backfill of missed rows, and a measured idle run, at 10M rows (§4.7) |
| `plans/` | EXPLAIN (ANALYZE, BUFFERS) plan for every benchmark query at every scale |

Reproduce with `python tests/performance/benchmark.py --scales medium large --api-load --stress-rows 10000000`. The harness uses dedicated databases (`ridwip_source_perf`, `ridwip_dw_perf`), never the development or test databases.

---

## 1. Test environment

| Item | Value |
|---|---|
| Host | Windows 11 Pro (10.0.26300), 16 logical CPUs, 14 GB RAM, local SSD |
| PostgreSQL | 17.12 (embedded binaries, single instance, no replica) |
| Settings | `shared_buffers` 128MB, `work_mem` 32MB, `maintenance_work_mem` 512MB, `effective_cache_size` 4GB, `max_parallel_workers_per_gather` 2, `random_page_cost` 1.1, `jit` on, `max_wal_size` 4GB (see `infrastructure/postgresql/postgresql.conf`) |
| Python | 3.13.9; API served by one uvicorn worker |
| Data | Synthetic only (`synthetic-data/generate.py`). No real records were used. |

**Environment caveat.** The workstation was in normal use during the runs: browsers and the editor were open, and only about 1.9 GB of RAM was free. The same tasks ran 2 to 4 times slower in the evening runs than in the morning runs. Treat the numbers as an order of magnitude, and compare scales only within one benchmark run. `shared_buffers` was left at 128MB deliberately, to stay safe on a shared machine. The production configuration (`infrastructure/postgresql/postgresql.production.conf`) sizes memory for a dedicated server.

## 2. Workload

| Scale | Border events | Applications (all services) | Payments | API messages |
|---|---:|---:|---:|---:|
| small (test suite) | 1,000 | - | - | - |
| medium | 100,000 | 21,155 | 18,635 | 38,774 |
| large | 1,000,000 | 211,562 | 185,619 | 68,664 |
| stress (query only) | 10,000,000 fact rows | as large | as large | as large |

The stress level adds 9,009,766 synthetic rows **directly** to `gold.fact_border_movement` (bypassing ETL) to test query behaviour at 10M rows. It does not test the pipeline at 10M.

**Benchmark queries** (`tests/performance/benchmark.py`). Each query runs as `ridwip_query_ro`, the role the query explorer uses, so row-level security is active. Each figure is the median of 5 runs after one warm-up run (3 runs at stress). The scoped column uses the scope `RBG,RBP` (two border posts), like the `analyst_rubavu` demo user.

| ID | Question | Shape |
|---|---|---|
| Q1 | Movements by month, post and direction, last 6 months | 3-way star join, partition pruning (6 partitions) |
| Q2 | Movements by nationality group and year, full history | Star join over all 47 partitions |
| Q3 | Same as Q2, from `mart_border.movement_daily` | Mart |
| Q4 | Processing-time p50/p90 by service and month | Ordered-set aggregate on `fact_application` |
| Q5 | One post, one day, by hour | Drill-down |
| Q6 | Executive KPI: received, approved, approval rate | Mart (dashboard query) |

## 3. Results

### 3.1 Pipeline (final benchmark)

| Measure | medium | large |
|---|---:|---:|
| Data generation | 9.1 s | 67.9 s |
| **Full pipeline** | **125.9 s** | **751.6 s (12.5 min)** |
| Incremental run, no source change (before the idle short-circuit, §4.6) | 17.7 s | 154.7 s |
| Daily increment (32 / 324 visa decisions, 3 nationality corrections, 200 border events) | 19.3 s | 156.3 s |
| Reconciliation of the full run | all match | all match |
| DQ rules passed | 13 / 14 | 14 / 14 |
| Database size | 289 MB | 2,205 MB |

The DQ failure at medium is a planted defect in the synthetic data, which the rule is designed to catch. At large scale it did not occur.

**Slowest tasks of the large full run:**

| Task | Seconds | Share |
|---|---:|---:|
| gold_facts | 283.8 | 38 % |
| silver_border_dedup | 162.3 | 22 % |
| extract_border_crossing (1M rows) | 71.1 | 9 % |
| silver_entity_resolution | 63.2 | 8 % |
| silver_standardise | 57.6 | 8 % |
| analyze_stats | 40.7 | 5 % |
| refresh_marts | 15.2 | 2 % |
| gold_dimensions | 10.2 | 1 % |

From medium to large, data grew 10× and the full run took 6.0× longer, so the pipeline scaled slightly better than linear. The dominant costs are row-by-row work, which §5 addresses: FK checks during the fact load, and per-row function calls in deduplication and tokenisation.

### 3.2 Query latency (median ms; scope ALL / scope RBG,RBP)

| Query | medium | large | stress 10M (benchmark) | stress 10M after RLS fix (§4.4) |
|---|---:|---:|---:|---:|
| Q1 star join, 6 months | 40.4 / 15.2 | 204.6 / 103.7 | 2,049.5 | **775.1 / 412.3** |
| Q2 full history | 105.4 / 58.1 | 875.3 / 471.1 | 9,990.2 | **3,579.7 / 2,149.9** |
| Q3 same question from the mart | 82.1 / 86.9 | 182.2 / 171.9 | 167.0 | - |
| Q4 processing-time percentiles | 52.9 / 11.9 | 590.1 / 125.1 | 540.2 | 582.7 / 111.4 |
| Q5 drill-down, one post, one day | 1.9 / 2.3 | 3.3 / 3.3 | 9.7 | - |
| Q6 executive KPI (mart) | 1.6 / 1.6 | 1.9 / 1.9 | 1.9 | - |

Observations:

- **Marts make dashboard latency independent of volume.** Q6 stays under 2 ms from 100k to 10M rows. Q3 answers the Q2 question in 167 ms at 10M rows, 21× faster than Q2 after the fix and 60× faster than the benchmark figure. At medium scale the mart gives almost no gain (1.3×), because the fact table is still small. That is expected, not a defect.
- **Partition pruning works.** Q1 reads 6 of 47 monthly partitions, and Q5 reads one partition (`fact_border_movement_202608`, by index). Q5 stays under 10 ms at 10M rows.
- **Row-level security reduces work, not only rows.** Scoped queries are faster (Q4: 125 ms against 590 ms at large), because the planner pushes the scope predicate into the scan.
- **Ad-hoc full-history queries on 10M rows take seconds.** Q2 needs 2 to 4 s even with parallel workers. Questions over the full history should go to a mart (§5.3).

### 3.3 API load

20 virtual users for 30 s, against one uvicorn worker, with the warehouse in the 10M stress state. Each client logs in once as `analyst` (password and OTP), then cycles through five analytics endpoints: KPIs, border posts, movements by direction, processing times, and hourly movements at one post. The query explorer was not part of the mix.

| Run | Requests | Errors | Throughput | p50 | p95 | p99 |
|---|---:|---:|---:|---:|---:|---:|
| Before the pool fix (benchmark) | 792 | 0 | 25.6 rps | 708.9 ms | 1,024.0 ms | 1,213.1 ms |
| **After the pool fix (§4.5)** | **1,825** | **0** | **60.2 rps** | **312.6 ms** | **457.9 ms** | **495.8 ms** |

## 4. Defects found by testing at scale, and their fixes

Each of these was invisible at the 1,000-row scale of the unit and integration tests. Each was found here, fixed or documented, and where possible covered by a regression test.

### 4.1 DQ rule DQ10 was quadratic (fixed)

DQ10 checks that every payment refers to a known application. Its `NOT EXISTS` inside an aggregate `FILTER` ran as a correlated SubPlan: one index probe per payment, at 5.8 ms each. At 185,619 payments that is about 18 minutes, and the first large run was stopped after 359 s inside `dq_checks`. Rewritten as a hash anti-join (`database/warehouse/085_governance_seed_dq_rules.sql`): **0.62 s** for all rows, against 11.6 s for a 2,000-row sample before the rewrite. Results are identical (225 / 1 on the test database, 226 / 2 on development). Plans are in `dq10_before_after.txt`.

### 4.2 FK triggers dominate the fact load (documented, not applied)

`gold.fact_border_movement` has 9 foreign keys. Inserting 79,184 rows took 20.1 s with the FK triggers active. Dropping the FKs, inserting and then re-adding and validating them took 14.6 s (5.9 s + 8.7 s). This is the standard bulk-load pattern, but it needs an exclusive lock and careful error handling. It is recommended for the border domain (roadmap stage 2) and not applied in the prototype.

### 4.3 ETL helper functions blocked parallel plans (fixed)

The seven Silver helper functions (`silver.tok`, `silver.country`, ...) were created `PARALLEL UNSAFE`, the PostgreSQL default. An aggregate over them on 1M Bronze rows took 84.3 s serially and 28.3 s once they were declared `PARALLEL SAFE`. They are safe to declare, because they read only `ref.code_map` and the session's pepper setting. The Silver deduplication CTAS still runs serially, because it calls the functions above a `DISTINCT ON` and reads a temporary table (see `docs/database/query-execution.md` B8).

### 4.4 RLS functions blocked parallel plans on every fact query (fixed)

`gold.org_scope_allows(text)` and `gold.allowed_org_sks()` back the row-level security policies. Because they were PARALLEL UNSAFE, every query on a fact table ran serially, which is why the benchmark JSON shows `parallel: false` everywhere. Declaring them `PARALLEL SAFE` (`database/marts/070_marts.sql`) at 10M rows gave:

| Query | Scope | UNSAFE | SAFE | Speed-up |
|---|---|---:|---:|---:|
| Q1 | ALL | 2,097.0 ms | 775.1 ms | 2.7× |
| Q2 | ALL | 11,438.6 ms | 3,579.7 ms | 3.2× |
| Q1 | RBG,RBP | 957.4 ms | 412.3 ms | 2.3× |
| Q2 | RBG,RBP | 6,446.8 ms | 2,149.9 ms | 3.0× |
| Q4 | either | no change | - | (ordered-set aggregate; not parallelised) |

Result digests are identical before and after for every query and scope, so the policies still filter the same rows. The functions read only the `ridwip.org_scope` setting, which PostgreSQL copies to parallel workers. `tests/security` still passes.

### 4.5 Connection pool discarded every connection (fixed)

The pool's reset hook ran `RESET ALL` / `RESET ROLE` inside an open transaction, so each connection came back in the INTRANS state and the pool threw it away. In the benchmark, 791 of 792 requests opened a new PostgreSQL connection. The fix (`backend/app/db.py`) runs the reset in autocommit mode. In a demonstration, 40 checkouts opened 40 backends with the old hook and 3 with the fix. Throughput rose from 25.6 to 60.2 rps and p95 fell from 1,024 to 458 ms (§3.3). `tests/api/test_analytics.py::test_pooled_connections_do_not_leak_role_or_scope` now asserts that the number of distinct backend PIDs stays within the pool size, and that no connection is lost.

### 4.6 A no-change incremental run cost 155 s at large (fixed)

With no new source data, the incremental run still re-ran entity resolution (81 s), statistics (26 s), the marts (20 s) and DQ (12 s). The runner (`orchestration/runner.py`) now compares each Bronze table's highest `bronze_id` with its Silver watermark. When no entity has pending rows, it marks the transform, mart and statistics tasks `skipped`, while extraction, DQ and reconciliation still run. Full mode never skips. `test_pipeline_idempotent` asserts the idle path, and the increment test asserts the non-idle path.

The first run measured after this change (run 4, 328.8 s, `noop_after_shortcircuit.txt`) was correctly **not** idle: there were genuine leftover rows (226 payments and 12,218 API events). An idle run at the 10M state took 47.7 s, against 154.7 s for a no-change run at 1M rows before the fix (§4.7).

### 4.7 Incremental extraction missed back-dated rows (fixed; data loss in the benchmark run)

**Finding.** After the benchmark, the perf source had 1,000,200 border events and Bronze had 1,000,000. The 200 increment events were never extracted. The connector selected `change_column >= watermark`. In the large dataset, late-arriving events carry `created_at` values after the generator's end date, up to the day the data was generated. The generator then stamped the increment rows with a time *before* those, so they sat behind the watermark. Reconciliation detected the gap (runs 3 and 4: `mismatch`, source 1,000,200 against Bronze 1,000,000). The benchmark JSON showed "all match" only because it reported the full run alone.

The real-world equivalent is a row committed late with a timestamp older than the last extracted row: long transactions, clock skew, or back-dated corrections in a source system. Watermark extraction cannot guarantee completeness in that case.

**Fixes:**

1. **Lookback window.** Incremental extraction now reads `change_column >= watermark − lookback` (`RIDWIP_EXTRACT_LOOKBACK_HOURS`, default 24 h; `ingestion/connectors/postgres_watermark.py`). Re-read rows are absorbed by Bronze idempotency (`ON CONFLICT (source_pk, record_hash) DO NOTHING`), and the watermark never moves backwards.
2. **Generator.** Increment timestamps now fall after every existing `created_at` (`synthetic-data/generate.py`).
3. **Reporting.** The benchmark now reports the increment run's reconciliation (`increment_reconciliation_all_match`) and whether the no-op run was idle (`noop_idle`).
4. **Regression test.** `tests/pipeline/test_pipeline_end_to_end.py::test_backdated_source_rows_lookback_and_reconciliation` inserts one back-dated row 2 h behind the watermark and one 3 days behind it. It asserts that the first is extracted, that the second is reported by reconciliation as a mismatch of exactly 1, and that the watermark does not regress. The test **fails** with `RIDWIP_EXTRACT_LOOKBACK_HOURS=0` and passes with the default.

**Residual risk.** A lookback narrows the gap but cannot close it. A row back-dated by more than the window is still missed, and reconciliation still reports it. The production answer is log-based CDC from the source systems (IR-01; roadmap stage 2), with reconciliation as the control that proves completeness.

**Backfill and idle run at the 10M state** (`backfill_and_idle_at_stress.txt`):

| Run | Lookback | Seconds | Idle | Notable tasks |
|---|---|---:|---|---|
| 5: backfill | 720 h (30 days) | 347.4 | no | `extract_border_crossing` re-read 9,741 rows, **200 new**; `extract_visa_application` re-read 3,214, **324 new**; refresh_marts 143.9 s, entity resolution 76.7 s, DQ 57.0 s, statistics 39.5 s |
| 6: no change | 24 h (default) | **47.7** | **yes** | DQ 42.2 s, reconcile 2.9 s; every extract under 0.3 s (the lookback re-read 1 to 431 rows per entity, and Bronze absorbed all of them); transforms, marts and statistics skipped |

- The defect also affected **visa applications**. The benchmark increment's 324 visa decisions had been missed in the same way. After the backfill, reconciliation shows source = Bronze for every entity.
- After run 5 the border entity still reports `mismatch`, but only at Gold: Gold holds 10,000,200 rows against an expected 990,434. The difference, 9,009,766, is exactly the number of rows the stress test inserted directly into Gold. Source, Bronze and Silver all hold 1,000,200 rows. Reconciliation is right to flag Gold rows that have no Silver origin.
- The idle run is now dominated by DQ checks over the 10M-row facts (42 s). Without the short-circuit, the no-change run took 154.7 s at 1M rows. Restricting DQ to the partitions touched since the last run would cut most of the remaining time; that is recommended, not implemented.

## 5. Recommended optimisations (not implemented)

1. **Set-based tokenisation and deduplication.** Replace per-row calls of `silver.tok()` / `silver.country()` in the dedup CTAS with joins to `ref.code_map` and one `hmac()` expression, and write to an unlogged staging table instead of a temporary table so workers can read it. Target: `silver_border_dedup` (162 s at large).
2. **FK bulk-load pattern for facts** (§4.2), with a verification step that re-adds and validates the constraints. Target: `gold_facts` (284 s at large).
3. **A monthly roll-up mart for full-history questions.** `mart_border.movement_daily` already serves Q2-type questions in about 170 ms. A monthly mart would also cover the analyst explorer's most common full-history queries, which take 2 to 4 s on 10M raw facts.
4. **Memory sizing on a dedicated server.** `shared_buffers` ≈ 25 % of RAM and `effective_cache_size` ≈ 70 % (see `postgresql.production.conf`). Then re-run this benchmark on the target hardware before agreeing on SLOs.
5. **Read replicas for BI** (PR-03), once concurrent users exceed what one primary can serve.

## 6. SLO assessment

PR-01 and PR-02 are the proposed requirements in `docs/requirements/01-requirements-specification.md`. The SLOs marked *(proposed here)* are added by this document and need stakeholder confirmation.

| SLO | Target | Measured | Status |
|---|---|---|---|
| PR-01 Executive KPI query on 1M-row facts | P95 < 2 s | Q6: median 1.9 ms, max 2.3 ms at large (5 runs); API p95 458 ms under load | **Met** |
| PR-02 Nightly batch at the "large" scale | < 1 h | Full refresh 12.5 min; daily increment 2.6 min | **Met** |
| API p95 at 20 concurrent users *(proposed here)* | < 1 s | 1,024 ms before the pool fix; 458 ms after | **Met after the fix** |
| Drill-down on one post and one day at 10M rows *(proposed here)* | < 100 ms | Q5: 9.7 ms | **Met** |
| Analyst full-history query on 10M rows *(proposed here)* | < 5 s | Q2: 10.0 s before the RLS fix; 3.6 s after (ALL scope) | **Met after the fix** (marginal; see §5.3) |
| Extraction completeness *(proposed here)* | Source = Bronze on every run | Not met in the benchmark increment run (200 border events and 324 visa updates missed); recovered by a lookback backfill, with reconciliation as the control | **Met within the lookback window**; CDC needed for a guarantee |
| Idle incremental run at 10M fact rows *(proposed here)* | < 5 min | 47.7 s | **Met** |
| Pipeline at 10M border events | - | **Not tested.** The stress test is query-only. | Open |

## 7. Limitations

- One shared workstation, not dedicated server hardware. Timings varied 2 to 4× between morning and evening runs (§1).
- The 10M level tests queries only. The pipeline was tested up to 1M border events.
- Medians of 5 runs (3 at stress). The tail latency of individual queries was not characterised beyond the min/max recorded in the JSON.
- The API load test used one uvicorn worker and one client machine, with no TLS or proxy in the path.
- Synthetic data has uniform, generator-defined distributions. Real data skew (one dominant border post, seasonal peaks) could change plans and timings.
- The Docker Compose deployment was not benchmarked.
