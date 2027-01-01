# How a Query Travels Through RIDWIP, and How to Make It Fast

Every plan in this document is **real output** from the prototype's PostgreSQL 17.12, run against synthetic data:
- the **dev** warehouse (`small` scale: 991 movements, 259 applications);
- the **medium** benchmark warehouse (99,027 movements, 21,155 applications), saved in `tests/performance/results/plans/`;
- the **large** warehouse (≈990k movements) for the DQ10 case.

Plans are abridged only where marked `...`. Latency figures for all scales (100k, 1M and 10M fact rows) are in [../testing/performance-results.md](../testing/performance-results.md).

---

## Part A: The 12 steps, followed for one dashboard tile

**Tile:** *Executive dashboard -> "Border movements", monthly entries and exits.*

| # | Step | What happens in RIDWIP | Where |
|---|---|---|---|
| 1 | User opens a dashboard | The browser loads `/dashboard`. The console already holds a JWT, obtained at login with password + TOTP | `frontend/app/(console)/dashboard/page.tsx` |
| 2 | Dashboard generates a request | The chart asks for `GET /api/analytics/metric/movements?by=direction&grain=month`. The client never sends SQL | `useApi(...)` |
| 3 | Request reaches the semantic layer | `query_metric()` reads the governed definition of `movements` from `semantic.metric`: relation `mart_border.movement_daily`, measure `sum(movements)`, time column `movement_date`, allowed dimensions. `by` and `grain` must be on the allow-list; values become bind parameters | `backend/app/services/semantic.py` |
| 4 | Authentication and authorisation | The JWT is verified (signature, `exp`, `iss`). `require("dashboard:view")` checks the permission. The pooled connection then runs `SET TRANSACTION READ ONLY`, `SET LOCAL ROLE ridwip_viewer` and `set_config('ridwip.org_scope', 'ALL', true)`, plus a `statement_timeout`. From here on **the database itself** enforces what this user may read | `backend/app/security/auth.py`, `backend/app/db.py` |
| 5 | Optimiser analyses the SQL | Parse -> analyse (names resolved; privileges on `mart_border.movement_daily` checked for `ridwip_viewer`) -> **rewrite** (the view is expanded into its materialised view plus the scope filter) -> plan | PostgreSQL |
| 6 | Execution plan generated | Cost-based search over access paths, join orders and aggregation strategies (Part B) | PostgreSQL |
| 7 | Relevant partitions scanned | The mart is a small materialised view. When fact tables are read, only matching monthly partitions are scanned (Part B §B5) | |
| 8 | Indexes and statistics used | The date predicate uses the mart's B-tree index. Row estimates come from `pg_statistic`, refreshed by the `analyze_stats` task after each load | |
| 9 | Joins | None for this tile (the mart is pre-joined). Star joins on Gold are hash joins (Part B §B3) | |
| 10 | Aggregation | Sort + GroupAggregate on (month, direction) | |
| 11 | Results returned | 22 rows of JSON (`period`, `dimension`, `value`). The connection is reset (`RESET ALL`, `RESET ROLE`) before it returns to the pool | |
| 12 | Visualisation rendered | The LineChart assigns each direction its fixed series colour, draws the axes at true pixel size, and offers hover and a table view | `frontend/components/charts.tsx` |

