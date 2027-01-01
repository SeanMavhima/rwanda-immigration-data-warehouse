"""Audit trail, chain verification and system health."""
from fastapi import APIRouter, Depends

from app.db import scoped_conn, service_conn
from app.security.auth import Principal, require

router = APIRouter(tags=["system"])


@router.get("/audit/events")
def audit_events(limit: int = 100, action: str | None = None, user: Principal = Depends(require("audit:view"))):
    with scoped_conn("ridwip_auditor", list(user.org_scope)) as c:
        return c.execute("""SELECT event_id, occurred_at, actor, actor_role, action, object_ref, outcome, detail,
                                   client_addr, left(row_hash, 16) AS hash_prefix
                            FROM audit.event WHERE (%s::text IS NULL OR action = %s)
                            ORDER BY event_id DESC LIMIT %s""", (action, action, min(limit, 500))).fetchall()


@router.get("/audit/verify")
def audit_verify(user: Principal = Depends(require("audit:view"))):
    with scoped_conn("ridwip_auditor", list(user.org_scope)) as c:
        return c.execute("SELECT * FROM audit.verify_chain()").fetchone()


@router.get("/system/health")
def system_health(user: Principal = Depends(require("system:health"))):
    with service_conn() as c:
        db = c.execute("""SELECT current_database() AS database, version() AS version,
                                 pg_size_pretty(pg_database_size(current_database())) AS size,
                                 pg_database_size(current_database()) AS size_bytes,
                                 (SELECT count(*) FROM pg_stat_activity WHERE datname = current_database()) AS connections,
                                 (SELECT round(100.0 * blks_hit / nullif(blks_hit + blks_read, 0), 2)
                                    FROM pg_stat_database WHERE datname = current_database()) AS cache_hit_pct,
                                 (SELECT setting FROM pg_settings WHERE name = 'max_connections') AS max_connections""").fetchone()
        schemas = c.execute("""SELECT n.nspname AS schema, count(*) AS relations,
                                      pg_size_pretty(sum(pg_total_relation_size(c.oid))) AS size,
                                      sum(pg_total_relation_size(c.oid)) AS size_bytes
                               FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                               WHERE c.relkind IN ('r','m','p') AND n.nspname IN
                                 ('staging','bronze','silver','ref','gold','mart_ops','mart_border','mart_revenue',
                                  'mart_strategic','ops','gov','audit','app','semantic')
                               GROUP BY 1 ORDER BY 4 DESC""").fetchall()
        partitions = c.execute("""SELECT count(*) AS n FROM pg_inherits i JOIN pg_class p ON p.oid = i.inhparent
                                  WHERE p.relname = 'fact_border_movement'""").fetchone()
        activity = c.execute("""SELECT state, count(*) AS n FROM pg_stat_activity
                                WHERE datname = current_database() GROUP BY 1""").fetchall()
    with scoped_conn("ridwip_auditor", list(user.org_scope)) as c:
        last_runs = c.execute("""SELECT run_id, mode, status, started_at, finished_at FROM ops.etl_run
                                 ORDER BY run_id DESC LIMIT 5""").fetchall()
    return {"database": db, "schemas": schemas, "fact_partitions": partitions["n"],
            "activity": activity, "recent_runs": last_runs}
