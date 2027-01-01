"""RIDWIP performance and load benchmark.

Runs against DEDICATED databases (``ridwip_source_perf`` / ``ridwip_dw_perf``), never the
development or test databases. For each requested scale it measures:

1. synthetic data generation;
2. full pipeline (per task), a no-change incremental run, and a realistic daily increment;
3. analytical query latency (median of N runs) through the same restricted role the
   query explorer uses (``ridwip_query_ro`` with row-level security active), with
   EXPLAIN (ANALYZE, BUFFERS) plans saved for inspection;
4. optionally, API load: concurrent HTTP clients against a real uvicorn process;
5. optionally, a QUERY-ONLY stress test that bulk-inserts extra synthetic rows directly
   into the border fact (bypassing ETL) to reach a target row count (e.g. 10 million).

Usage:
    python tests/performance/benchmark.py --scales medium large --api-load --stress-rows 10000000

Results are written to tests/performance/results/<timestamp>.json and the plans to
tests/performance/results/plans/. Numbers depend on hardware; the JSON records the
host, PostgreSQL version and settings so runs are comparable.
"""
from __future__ import annotations

import argparse
import json
import os
import platform
import statistics
import subprocess
import sys
import threading
import time
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
os.environ["RIDWIP_SOURCE_DB"] = "ridwip_source_perf"
os.environ["RIDWIP_DW_DB"] = "ridwip_dw_perf"
os.environ.setdefault("RIDWIP_LANDING_DIR", str(ROOT / "synthetic-data" / "output" / "landing_perf"))
for p in (ROOT, ROOT / "backend"):
    sys.path.insert(0, str(p))

import psycopg  # noqa: E402
from psycopg.rows import dict_row  # noqa: E402

from common.config import get_settings  # noqa: E402
from database.migrate import migrate  # noqa: E402
from orchestration.runner import run_pipeline  # noqa: E402

OUT = ROOT / "tests" / "performance" / "results"

QUERIES = {
    "Q1_star_join_6_months": """
        SELECT d.month_start, p.post_name, m.direction, sum(f.movement_count) AS movements
        FROM gold.fact_border_movement f
        JOIN gold.dim_date d ON d.date_key = f.date_key
        JOIN gold.dim_border_post p ON p.border_post_sk = f.border_post_sk
        JOIN gold.dim_movement_profile m ON m.movement_profile_sk = f.movement_profile_sk
        WHERE f.movement_date >= DATE '2026-06-01' AND f.movement_date < DATE '2026-12-01'
        GROUP BY 1, 2, 3""",
    "Q2_full_history_by_nationality_group": """
        SELECT c.nationality_group, d.year_num, sum(f.movement_count) AS movements
        FROM gold.fact_border_movement f
        JOIN gold.dim_country c ON c.country_sk = f.nationality_sk
        JOIN gold.dim_date d ON d.date_key = f.date_key
        GROUP BY 1, 2""",
    "Q3_same_question_from_mart": """
        SELECT nationality_group, extract(year FROM month_start) AS year_num, sum(movements) AS movements
        FROM mart_border.movement_daily GROUP BY 1, 2""",
    "Q4_processing_time_percentiles": """
        SELECT s.service_code, d.month_start,
               percentile_cont(0.5) WITHIN GROUP (ORDER BY f.processing_days) AS p50,
               percentile_cont(0.9) WITHIN GROUP (ORDER BY f.processing_days) AS p90
        FROM gold.fact_application f
        JOIN gold.dim_service s ON s.service_sk = f.service_sk
        JOIN gold.dim_date d ON d.date_key = f.decision_date_key
        WHERE f.is_decided
        GROUP BY 1, 2""",
    "Q5_one_post_one_day_drill": """
        SELECT t.hour_of_day, count(*) AS movements
        FROM gold.fact_border_movement f
        JOIN gold.dim_border_post p ON p.border_post_sk = f.border_post_sk
        JOIN gold.dim_time t ON t.time_key = f.time_key
        WHERE p.post_code = 'RBG' AND f.movement_date = DATE '2026-08-14'
        GROUP BY 1""",
    "Q6_dashboard_kpi_mart": """
        SELECT service_code, sum(received) AS received, sum(approved) AS approved,
               round(100.0 * sum(approved) / nullif(sum(decided), 0), 1) AS approval_rate
        FROM mart_ops.application_monthly WHERE month_start >= DATE '2025-12-01' GROUP BY 1""",
}