**The SQL generated in step 3** (with the bound date literal filled in for display):
```sql
SELECT date_trunc('month', "movement_date")::date AS period, "direction" AS dimension, sum(movements) AS value
FROM "mart_border"."movement_daily"
WHERE true AND "movement_date" >= '2026-01-01'
GROUP BY 1, 2 ORDER BY 1, 2;
```
**Its plan, executed as `ridwip_viewer`** (`EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)`, dev warehouse):
```
GroupAggregate (actual time=1.944..2.037 rows=22 loops=1)
  Group Key: ((date_trunc('month'::text, (movement_daily.movement_date)::timestamp with time zone))::date), movement_daily.direction
  ->  Sort (actual time=1.902..1.917 rows=265 loops=1)
        Sort Method: quicksort  Memory: 33kB
        ->  Subquery Scan on movement_daily (actual time=0.611..1.738 rows=265 loops=1)
              ->  Index Scan using mv_movement_daily_movement_date_post_code_direction_transpo_idx on mv_movement_daily
                    Index Cond: (movement_date >= '2026-01-01'::date)
                    Filter: CASE WHEN (COALESCE(current_setting('ridwip.org_scope', true), '') = '') THEN false
                                 WHEN (current_setting('ridwip.org_scope', true) = 'ALL') THEN true
                                 ELSE (org_code = ANY (string_to_array(current_setting('ridwip.org_scope', true), ','))) END
Planning Time: 10.116 ms
Execution Time: 2.157 ms
```
How to read it:
- The **rewriter** has replaced the view `movement_daily` with a scan of the materialised view `mv_movement_daily` plus the **scope filter** (the `CASE`). That filter is part of the view definition, so a user cannot bypass it.
- If the scope is empty the CASE yields `false`, so the view **fails closed**.
- `Index Cond` is evaluated inside the index. `Filter` is applied to each row that the index returns.

---

## Part B: The engine concepts, with evidence

### B1. Parsing, analysis and rewriting
- The **parser** turns text into a parse tree; syntax errors stop here.
- **Analysis** resolves every name against the catalogue and the current `search_path`, then checks privileges. Running as `ridwip_query_ro`, `SELECT person_pid FROM gold.dim_person` fails at this stage with *permission denied for column* (tested).
- The **rewriter** expands views and applies RLS policies. Because the policy `org_scope_read` on `gold.fact_border_movement` is injected here, the RLS predicate appears in every fact plan as `InitPlan` + `Filter: ((InitPlan 1).col1 IS NULL) OR (organisation_sk = ANY ((InitPlan 2).col1))`.
- `EXPLAIN (VERBOSE)` shows the rewritten target list:
```
Limit
  Output: mv_movement_daily.movement_date, mv_movement_daily.month_start, ... mv_movement_daily.late_arrivals
  ->  Seq Scan on mart_border.mv_movement_daily
        Filter: CASE WHEN (COALESCE(current_setting('ridwip.org_scope', true), '') = '') THEN false ...
```

### B2. Cost-based optimisation; sequential vs index scans
The planner estimates each path's cost in abstract units:
- `seq_page_cost` = 1;
- `random_page_cost` = 1.1 (lowered from 4 for SSD storage in the prototype);
- `cpu_tuple_cost` and related CPU costs.

It then picks the cheapest. The estimates depend on **statistics**: row counts, distinct values, most-common values and histograms, collected by `ANALYZE`.

**Selective predicate -> index:**
```
EXPLAIN ANALYZE SELECT count(*) FROM gold.fact_application WHERE person_sk = 42;
Aggregate  (cost=2.37..2.38 rows=1 width=8) (actual time=0.274..0.274 rows=1 loops=1)
  ->  Index Only Scan using fact_app_person_ix on fact_application  (cost=0.15..2.37 rows=1 width=0) (actual ... rows=1 loops=1)
        Index Cond: (person_sk = 42)
        Heap Fetches: 1
Execution Time: 0.314 ms
```
**Non-selective predicate -> sequential scan** (reading everything in page order beats 259 random probes):
```
EXPLAIN ANALYZE SELECT count(*) FROM gold.fact_application WHERE person_sk > 0;
Aggregate  (cost=9.89..9.90 rows=1 width=8) (actual time=0.090..0.091 rows=1 loops=1)
  ->  Seq Scan on fact_application  (cost=0.00..9.24 rows=259 width=0) (actual time=0.021..0.072 rows=259 loops=1)
        Filter: (person_sk > 0)
```
**Combining two indexes (BitmapAnd)**, Q5 "one post, one day" at medium scale:
```
->  Bitmap Heap Scan on fact_border_movement_202608 f  (actual time=0.299..0.317 rows=19 loops=1)
      Recheck Cond: ((movement_date = '2026-08-14'::date) AND (border_post_sk = p.border_post_sk))
      ->  BitmapAnd
            ->  Bitmap Index Scan on fact_border_movement_202608_pkey            (actual rows=76)
                  Index Cond: (movement_date = '2026-08-14'::date)
            ->  Bitmap Index Scan on fact_border_movement_202608_border_post_sk_date_key_idx (actual rows=555)
                  Index Cond: (border_post_sk = p.border_post_sk)
Execution Time: 0.461 ms
```
The two index scans produce page bitmaps (76 and 555 candidate rows). Intersecting them leaves 16 heap pages to visit for 19 rows. Only partition `202608` is touched.

