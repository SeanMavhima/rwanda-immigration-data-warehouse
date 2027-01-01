"""RIDWIP pipeline orchestrator (lightweight, dependency-ordered DAG).

The same task functions are wrapped by the Airflow DAG in
``orchestration/airflow/dags/ridwip_daily.py`` for production scheduling. This runner
is the reference implementation used by development, CI and the automated tests.

Guarantees
* every task runs in its own transaction (atomic). A failure rolls the task back completely
* transient errors (connection or serialisation problems) are retried with exponential backoff
* every attempt is logged to ops.etl_task_run on a separate autocommit connection
* idempotent: re-running a mode produces the same warehouse state
* DQ gate: error-severity rule failures stop publication (mart refresh)

Usage::

    python -m orchestration.runner --mode incremental
    python -m orchestration.runner --mode full
"""
from __future__ import annotations

import argparse
import json
import logging
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

import psycopg

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from common.config import REPO_ROOT, Settings, get_settings  # noqa: E402
from ingestion.batch import extract_sources as ex  # noqa: E402
from ingestion.validation import dq_engine, reconcile  # noqa: E402

log = logging.getLogger("ridwip.pipeline")
SQL_DIR = REPO_ROOT / "transformation" / "sql"
TRANSIENT = (psycopg.OperationalError, psycopg.errors.SerializationFailure, psycopg.errors.DeadlockDetected)


class QualityGateError(RuntimeError):
    pass


# In incremental mode these tasks only transform rows that are already in Bronze. When no
# Bronze table holds rows beyond its Silver watermark there is nothing to transform, so they
# are skipped (measured at 1M scale: a no-change run took 155 s, mostly a full re-run of entity
# resolution, the mart refresh and ANALYZE). The check compares against the Silver watermarks,
# not against "rows extracted in this run", so a previous run that failed after loading
# Bronze is still processed. Full mode never skips. DQ checks, reconciliation and the
# catalogue sync always run.
SKIP_WHEN_IDLE = {"silver_standardise", "silver_border_dedup", "silver_entity_resolution", "gold_dimensions",
                  "gold_facts", "silver_network_sources", "gold_network_facts", "gold_snapshots",
                  "refresh_marts", "analyze_stats"}


def pending_bronze_entities(conn: psycopg.Connection) -> list[str]:
    """Bronze entities with versions not yet loaded into Silver (bronze_id beyond the watermark)."""
    tables = [r[0] for r in conn.execute(
        "SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace "
        "WHERE n.nspname = 'bronze' AND c.relkind = 'r' ORDER BY 1").fetchall()]
    pending = []
    for t in tables:
        newest = conn.execute(f'SELECT max(bronze_id) FROM bronze."{t}"').fetchone()[0]
        if newest is not None and newest > conn.execute("SELECT ops.get_wm(%s)", (f"silver:{t}",)).fetchone()[0]:
            pending.append(t)
    return pending


@dataclass
class Task:
    name: str
    fn: Callable[["Context"], tuple[int | None, int | None]]
    depends_on: list[str] = field(default_factory=list)
    retries: int = 2


@dataclass
class Context:
    settings: Settings
    conn: psycopg.Connection
    run_id: int
    mode: str
    dq_gate: bool
    results: dict = field(default_factory=dict)


# ----------------------------------------------------------------------------- tasks
def run_sql_file(rel: str) -> Callable[[Context], tuple[None, None]]:
    def _fn(ctx: Context):
        ctx.conn.execute((SQL_DIR / rel).read_text(encoding="utf-8"))
        return None, None
    _fn.__name__ = rel
    return _fn


def prepare_full_refresh(ctx: Context):
    if ctx.mode != "full":
        return 0, 0
    c = ctx.conn
    c.execute("""TRUNCATE silver.visa_applicant, silver.visa_application, silver.passport_citizen,
                 silver.passport_application, silver.permit_resident, silver.permit_application,
                 silver.border_crossing, silver.citizenship_case, silver.payment, silver.api_flight,
                 silver.quarantine, silver.identity_token, silver.person_xref, silver.person, silver.person_merge_log,
                 silver.consular_request, silver.document_dispatch, silver.service_ticket""")
    c.execute("""TRUNCATE gold.fact_application, gold.fact_border_movement, gold.fact_revenue,
                 gold.fact_flight_movement, gold.bridge_person_nationality, gold.dim_person,
                 gold.fact_consular_service, gold.fact_document_dispatch, gold.fact_office_visit,
                 gold.fact_application_backlog_monthly, gold.fact_permit_stock_monthly, gold.fact_service_coverage,
                 gold.bridge_mission_country""")
    c.execute("""INSERT INTO gold.dim_person (person_sk, person_pid, nationality_country_sk, is_rwandan, source_system_count,
                 valid_from, valid_to, is_current, attr_hash, etl_run_id)
                 VALUES (-1, 'UNKNOWN', -1, false, 0, '1900-01-01', '9999-12-31', true, repeat('0',32), 0)""")
    c.execute("DELETE FROM ops.watermark WHERE source_entity LIKE 'silver:%' OR source_entity LIKE 'extract:%'")
    return 0, 0