def settings_snapshot(c) -> dict:
    names = ["server_version", "shared_buffers", "work_mem", "maintenance_work_mem", "effective_cache_size",
             "max_parallel_workers_per_gather", "random_page_cost", "jit"]
    return {n: c.execute(f"SHOW {n}").fetchone()[0] for n in names}


def counts(c) -> dict:
    c.execute("SELECT set_config('ridwip.org_scope', 'ALL', false)")
    q = {"bronze_border": "bronze.border_crossing", "silver_border": "silver.border_crossing",
         "fact_border_movement": "gold.fact_border_movement", "fact_application": "gold.fact_application",
         "dim_person": "gold.dim_person", "fact_flight_movement": "gold.fact_flight_movement",
         "fact_revenue": "gold.fact_revenue"}
    return {k: c.execute(f"SELECT count(*) AS n FROM {t}").fetchone()["n"] for k, t in q.items()}


def db_size(c) -> str:
    return c.execute("SELECT pg_size_pretty(pg_database_size(current_database())) AS s").fetchone()["s"]


def bench_queries(s, label: str, repeats: int, scope: str = "ALL") -> dict:
    plans = OUT / "plans"
    plans.mkdir(parents=True, exist_ok=True)
    out = {}
    with psycopg.connect(s.api_dsn(), row_factory=dict_row, autocommit=True) as c:
        c.execute("SET ROLE ridwip_query_ro")
        c.execute("SELECT set_config('ridwip.org_scope', %s, false)", (scope,))
        c.execute("SET statement_timeout = '600s'")
        for name, q in QUERIES.items():
            c.execute(q).fetchall()                         # warm-up (cache + plan)
            times = []
            for _ in range(repeats):
                t0 = time.perf_counter()
                rows = c.execute(q).fetchall()
                times.append((time.perf_counter() - t0) * 1000)
            plan = c.execute("EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) " + q).fetchall()
            text = "\n".join(r["QUERY PLAN"] for r in plan)
            (plans / f"{label}_{name}.txt").write_text(text, encoding="utf-8")
            out[name] = {"median_ms": round(statistics.median(times), 2), "min_ms": round(min(times), 2),
                         "max_ms": round(max(times), 2), "rows": len(rows),
                         "partitions_scanned": text.count("Scan on fact_border_movement_"),
                         "parallel": "Parallel" in text}
            print(f"  {name:40s} median {out[name]['median_ms']:>10.2f} ms  rows={len(rows)}")
    return out