**Estimates vs reality.** Q2 at medium scale estimated `rows=57958` where 99,027 were actual. The RLS predicate `organisation_sk = ANY(<InitPlan>)` cannot be estimated at plan time, so the planner applies a default selectivity. The plan was still correct, because the misestimate did not change the join strategy. Misestimates larger than about 10× are the usual root cause of slow plans; the query explorer flags them (`PlanTree` misestimate warning).

### B3. Join algorithms

| Algorithm | How it works | Best when | RIDWIP example |
|---|---|---|---|
| **Hash join** | Build a hash table on the smaller input (the dimensions), then probe it with each row of the larger input | Equi-joins of a large fact to small dimensions: the normal star join | Q1, Q2, Q4 |
| **Nested loop** | For each outer row, look up the inner side, ideally through an index | Very few outer rows, an indexed inner side | Q5 (one post -> bitmap probe), Q5's `dim_time` lookups |
| **Merge join** | Both inputs sorted on the join key (by index or by a sort), then merged in one pass | Both sides already ordered and large; avoids memory-heavy hashes | Shown below by disabling the alternatives |

**Hash join** (Q1, medium, six months of movements joined to three dimensions):
```
HashAggregate  (actual time=42.845..42.910 rows=144 loops=1)
  ->  Hash Join  (actual rows=15690)   Hash Cond: (f.movement_profile_sk = m.movement_profile_sk)
        ->  Hash Join  (actual rows=15690)   Hash Cond: (f.border_post_sk = p.border_post_sk)
              ->  Hash Join  (actual rows=15690)   Hash Cond: (f.date_key = d.date_key)
                    ->  Append  (actual rows=15690)
                          ->  Seq Scan on fact_border_movement_202606 f_1 ... 202611 f_6     (6 partitions)
                    ->  Hash  Buckets: 8192  Memory Usage: 293kB  ->  Seq Scan on dim_date d (rows=5845)
              ->  Hash  ->  Seq Scan on dim_border_post p (rows=12)
        ->  Hash  ->  Seq Scan on dim_movement_profile m (rows=9)
Execution Time: 43.480 ms
```
**Nested loop** (dev; one service, one day):
```
Nested Loop (actual time=0.071..0.071 rows=0 loops=1)
  ->  Seq Scan on dim_service s (rows=1)  Filter: service_code = 'VISA'
  ->  Index Only Scan using fact_app_submitted_ix on fact_application f  Index Cond: (submitted_date_key = 20260814)
Execution Time: 0.129 ms
```
**Merge join** (dev; `SET LOCAL enable_hashjoin = off; SET LOCAL enable_nestloop = off`, for demonstration only):
```
HashAggregate (actual time=5.857..5.859 rows=4 loops=1)
  ->  Merge Join (actual time=4.719..5.788 rows=259 loops=1)
        Merge Cond: (f.submitted_date_key = d.date_key)
        ->  Index Only Scan using fact_app_submitted_ix on fact_application f (rows=259)
        ->  Index Scan using dim_date_pkey on dim_date d (rows=4349)
Execution Time: 5.979 ms
```
Both inputs arrive already sorted through their indexes, so no Sort node is needed. The planner normally prefers the hash join here because `dim_date` is small.