def make_extract(entity: str):
    def _fn(ctx: Context):
        return ex.extract_relational(ctx.conn, ctx.settings, ctx.run_id, entity, ctx.mode)
    return _fn


def ingest_payments(ctx: Context):
    return ex.ingest_payment_files(ctx.conn, ctx.settings, ctx.run_id, ctx.mode)


def consume_api(ctx: Context):
    return ex.consume_api_events(ctx.conn, ctx.settings, ctx.run_id, ctx.mode)


def dq_checks(ctx: Context):
    outcomes = dq_engine.run_rules(ctx.conn, ctx.run_id)
    ctx.results["dq"] = [o.__dict__ for o in outcomes]
    failures = dq_engine.gate_failures(outcomes)
    if failures and ctx.dq_gate:
        # Commit the results first so the failure evidence survives the gate.
        ctx.conn.commit()
        raise QualityGateError("DQ gate failed: " + ", ".join(f"{f.rule_code} ({f.pass_pct}%)" for f in failures))
    return len(outcomes), sum(o.passed for o in outcomes)


def reconcile_task(ctx: Context):
    res = reconcile.reconcile(ctx.conn, ctx.settings.source_dsn(), ctx.run_id)
    ctx.results["reconciliation"] = res
    return len(res), sum(r["status"] == "match" for r in res)


def refresh_marts(ctx: Context):
    n = ctx.conn.execute("SELECT ops.refresh_marts()").fetchone()[0]
    return n, n


def analyze_stats(ctx: Context):
    n = ctx.conn.execute("SELECT ops.analyze_warehouse()").fetchone()[0]
    return n, n


def catalogue_sync(ctx: Context):
    n = ctx.conn.execute("SELECT gov.sync_catalogue()").fetchone()[0]
    return n, n


def build_dag() -> list[Task]:
    extract = [Task(f"extract_{s.entity}", make_extract(s.entity), ["prepare_full_refresh"]) for s in ex.RELATIONAL_SOURCES]
    names = [t.name for t in extract]
    return [
        Task("prepare_full_refresh", prepare_full_refresh, retries=0),
        *extract,
        Task("ingest_payment_files", ingest_payments, ["prepare_full_refresh"]),
        Task("consume_api_events", consume_api, ["prepare_full_refresh"]),
        Task("silver_standardise", run_sql_file("silver/010_standardise.sql"), names + ["ingest_payment_files", "consume_api_events"]),
        Task("silver_border_dedup", run_sql_file("silver/020_border_dedup.sql"), ["extract_border_crossing"]),
        Task("silver_entity_resolution", run_sql_file("silver/030_entity_resolution.sql"), ["silver_standardise", "silver_border_dedup"]),
        Task("gold_dimensions", run_sql_file("gold/010_dimensions.sql"), ["silver_entity_resolution"]),
        Task("gold_facts", run_sql_file("gold/020_facts.sql"), ["gold_dimensions"]),
        # Service network: consular cases at missions, dispatch pouches, office queue tickets
        Task("silver_network_sources", run_sql_file("silver/040_network_sources.sql"),
             ["extract_consular_request", "extract_document_dispatch", "extract_service_ticket"]),
        Task("gold_network_facts", run_sql_file("gold/030_network_facts.sql"), ["gold_dimensions", "silver_network_sources"]),
        # Periodic / coverage snapshots are derived from the transaction and accumulating facts
        Task("gold_snapshots", run_sql_file("gold/040_snapshots.sql"), ["gold_facts", "gold_network_facts"]),
        Task("dq_checks", dq_checks, ["gold_snapshots"], retries=0),
        Task("reconcile", reconcile_task, ["gold_snapshots"]),
        Task("refresh_marts", refresh_marts, ["dq_checks", "reconcile"]),
        Task("analyze_stats", analyze_stats, ["refresh_marts"]),
        Task("catalogue_sync", catalogue_sync, ["analyze_stats"]),
    ]


def topo_order(tasks: list[Task]) -> list[Task]:
    by_name = {t.name: t for t in tasks}
    done, order = set(), []

    def visit(t: Task, stack: tuple = ()):
        if t.name in done:
            return
        if t.name in stack:
            raise ValueError(f"cycle at {t.name}")
        for d in t.depends_on:
            visit(by_name[d], stack + (t.name,))
        done.add(t.name)
        order.append(t)

    for t in tasks:
        visit(t)
    return order


# ----------------------------------------------------------------------------- runner
def _session(conn: psycopg.Connection, settings: Settings, run_id: int) -> None:
    conn.execute("SET TimeZone = 'UTC'")
    conn.execute("SELECT set_config('ridwip.run_id', %s, false), set_config('ridwip.pepper', %s, false)",
                 (str(run_id), settings.pepper))
    conn.commit()