def api_load(s, users: int, seconds: int) -> dict:
    """Concurrent clients against a real uvicorn process (single worker)."""
    import httpx
    from app.security.crypto import totp
    from app.seed_users import DEMO_PASSWORD, demo_secret, seed
    seed()
    env = {**os.environ, "PYTHONPATH": f"{ROOT}{os.pathsep}{ROOT / 'backend'}"}
    proc = subprocess.Popen([sys.executable, "-m", "uvicorn", "app.main:app", "--port", "8765", "--log-level", "warning",
                             "--workers", "1"], cwd=ROOT / "backend", env=env)
    try:
        base = "http://127.0.0.1:8765"
        for _ in range(60):
            try:
                if httpx.get(base + "/api/health", timeout=1).status_code == 200:
                    break
            except httpx.HTTPError:
                time.sleep(0.5)
        tok = httpx.post(base + "/api/auth/login", json={"username": "analyst", "password": DEMO_PASSWORD,
                                                         "otp": totp(demo_secret("analyst"))}).json()["access_token"]
        h = {"Authorization": f"Bearer {tok}"}
        paths = ["/api/analytics/kpis", "/api/analytics/border/posts", "/api/analytics/metric/movements?by=direction",
                 "/api/analytics/processing-times", "/api/analytics/border/hourly?post_code=KGL"]
        lat: list[float] = []
        errors = 0
        lock = threading.Lock()
        stop = time.time() + seconds

        def worker(i: int):
            nonlocal errors
            with httpx.Client(base_url=base, headers=h, timeout=30) as cl:
                k = i
                while time.time() < stop:
                    t0 = time.perf_counter()
                    r = cl.get(paths[k % len(paths)])
                    dt = (time.perf_counter() - t0) * 1000
                    with lock:
                        lat.append(dt)
                        errors += r.status_code != 200
                    k += 1

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(users)]
        t0 = time.time()
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        elapsed = time.time() - t0
        lat.sort()
        res = {"virtual_users": users, "seconds": round(elapsed, 1), "requests": len(lat), "errors": errors,
               "throughput_rps": round(len(lat) / elapsed, 1), "p50_ms": round(lat[len(lat) // 2], 1),
               "p95_ms": round(lat[int(len(lat) * 0.95)], 1), "p99_ms": round(lat[int(len(lat) * 0.99)], 1)}
        print(f"  API load: {res}")
        return res
    finally:
        proc.terminate()
        proc.wait(10)


def stress(s, target_rows: int) -> dict:
    """QUERY-ONLY stress: add synthetic fact rows directly (not via ETL) up to target_rows."""
    with psycopg.connect(s.super_dsn(s.dw_db), row_factory=dict_row, autocommit=True) as c:
        c.execute("SELECT set_config('ridwip.org_scope', 'ALL', false)")
        have = c.execute("SELECT count(*) AS n FROM gold.fact_border_movement").fetchone()["n"]
        need = max(0, target_rows - have)
        t0 = time.time()
        c.execute("SET maintenance_work_mem = '512MB'")
        batch = 2_000_000
        done = 0
        while done < need:
            n = min(batch, need - done)
            # Copy the distribution of the ETL-loaded rows: each new row clones an existing one
            # (same date, post, nationality, profile) with a new event id and shifted minute.
            c.execute("""
                WITH src AS (SELECT row_number() OVER () AS rn, f.* FROM gold.fact_border_movement f WHERE etl_run_id <> -1),
                     cnt AS (SELECT count(*) AS n FROM src)
                INSERT INTO gold.fact_border_movement (event_id, movement_date, date_key, time_key, border_post_sk,
                    organisation_sk, person_sk, nationality_sk, document_type_sk, movement_profile_sk, age_band_sk,
                    movement_count, is_late_arrival, etl_run_id)
                SELECT gen_random_uuid(), s.movement_date, s.date_key, ((s.time_key + g * 37) %% 1440)::smallint,
                       s.border_post_sk, s.organisation_sk, s.person_sk, s.nationality_sk, s.document_type_sk,
                       s.movement_profile_sk, s.age_band_sk, 1, false, -1
                FROM generate_series(1, %s) g CROSS JOIN cnt
                JOIN src s ON s.rn = 1 + (g %% cnt.n)""", (n,))
            done += n
            print(f"  stress: inserted {done:,}/{need:,}")
        insert_s = time.time() - t0
        t1 = time.time()
        c.execute("SELECT ops.refresh_marts()")
        refresh_s = time.time() - t1
        c.execute("ANALYZE gold.fact_border_movement")
        total = c.execute("SELECT count(*) AS n FROM gold.fact_border_movement").fetchone()["n"]
        return {"rows_added": need, "fact_rows": total, "insert_seconds": round(insert_s, 1),
                "mart_refresh_seconds": round(refresh_s, 1), "db_size": db_size(c)}


def run_scale(scale: str, repeats: int) -> dict:
    s = get_settings()
    spec = __import__("importlib.util").util.spec_from_file_location("ridwip_generate", ROOT / "synthetic-data" / "generate.py")
    gen = __import__("importlib.util").util.module_from_spec(spec)
    sys.modules["ridwip_generate"] = gen
    spec.loader.exec_module(gen)

    print(f"== scale {scale}")
    migrate(s, reset=True)
    t0 = time.time()
    g = gen.Generator(s, scale, 42).full()
    gen_s = time.time() - t0
    print(f"  generated in {gen_s:.1f}s: {g}")

    full = run_pipeline("full", settings=s, triggered_by="benchmark")
    assert full["status"] == "succeeded", full["error"]
    print(f"  full pipeline {full['seconds']}s")
    noop = run_pipeline("incremental", settings=s, triggered_by="benchmark")
    inc_stats = gen.increment(s, 42)
    inc = run_pipeline("incremental", settings=s, triggered_by="benchmark")
    print(f"  no-change incremental {noop['seconds']}s, daily increment {inc['seconds']}s")

    with psycopg.connect(s.super_dsn(s.dw_db), row_factory=dict_row, autocommit=True) as c:
        c.execute("SELECT set_config('ridwip.org_scope', 'ALL', false)")
        rec = c.execute("SELECT entity, status FROM ops.reconciliation WHERE run_id = %s", (full["run_id"],)).fetchall()
        rec_inc = c.execute("SELECT entity, status FROM ops.reconciliation WHERE run_id = %s", (inc["run_id"],)).fetchall()
        dq = c.execute("SELECT count(*) FILTER (WHERE passed) AS passed, count(*) AS total FROM ops.dq_result WHERE run_id = %s",
                       (full["run_id"],)).fetchone()
        result = {"scale": scale, "generate_seconds": round(gen_s, 1), "generated": g,
                  "full_pipeline_seconds": full["seconds"],
                  "full_pipeline_tasks": sorted(full["tasks"], key=lambda t: -t["seconds"])[:8],
                  "noop_incremental_seconds": noop["seconds"], "daily_increment_seconds": inc["seconds"],
                  "increment": inc_stats, "reconciliation_all_match": all(r["status"] == "match" for r in rec),
                  "increment_reconciliation_all_match": bool(rec_inc) and all(r["status"] == "match" for r in rec_inc),
                  "noop_idle": noop.get("idle"),
                  "dq": dq, "counts": counts(c), "db_size": db_size(c)}
    print("  queries (scope ALL):")
    result["queries"] = bench_queries(s, scale, repeats)
    print("  queries (scope RBG,RBP):")
    result["queries_scoped"] = bench_queries(s, scale + "_scoped", repeats, scope="RBG,RBP")
    return result


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--scales", nargs="+", default=["medium"])
    ap.add_argument("--repeats", type=int, default=5)
    ap.add_argument("--api-load", action="store_true")
    ap.add_argument("--users", type=int, default=20)
    ap.add_argument("--seconds", type=int, default=30)
    ap.add_argument("--stress-rows", type=int, default=0)
    args = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    s = get_settings()
    with psycopg.connect(s.super_dsn()) as c:
        env = settings_snapshot(c)
    report = {"started": datetime.now().isoformat(timespec="seconds"),
              "host": {"os": platform.platform(), "cpu_count": os.cpu_count(), "python": platform.python_version()},
              "postgres": env, "scales": []}
    for sc in args.scales:
        report["scales"].append(run_scale(sc, args.repeats))
    if args.api_load:
        report["api_load"] = api_load(s, args.users, args.seconds)
    if args.stress_rows:
        print(f"== stress to {args.stress_rows:,} fact rows")
        report["stress"] = stress(s, args.stress_rows)
        report["stress"]["queries"] = bench_queries(s, "stress", max(3, args.repeats // 2))
    path = OUT / f"benchmark_{datetime.now():%Y%m%d_%H%M%S}.json"
    path.write_text(json.dumps(report, indent=2, default=str), encoding="utf-8")
    print(f"written {path}")


if __name__ == "__main__":
    main()