### B4. Aggregation
- **HashAggregate** builds a hash table of groups (Q1: 144 groups, 225 kB). It is chosen when the groups fit in `work_mem` (32 MB in the prototype).
- **GroupAggregate** needs input sorted by the group key. Q4 uses it because `percentile_cont ... WITHIN GROUP` is an ordered-set aggregate:
```
GroupAggregate  (actual time=39.533..56.313 rows=232 loops=1)
  Group Key: s.service_code, d.month_start
  ->  Sort  (actual rows=21022)  Sort Method: quicksort  Memory: 1586kB
        ->  Hash Join ... ->  Seq Scan on fact_application f  Filter: (is_decided AND <RLS>)  Rows Removed by Filter: 133
```
- **Partial / Finalize aggregate** is the parallel form (B8).

### B5. Partition pruning
`gold.fact_border_movement` is range-partitioned by month (47 partitions at medium scale).
- Q1 filters `movement_date >= '2026-06-01' AND < '2026-12-01'`: the `Append` lists **only 6 partitions**, and the other 41 are never opened.
- Q5 (`movement_date = '2026-08-14'`) touches **1 partition**.
- Q2 (no date filter) must scan all 47.

Pruning happens at plan time for literals and at execution time for parameters. It only works when the predicate is on the **partition key** (`movement_date`), not on `date_key`. So date filters on the fact (as in the benchmark queries) should be written on `movement_date`; `date_key` is for joining to `dim_date`.

Partitioning has a planning cost: Q2's planning time was 10 ms against 0.5 ms for Q5. The first query of a new session against a cold catalogue cache took 372 ms to plan on the dev warehouse.

### B6. Materialised views
The marts are `MATERIALIZED VIEW`s refreshed by `ops.refresh_marts()` after each successful run and quality gate. They are wrapped in plain views that add the scope filter. A materialised view stores the result, so the cost moves from query time to load time.
- **Measured caution (medium scale):** answering "movements by nationality group and year" from the day-grain mart (Q3: 53,620 mart rows, 48.9 ms) was only **1.6× faster** than the star join on the fact (Q2: 99,027 rows, 78.0 ms, same run). The day × post × direction × mode × group grain is too fine for a yearly question, so the mart is only 1.8× smaller than the fact.
- **Fix (recommended):** add a monthly roll-up mart for year-level questions, and keep the day grain for the hourly and daily drill-down.

### B7. Query caching
There are three cache layers:
1. **PostgreSQL shared buffers and the OS page cache.** `Buffers: shared hit=289` in Q1 means every page came from memory, with no disk reads. The dev example shows `read=8` on a cold first run.
2. **Plan caching** for prepared statements. psycopg prepares a statement after it has been executed 5 times on the same connection, and the pool keeps connections warm.
3. **Application or HTTP result caching:** **not implemented**. The marts already return in single-digit milliseconds, and caching per-user results would have to respect the org scope. A short-TTL cache keyed by (metric, parameters, scope) would be the next step if the load tests needed it.

PostgreSQL has no result cache for whole queries; that is by design. `Memoize` nodes cache inner-side lookups within one query.

### B8. Parallel query
The planner can split scans and aggregates across workers (`Gather`, `Partial HashAggregate`, `Parallel Seq Scan`). Dev example with the cost thresholds lowered so that parallelism is forced:
```
Finalize HashAggregate (actual time=101.143..107.407 rows=28 loops=1)
  ->  Gather (actual time=3.541..107.375 rows=28 loops=1)
        Workers Planned: 4   Workers Launched: 4
        ->  Partial HashAggregate (rows=6 loops=5)
              ->  Parallel Append  ->  Parallel Seq Scan on fact_border_movement_202609 ...   (47 partitions)
Execution Time: 107.752 ms        (the same query run serially: 3.9 ms)
```
**Lesson:** starting workers costs milliseconds, so parallelism only pays off on large scans. The planner's default thresholds (`parallel_setup_cost`, `min_parallel_table_scan_size`) normally prevent this mistake.

