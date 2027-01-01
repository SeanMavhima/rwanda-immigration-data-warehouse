"""Aggregated analytics. Every query runs as the caller's database role with their
organisational scope, against mart views only (no person-level rows)."""
from __future__ import annotations

import csv
import io
from datetime import date

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import StreamingResponse

from analytics.forecasting import forecast_series
from app.db import audit, scoped_conn
from app.security.auth import Principal, require
from app.services.semantic import MetricError, list_metrics, query_metric

router = APIRouter(prefix="/analytics", tags=["analytics"])
SUPPRESS = 10


def _conn(user: Principal):
    return scoped_conn(user.db_role, list(user.org_scope))


@router.get("/kpis")
def kpis(user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        as_of = c.execute("SELECT max(month_start) AS m FROM mart_ops.application_monthly").fetchone()["m"]
        if as_of is None:
            return {"as_of_month": None, "headline": {}, "national_trends": []}
        head = c.execute("""
            SELECT sum(received) AS received, sum(decided) AS decided, sum(approved) AS approved,
                   sum(rejected) AS rejected, sum(pending) AS pending,
                   round(100.0 * sum(approved) / nullif(sum(decided), 0), 1) AS approval_rate,
                   round(sum(total_processing_days) / nullif(sum(decided), 0), 2) AS avg_processing_days,
                   round(100.0 * sum(within_target) / nullif(sum(decided), 0), 1) AS pct_within_target
            FROM mart_ops.application_monthly WHERE month_start > %s::date - interval '12 months'""", (as_of,)).fetchone()
        mov = c.execute("""SELECT sum(movements) FILTER (WHERE direction='IN') AS entries,
                                  sum(movements) FILTER (WHERE direction='OUT') AS exits
                           FROM mart_border.movement_daily WHERE month_start > %s::date - interval '12 months'""",
                        (as_of,)).fetchone()
        rev = c.execute("""SELECT round(sum(amount_usd), 2) AS revenue_usd FROM mart_revenue.revenue_daily
                           WHERE month_start > %s::date - interval '12 months'""", (as_of,)).fetchone()
        trends = c.execute("SELECT * FROM mart_strategic.kpi_summary ORDER BY indicator_code").fetchall()
    return {"as_of_month": as_of, "window": "last 12 months", "scope": list(user.org_scope),
            "headline": {**head, **mov, **rev}, "national_trends": trends}


@router.get("/metrics")
def metrics(user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        return list_metrics(c)


@router.get("/metric/{code}")
def metric(code: str, grain: str = "month", by: str | None = None, date_from: date | None = None,
           date_to: date | None = None, service_code: str | None = None, post_code: str | None = None,
           user: Principal = Depends(require("dashboard:view"))):
    filters = {k: v for k, v in {"service_code": service_code, "post_code": post_code}.items() if v}
    with _conn(user) as c:
        try:
            return query_metric(c, code, grain, by, date_from, date_to, filters)
        except MetricError as e:
            raise HTTPException(400, str(e))


@router.get("/processing-times")
def processing_times(user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        return c.execute("""SELECT month_start, service_code, service_name, charter_target_days, decided,
                                   avg_days, p50_days, p90_days, pct_within_target
                            FROM mart_ops.processing_time_monthly ORDER BY month_start, service_code""").fetchall()


@router.get("/applications/by-service")
def applications_by_service(date_from: date | None = None, date_to: date | None = None,
                            user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        return c.execute("""
            SELECT service_code, service_name, sum(received) AS received, sum(approved) AS approved,
                   sum(rejected) AS rejected, sum(pending) AS pending,
                   round(100.0 * sum(approved) / nullif(sum(decided), 0), 1) AS approval_rate,
                   round(sum(total_processing_days) / nullif(sum(decided), 0), 2) AS avg_processing_days
            FROM mart_ops.application_monthly
            WHERE (%(f)s::date IS NULL OR month_start >= %(f)s) AND (%(t)s::date IS NULL OR month_start <= %(t)s)
            GROUP BY 1, 2 ORDER BY received DESC""", {"f": date_from, "t": date_to}).fetchall()


@router.get("/border/posts")
def border_posts(date_from: date | None = None, date_to: date | None = None,
                 user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        return c.execute("""
            SELECT post_code, post_name, post_type,
                   sum(movements) FILTER (WHERE direction = 'IN')  AS entries,
                   sum(movements) FILTER (WHERE direction = 'OUT') AS exits,
                   sum(movements) AS total, sum(late_arrivals) AS late_records
            FROM mart_border.movement_daily
            WHERE (%(f)s::date IS NULL OR movement_date >= %(f)s) AND (%(t)s::date IS NULL OR movement_date <= %(t)s)
            GROUP BY 1, 2, 3 ORDER BY total DESC""", {"f": date_from, "t": date_to}).fetchall()


@router.get("/border/nationality-groups")
def border_nationality_groups(date_from: date | None = None, date_to: date | None = None,
                              user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        return c.execute("""
            SELECT month_start, nationality_group, sum(movements) AS movements
            FROM mart_border.movement_daily
            WHERE (%(f)s::date IS NULL OR movement_date >= %(f)s) AND (%(t)s::date IS NULL OR movement_date <= %(t)s)
            GROUP BY 1, 2 ORDER BY 1, 2""", {"f": date_from, "t": date_to}).fetchall()


@router.get("/border/top-nationalities")
def top_nationalities(date_from: date | None = None, date_to: date | None = None, limit: int = Query(15, le=50),
                      user: Principal = Depends(require("dashboard:view"))):
    """Totals from suppressed cells. Suppressed cells are excluded and counted, and the
    final totals are suppressed again below the threshold."""
    with _conn(user) as c:
        rows = c.execute("""
            SELECT nationality_iso3, nationality_name, nationality_group,
                   sum(movements) AS movements, count(*) FILTER (WHERE is_suppressed) AS suppressed_cells
            FROM mart_border.movement_by_nationality
            WHERE (%(f)s::date IS NULL OR month_start >= date_trunc('month', %(f)s::date))
              AND (%(t)s::date IS NULL OR month_start <= %(t)s)
            GROUP BY 1, 2, 3 ORDER BY movements DESC NULLS LAST LIMIT %(n)s""",
                         {"f": date_from, "t": date_to, "n": limit}).fetchall()
    for r in rows:
        if r["movements"] is not None and r["movements"] < SUPPRESS:
            r["movements"] = None
        r["display"] = f"<{SUPPRESS}" if r["movements"] is None else None
    return rows


@router.get("/border/hourly")
def border_hourly(post_code: str = Query(..., max_length=10), user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        return c.execute("""SELECT day_of_week, hour_of_day, avg_movements_per_day FROM mart_border.hourly_profile
                            WHERE post_code = %s ORDER BY 1, 2""", (post_code,)).fetchall()


@router.get("/border/flights")
def flights(user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        return c.execute("""SELECT month_start, direction, sum(flights) AS flights, sum(passengers) AS passengers
                            FROM mart_border.flight_daily GROUP BY 1, 2 ORDER BY 1, 2""").fetchall()


@router.get("/forecast")
def forecast(indicator: str = Query("APPLICATIONS_VISA", max_length=40), horizon: int = Query(6, ge=1, le=24),
             user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        rows = c.execute("""SELECT month_start, value FROM mart_strategic.monthly_indicator
                            WHERE indicator_code = %s ORDER BY month_start""", (indicator,)).fetchall()
        codes = [r["indicator_code"] for r in c.execute(
            "SELECT DISTINCT indicator_code FROM mart_strategic.monthly_indicator ORDER BY 1").fetchall()]
    if not rows:
        raise HTTPException(404, f"unknown indicator; available: {codes}")
    fc = forecast_series([(r["month_start"], float(r["value"])) for r in rows], horizon=horizon)
    return {"indicator": indicator, "available_indicators": codes, **fc.__dict__}


@router.get("/export")
def export_csv(metric: str, grain: str = "month", by: str | None = None,
               user: Principal = Depends(require("export:csv"))):
    with _conn(user) as c:
        try:
            data = query_metric(c, metric, grain, by)
        except MetricError as e:
            raise HTTPException(400, str(e))
    buf = io.StringIO()
    w = csv.writer(buf)
    w.writerow(["period", by or "all", data["metric"]])
    for r in data["rows"]:
        w.writerow([r["period"], r["dimension"] or "", r["value"]])
    audit(user.username, ",".join(user.roles), "data.export", f"metric:{metric}", detail={"by": by, "rows": len(data["rows"])})
    return StreamingResponse(iter([buf.getvalue()]), media_type="text/csv",
                             headers={"Content-Disposition": f'attachment; filename="{metric}_{grain}.csv"'})
