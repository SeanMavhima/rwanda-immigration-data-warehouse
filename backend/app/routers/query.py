"""Advanced query explorer (read-only, guarded, audited)."""
from __future__ import annotations

import time

import psycopg
from fastapi import APIRouter, Depends, HTTPException
from fastapi.encoders import jsonable_encoder
from pydantic import BaseModel, Field

from app.db import audit, scoped_conn, service_conn
from app.security.auth import Principal, require
from app.services.query_guard import QueryRejected, guard
from common.config import get_settings

router = APIRouter(prefix="/query", tags=["query-explorer"])


class QueryRequest(BaseModel):
    sql: str = Field(min_length=1, max_length=20_000)
    mode: str = Field("execute", pattern="^(execute|explain|analyze)$")


def _history(user: str, text: str, mode: str, status: str, ms: int | None, rows: int | None, msg: str | None):
    with service_conn() as c:
        c.execute("""INSERT INTO app.query_history (username, sql_text, mode, status, duration_ms, row_count, message)
                     VALUES (%s,%s,%s,%s,%s,%s,%s)""", (user, text, mode, status, ms, rows, (msg or "")[:1000]))


@router.post("/execute")
def execute(body: QueryRequest, user: Principal = Depends(require("query:execute"))):
    s = get_settings()
    try:
        g = guard(body.sql)
    except QueryRejected as e:
        _history(user.username, body.sql, body.mode, "blocked", None, None, str(e))
        audit(user.username, ",".join(user.roles), "query.blocked", "query_explorer", "failure", {"reason": str(e)})
        raise HTTPException(400, f"Query rejected: {e}")

    if body.mode == "execute":
        text = f"SELECT * FROM (\n{g.text}\n) AS ridwip_q LIMIT {s.query_max_rows + 1}"
    elif body.mode == "explain":
        text = f"EXPLAIN (FORMAT JSON, VERBOSE, COSTS) \n{g.text}\n"
    else:
        text = f"EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON, VERBOSE) \n{g.text}\n"

    t0 = time.perf_counter()
    try:
        with scoped_conn("ridwip_query_ro", list(user.org_scope), timeout_ms=s.query_timeout_ms) as c:
            cur = c.execute(text)
            rows = cur.fetchall()
            columns = [d.name for d in cur.description] if cur.description else []
    except psycopg.errors.QueryCanceled:
        ms = int((time.perf_counter() - t0) * 1000)
        _history(user.username, body.sql, body.mode, "timeout", ms, None, "statement timeout")
        raise HTTPException(408, f"Query exceeded the {s.query_timeout_ms} ms limit")
    except psycopg.errors.InsufficientPrivilege as e:
        ms = int((time.perf_counter() - t0) * 1000)
        _history(user.username, body.sql, body.mode, "error", ms, None, str(e))
        audit(user.username, ",".join(user.roles), "query.denied", "query_explorer", "failure", {"error": str(e)[:300]})
        raise HTTPException(403, f"Permission denied: {str(e).splitlines()[0]}")
    except psycopg.Error as e:
        ms = int((time.perf_counter() - t0) * 1000)
        _history(user.username, body.sql, body.mode, "error", ms, None, str(e))
        raise HTTPException(400, f"Query error: {str(e).splitlines()[0]}")
    ms = int((time.perf_counter() - t0) * 1000)

    if body.mode != "execute":
        plan = rows[0][columns[0]] if rows else None
        _history(user.username, body.sql, body.mode, "ok", ms, None, None)
        return {"mode": body.mode, "duration_ms": ms, "plan": plan}

    truncated = len(rows) > s.query_max_rows
    rows = rows[: s.query_max_rows]
    _history(user.username, body.sql, body.mode, "ok", ms, len(rows), "truncated" if truncated else None)
    audit(user.username, ",".join(user.roles), "query.execute", "query_explorer", detail={"rows": len(rows), "ms": ms})
    return {"mode": "execute", "columns": columns, "rows": jsonable_encoder(rows), "row_count": len(rows),
            "truncated": truncated, "max_rows": s.query_max_rows, "duration_ms": ms}


@router.get("/history")
def history(user: Principal = Depends(require("query:execute"))):
    with service_conn() as c:
        return c.execute("""SELECT query_id, sql_text, mode, status, duration_ms, row_count, message, executed_at
                            FROM app.query_history WHERE username = %s ORDER BY query_id DESC LIMIT 50""",
                         (user.username,)).fetchall()


@router.get("/schema")
def schema(user: Principal = Depends(require("query:execute"))):
    """Objects and columns the query role may read (reflects column-level security)."""
    with scoped_conn("ridwip_query_ro", list(user.org_scope)) as c:
        rows = c.execute("""
            SELECT n.nspname AS schema, c.relname AS name,
                   CASE c.relkind WHEN 'v' THEN 'view' WHEN 'm' THEN 'materialized view' ELSE 'table' END AS kind,
                   a.attname AS column, format_type(a.atttypid, a.atttypmod) AS type, a.attnum
            FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
            JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
            WHERE n.nspname IN ('gold','mart_ops','mart_border','mart_revenue','mart_strategic','semantic')
              AND c.relkind IN ('r','p','v','m') AND NOT c.relispartition
              AND has_column_privilege(c.oid, a.attnum, 'SELECT')
            ORDER BY 1, 2, a.attnum""").fetchall()
    out: dict[str, dict] = {}
    for r in rows:
        key = f"{r['schema']}.{r['name']}"
        out.setdefault(key, {"schema": r["schema"], "name": r["name"], "kind": r["kind"], "columns": []})
        out[key]["columns"].append({"name": r["column"], "type": r["type"]})
    return list(out.values())