**The benchmark queries all ran serially (`parallel: false` in the benchmark JSON), and the reason was not the thresholds.** The row-level security policies on the facts call `gold.org_scope_allows(text)` and `gold.allowed_org_sks()`. Both were created PARALLEL UNSAFE, and a single unsafe function anywhere in a query forbids a parallel plan. At 10M fact rows, declaring them `PARALLEL SAFE` (they only read the `ridwip.org_scope` setting, which is copied to workers) gave:

| Query | Scope | UNSAFE | SAFE |
|---|---|---:|---:|
| Q1 star join, 6 months | ALL | 2,097 ms | 775 ms |
| Q2 full history | ALL | 11,439 ms | 3,580 ms |
| Q1 | RBG,RBP | 957 ms | 412 ms |
| Q2 | RBG,RBP | 6,447 ms | 2,150 ms |

Result digests were identical, so the policies filter exactly the same rows. The functions are now declared `PARALLEL SAFE` in `database/marts/070_marts.sql`. Evidence: `tests/performance/results/rls_parallel_experiment.txt`. **Lesson:** a security predicate is part of every plan. Check its volatility and parallel-safety markings as carefully as its logic.

**Functions block parallelism unless declared safe.** The ETL helpers `silver.country()`, `silver.tok()` and the others were created PARALLEL UNSAFE (the default). On the 1M-row Bronze table, an aggregate over them took **84.3 s serially and 28.3 s** once they were declared `PARALLEL SAFE` with 2 workers. They are safe to declare: they only read `ref.code_map` and the session's pepper setting, which PostgreSQL copies to workers. They are now declared `PARALLEL SAFE` in `database/warehouse/040_silver.sql`. The Silver load itself still runs serially, because it applies the functions above a `DISTINCT ON` and reads a temporary table, which workers cannot access. A set-based rewrite is the recommended next optimisation (performance results §5).

### B9. Columnar storage
PostgreSQL's heap stores rows. An aggregate over two columns of a wide fact still reads whole rows. Columnar engines (ClickHouse, DuckDB, Citus columnar, the column stores of cloud data warehouses) read only the needed columns and compress them well, typically 5–20× less I/O for analytical scans.

**RIDWIP does not use columnar storage.** The facts are narrow (mostly 2–8-byte keys), the marts are pre-aggregated, and the measured latencies meet the SLOs at the tested scales. A columnar replica of Gold is listed as the scale-out option in `docs/architecture/03-technology-stack.md`. BRIN indexes on `movement_date` give a little of the "skip what you don't need" benefit for append-ordered data.

---

## Part C: Optimising slow queries: method and two real cases

