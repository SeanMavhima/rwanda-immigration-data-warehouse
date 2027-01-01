"""Semantic-layer query builder.

Metric definitions (relation, aggregate expression, time column, allowed dimensions)
come from ``semantic.metric``, which is maintained under change control by the governance
team. User input can only choose among whitelisted identifiers (dimension, grain)
and supply parameterised values (dates, filter values). It never contributes SQL text.
"""
from __future__ import annotations

from datetime import date

import psycopg
from psycopg import sql

GRAINS = {"day", "week", "month", "quarter", "year"}


class MetricError(ValueError):
    pass


def list_metrics(conn: psycopg.Connection) -> list[dict]:
    return conn.execute("""SELECT metric_code, label, description, unit, dimensions, is_additive, additivity, certified, owner_role
                           FROM semantic.metric ORDER BY metric_code""").fetchall()


def query_metric(conn: psycopg.Connection, code: str, grain: str = "month", by: str | None = None,
                 date_from: date | None = None, date_to: date | None = None,
                 filters: dict[str, str] | None = None) -> dict:
    m = conn.execute("SELECT * FROM semantic.metric WHERE metric_code = %s", (code,)).fetchone()
    if not m:
        raise MetricError(f"unknown metric {code}")
    if grain not in GRAINS:
        raise MetricError(f"grain must be one of {sorted(GRAINS)}")
    if by is not None and by not in m["dimensions"]:
        raise MetricError(f"dimension {by!r} not allowed for {code}; allowed: {m['dimensions']}")
    filters = filters or {}
    for k in filters:
        if k not in m["dimensions"]:
            raise MetricError(f"filter {k!r} not allowed for {code}")

    schema, rel = m["relation"].split(".")
    time_col = sql.Identifier(m["time_column"])
    select = [sql.SQL("date_trunc({}, {})::date AS period").format(sql.Literal(grain), time_col)]
    group = [sql.SQL("1")]
    if by:
        select.append(sql.SQL("{} AS dimension").format(sql.Identifier(by)))
        group.append(sql.SQL("2"))
    select.append(sql.SQL("{} AS value").format(sql.SQL(m["measure_sql"])))   # trusted, governed definition

    where = [sql.SQL("true")]
    params: list = []
    if date_from:
        where.append(sql.SQL("{} >= %s").format(time_col))
        params.append(date_from)
    if date_to:
        where.append(sql.SQL("{} <= %s").format(time_col))
        params.append(date_to)
    for k, v in filters.items():
        where.append(sql.SQL("{} = %s").format(sql.Identifier(k)))
        params.append(v)

    q = sql.SQL("SELECT {sel} FROM {rel} WHERE {where} GROUP BY {grp} ORDER BY {grp}").format(
        sel=sql.SQL(", ").join(select), rel=sql.Identifier(schema, rel),
        where=sql.SQL(" AND ").join(where), grp=sql.SQL(", ").join(group))
    additivity = m.get("additivity") or ("ADDITIVE" if m.get("is_additive") else "NON_ADDITIVE")
    if additivity == "SEMI_ADDITIVE":
        # A stock (backlog, permits in force) adds up across offices and services but NOT across
        # time: a quarter's value is its last month-end position, never the sum of its months.
        if grain in ("day", "week"):
            raise MetricError(f"{code} is a month-end snapshot (semi-additive): use grain month, quarter or year")
        if grain != "month":
            inner = [sql.SQL("date_trunc('month', {})::date AS snap").format(time_col)] + select
            q = sql.SQL("""SELECT DISTINCT ON ({key}) period{dim}, value FROM (
                             SELECT {sel} FROM {rel} WHERE {where} GROUP BY {grp}) s
                           ORDER BY {key}, snap DESC""").format(
                key=sql.SQL("period, dimension" if by else "period"),
                dim=sql.SQL(", dimension" if by else ""),
                sel=sql.SQL(", ").join(inner), rel=sql.Identifier(schema, rel),
                where=sql.SQL(" AND ").join(where),
                grp=sql.SQL(", ").join([sql.SQL("1"), sql.SQL("2")] + ([sql.SQL("3")] if by else [])))
    rows = conn.execute(q, params).fetchall()
    return {"metric": code, "additivity": additivity, "label": m["label"], "unit": m["unit"], "grain": grain, "by": by,
            "rows": [{"period": r["period"].isoformat(), "dimension": r.get("dimension"),
                      "value": float(r["value"]) if r["value"] is not None else None} for r in rows]}