def run_pipeline(mode: str = "incremental", settings: Settings | None = None, dq_gate: bool = True,
                 triggered_by: str = "cli", only: list[str] | None = None) -> dict:
    settings = settings or get_settings()
    t_start = time.time()
    with psycopg.connect(settings.etl_dsn(), autocommit=True) as logconn, psycopg.connect(settings.etl_dsn()) as conn:
        run_id = logconn.execute(
            "INSERT INTO ops.etl_run (pipeline, mode, triggered_by, params) VALUES ('ridwip_daily', %s, %s, %s) RETURNING run_id",
            (mode, triggered_by, json.dumps({"dq_gate": dq_gate}))).fetchone()[0]
        logconn.execute("SELECT audit.log_event(%s, 'ridwip_etl', 'pipeline.start', %s, 'success', %s)",
                        (triggered_by, f"run:{run_id}", json.dumps({"mode": mode})))
        _session(conn, settings, run_id)
        ctx = Context(settings, conn, run_id, mode, dq_gate)
        status, error, failed_task = "succeeded", None, None
        task_stats = []
        idle: bool | None = None
        for task in topo_order(build_dag()):
            if only and task.name not in only:
                continue
            if mode == "incremental" and task.name in SKIP_WHEN_IDLE and not failed_task:
                if idle is None:                       # decided once, after every extract task has run
                    idle = not pending_bronze_entities(conn)
                    conn.commit()
                    ctx.results["idle"] = idle
                if idle:
                    logconn.execute("INSERT INTO ops.etl_task_run (run_id, task_name, status, finished_at, message) "
                                    "VALUES (%s, %s, 'skipped', now(), 'no new Bronze rows since the last Silver load')",
                                    (run_id, task.name))
                    continue
            if failed_task:
                logconn.execute("INSERT INTO ops.etl_task_run (run_id, task_name, status, finished_at, message) "
                                "VALUES (%s, %s, 'skipped', now(), %s)", (run_id, task.name, f"upstream failed: {failed_task}"))
                continue
            for attempt in range(1, task.retries + 2):
                tr_id = logconn.execute("INSERT INTO ops.etl_task_run (run_id, task_name, attempt, status) "
                                        "VALUES (%s, %s, %s, 'running') RETURNING task_run_id",
                                        (run_id, task.name, attempt)).fetchone()[0]
                t0 = time.time()
                try:
                    rows_in, rows_out = task.fn(ctx)
                    conn.commit()
                    logconn.execute("UPDATE ops.etl_task_run SET status='succeeded', finished_at=now(), rows_in=%s, rows_out=%s "
                                    "WHERE task_run_id=%s", (rows_in, rows_out, tr_id))
                    task_stats.append({"task": task.name, "seconds": round(time.time() - t0, 2),
                                       "rows_in": rows_in, "rows_out": rows_out})
                    log.info("task %-28s ok  %6.2fs in=%s out=%s", task.name, time.time() - t0, rows_in, rows_out)
                    break
                except Exception as exc:  # noqa: BLE001 - every failure is logged, then classified
                    conn.rollback()
                    msg = f"{type(exc).__name__}: {exc}".strip()[:2000]
                    logconn.execute("UPDATE ops.etl_task_run SET status='failed', finished_at=now(), message=%s "
                                    "WHERE task_run_id=%s", (msg, tr_id))
                    log.error("task %s attempt %s failed: %s", task.name, attempt, msg)
                    if isinstance(exc, TRANSIENT) and attempt <= task.retries:
                        if conn.closed or conn.broken:
                            conn = psycopg.connect(settings.etl_dsn())
                            ctx.conn = conn
                        _session(conn, settings, run_id)
                        time.sleep(2 ** attempt)
                        continue
                    status, error, failed_task = "failed", f"{task.name}: {msg}", task.name
                    break
        logconn.execute("UPDATE ops.etl_run SET status=%s, finished_at=now(), error_message=%s WHERE run_id=%s",
                        (status, error, run_id))
        logconn.execute("SELECT audit.log_event(%s, 'ridwip_etl', 'pipeline.finish', %s, %s, %s)",
                        (triggered_by, f"run:{run_id}", "success" if status == "succeeded" else "failure",
                         json.dumps({"mode": mode, "error": error})))
    return {"run_id": run_id, "mode": mode, "status": status, "error": error,
            "seconds": round(time.time() - t_start, 2), "tasks": task_stats, **ctx.results}


def main() -> None:
    logging.basicConfig(level=logging.INFO, format='{"ts":"%(asctime)s","level":"%(levelname)s","msg":"%(message)s"}')
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mode", choices=["incremental", "full"], default="incremental")
    ap.add_argument("--no-dq-gate", action="store_true")
    args = ap.parse_args()
    result = run_pipeline(args.mode, dq_gate=not args.no_dq_gate)
    print(json.dumps({k: result[k] for k in ("run_id", "mode", "status", "error", "seconds")}, indent=2))
    for r in result.get("reconciliation", []):
        print(f"  recon {r['entity']:<22} {r['status']:<9} src={r['source']} brz={r['bronze']} slv={r['silver']} q={r['quarantine_only']} gold={r['gold']}")
    for d in result.get("dq", []):
        print(f"  dq    {d['rule_code']:<30} {'PASS' if d['passed'] else 'FAIL'} {d['pass_pct']}% ({d['failed']}/{d['total']})")
    sys.exit(0 if result["status"] == "succeeded" else 1)


if __name__ == "__main__":
    main()