**Method:**
1. Get the real plan: `EXPLAIN (ANALYZE, BUFFERS)` (the query explorer's *Analyze* button).
2. Find the node where time jumps, and compare `rows=` estimated with `actual rows=`.
3. Check statistics are current (`ANALYZE`; the pipeline runs `analyze_stats` after every load).
4. Check that the predicate can use an index or partition pruning: it must be on the partition key and must not wrap the column in a function.
5. Check for per-row work: correlated SubPlans, row-by-row functions, FK triggers.
6. Reduce the work: pre-aggregate (a mart or roll-up), add a selective index, rewrite as a set-based join.
7. Re-measure, and keep the before/after numbers.

### C1. A quadratic data-quality rule (found by the large-scale test, now fixed)
DQ10 checked that each payment references a known application:
```sql
SELECT count(*), count(*) FILTER (WHERE NOT EXISTS (
         SELECT 1 FROM gold.fact_application f WHERE f.application_nk = p.application_ref))
FROM silver.payment p WHERE p.application_ref IS NOT NULL;
```
At 1M scale (185,619 payments, 211,562 applications), `EXPLAIN ANALYZE` on a 2,000-payment sample shows:
```
Aggregate  (actual time=11628.186..11628.189 rows=1 loops=1)
  SubPlan 1
    ->  Index Only Scan using fact_application_nk_uq on fact_application f  (actual time=5.796..5.796 rows=1 loops=2000)
          Index Cond: (application_nk = (payment.application_ref)::text)
          Buffers: shared hit=1290819
Execution Time: 11628.561 ms
```
Diagnosis:
- Because `NOT EXISTS` sits inside an aggregate `FILTER`, PostgreSQL cannot turn it into an anti-join. It runs a **correlated SubPlan once per payment** (`loops=2000`).
- The only index that contains `application_nk` is `(source_system, application_nk)`. Without a condition on the leading column, each probe walks a large part of the index: **5.8 ms per payment, about 645 buffer hits each**.
- Extrapolated to all payments: **≈ 18 minutes**, growing with payments × applications (O(n²)).

Rewrite as a set-based **hash anti-join**:
```sql
SELECT count(*), count(*) FILTER (WHERE f.application_nk IS NULL)
FROM silver.payment p
LEFT JOIN (SELECT DISTINCT application_nk FROM gold.fact_application) f ON f.application_nk = p.application_ref
WHERE p.application_ref IS NOT NULL;
```
```
Finalize Aggregate  (actual time=591.789..607.428 rows=1 loops=1)
  ->  Gather  Workers Launched: 1
        ->  Partial Aggregate
              ->  Hash Left Join  Hash Cond: (p.application_ref = fact_application.application_nk)
                    ->  Parallel Seq Scan on payment p (rows=92810 loops=2)
                    ->  Hash  Buckets: 262144  Memory Usage: 10793kB
                          ->  HashAggregate (rows=211562)  ->  Index Only Scan using fact_application_nk_uq ...
Execution Time: 615.889 ms
```
- **All 185,619 rows in 0.62 s instead of ≈ 18 min**, roughly 1,750× faster.
- Results are identical on the test and dev warehouses (225 / 1 and 226 / 2 checked / failed).
- The fix is in `database/warehouse/085_governance_seed_dq_rules.sql`, and the measurements are saved in `tests/performance/results/dq10_before_after.txt`.
- An alternative would be an index on `application_nk` alone, which makes each probe cheap (O(n log n)). The rewrite was chosen because it needs no extra index to maintain.

### C2. Foreign-key checks on bulk fact loads (measured; recommended, not yet applied)
At 1M scale the `gold_facts` task took 476 s, but its SELECT alone takes 12.7 s. The cost is in the insert. `gold.fact_border_movement` has **9 foreign keys**, and PostgreSQL checks each with a per-row trigger query. Reloading one quarter (79,184 rows) inside a rolled-back transaction:

| Variant | Insert | FK validation | Total |
|---|---|---|---|
| With 9 FK triggers | 20.1 s | (per row) | **20.1 s** |
| FKs dropped, then re-added (one set-based validation of the whole table) | 5.9 s | 8.7 s | **14.6 s** |

(Source: `tests/performance/results/fact_fk_experiment.txt`.) Extrapolated to a full 1M load, this saves roughly 150–170 s. The validation is a fixed cost per load, so the saving grows with batch size.

This is the standard warehouse bulk-load pattern: drop or disable the constraints, load, then re-validate. It is **not applied** in the prototype, because it needs the load to run with table-owner rights and briefly weakens integrity. The `coalesce(..., -1)` Unknown-member logic already guarantees valid keys, and the re-validation would catch any defect. It is recommended for full refreshes in the production design.
