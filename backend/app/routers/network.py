"""DGIE service network: OLAP drill-down over the network cube, office and mission
scorecards, queue load, backlog and permit-stock snapshots, and the warehouse bus matrix.

Every query runs as the caller's database role with their organisational scope. Scope is
hierarchy-aware: a scope of CONT-EUR covers every mission in Europe, PRV-WST every office and
post in the Western Province. The scoped cube view never returns the national or a parent
row to a scoped user (it would disclose the totals of offices outside their scope).
"""
from __future__ import annotations

from datetime import date

from fastapi import APIRouter, Depends, HTTPException, Query
from psycopg import sql

from app.db import scoped_conn
from app.security.auth import Principal, require

router = APIRouter(prefix="/network", tags=["network"])

LEVELS = ("NATIONAL", "NETWORK", "REGION", "OFFICE")
# Derived measures over the additive cube columns. Ratios are computed from sums at the
# requested level, never averaged across children (that would weight small offices wrongly).
MEASURES: dict[str, tuple[str, str, str]] = {
    "received":            ("Applications received", "count", "sum(received)"),
    "decided":             ("Applications decided", "count", "sum(decided)"),
    "approval_rate":       ("Approval rate", "%", "round(100.0 * sum(approved) / nullif(sum(decided), 0), 1)"),
    "avg_processing_days": ("Average processing time", "days", "round(sum(processing_days_sum) / nullif(sum(decided), 0), 2)"),
    "pct_within_target":   ("Decided within charter target", "%", "round(100.0 * sum(within_target) / nullif(sum(decided), 0), 1)"),
    "fees_usd":            ("Application fees", "USD", "round(sum(fees_usd), 2)"),
    "tickets":             ("Office visits (queue tickets)", "count", "sum(tickets)"),
    "avg_wait_minutes":    ("Average wait", "min", "round(sum(wait_minutes_sum) / nullif(sum(waits_measured), 0), 1)"),
    "no_show_rate":        ("Queue no-show rate", "%", "round(100.0 * sum(no_shows) / nullif(sum(tickets), 0), 1)"),
    "consular_requests":   ("Consular requests at missions", "count", "sum(consular_requests)"),
    "consular_completion": ("Consular completion rate", "%",
                            "round(100.0 * sum(consular_completed) / nullif(sum(consular_requests), 0), 1)"),
    "consular_fees_usd":   ("Consular fees (converted)", "USD", "round(sum(consular_fees_usd), 2)"),
    "passports_dispatched": ("Passports sent by diplomatic bag", "count", "sum(passports_dispatched)"),
    "passports_collected": ("Passports collected abroad", "count", "sum(passports_collected)"),
    "avg_transit_days":    ("Average pouch transit", "days", "round(sum(transit_days_sum) / nullif(sum(passports_received), 0), 1)"),
    "entries":             ("Border entries", "count", "sum(entries)"),
    "exits":               ("Border exits", "count", "sum(exits)"),
}
_MEASURE_SQL = sql.SQL(", ").join(sql.SQL("{} AS {}").format(sql.SQL(expr), sql.Identifier(k))
                                  for k, (_, _, expr) in MEASURES.items())


def _conn(user: Principal):
    return scoped_conn(user.db_role, list(user.org_scope))


def _window(c, date_from: date | None, date_to: date | None) -> tuple[date | None, date | None]:
    """Default window: the last 12 months with data."""
    if date_from and date_to:
        return date_from, date_to
    last = c.execute("SELECT max(month_start) AS m FROM mart_network.network_cube").fetchone()["m"]
    if last is None:
        return date_from, date_to
    to = date_to or last
    frm = date_from or date(to.year - 1 + (to.month // 12), to.month % 12 + 1, 1)
    return frm, to


def _level_filter(level: str, parent: str | None) -> tuple[sql.Composable, list]:
    where, params = [sql.SQL("org_level = %s")], [level]
    if parent:
        if level == "REGION":
            where.append(sql.SQL("network_code = %s"))
        elif level == "OFFICE":
            where.append(sql.SQL("(region_code = %s OR network_code = %s)"))
            params.append(parent)
        else:
            raise HTTPException(400, "parent applies to the REGION and OFFICE levels only")
        params.append(parent)
    return sql.SQL(" AND ").join(where), params


@router.get("/measures")
def measures(user: Principal = Depends(require("dashboard:view"))):
    return [{"code": k, "label": v[0], "unit": v[1]} for k, v in MEASURES.items()]


@router.get("/cube")
def cube(level: str = Query("NETWORK", description="NATIONAL, NETWORK, REGION or OFFICE"),
         parent: str | None = Query(None, description="network code (REGION/OFFICE) or region code (OFFICE)"),
         measure: str = "received", service: str = Query("*", description="service code, or * for all services"),
         date_from: date | None = None, date_to: date | None = None,
         user: Principal = Depends(require("dashboard:view"))):
    """Slice-and-dice over the GROUPING SETS cube: one row per node at the requested level,
    every measure for the window, ordered by the chosen measure; plus the monthly trend of
    that measure for each node (the drill path is NATIONAL > NETWORK > REGION > OFFICE)."""
    level = level.upper()
    if level not in LEVELS:
        raise HTTPException(400, f"level must be one of {LEVELS}")
    if measure not in MEASURES:
        raise HTTPException(400, f"unknown measure {measure!r}")
    lvl, params = _level_filter(level, parent)
    node = {"NATIONAL": "'NATIONAL'", "NETWORK": "network_code", "REGION": "region_code", "OFFICE": "org_code"}[level]
    name = {"NATIONAL": "'Rwanda (all service points)'", "NETWORK": "network_name",
            "REGION": "region_name", "OFFICE": "org_name"}[level]
    with _conn(user) as c:
        frm, to = _window(c, date_from, date_to)
        base = sql.SQL("FROM mart_network.network_cube WHERE {lvl} AND service_code = %s "
                       "AND month_start >= %s AND month_start <= %s").format(lvl=lvl)
        p = params + [service, frm, to]
        rows = c.execute(sql.SQL("""SELECT {node} AS node_code, max({name}) AS node_name, max(org_type) AS org_type,
                                           max(network_code) AS network_code, max(region_code) AS region_code, {m}
                                    {base} GROUP BY 1 ORDER BY {order} DESC NULLS LAST, 1""").format(
            node=sql.SQL(node), name=sql.SQL(name), m=_MEASURE_SQL, base=base,
            order=sql.Identifier(measure)), p).fetchall()
        trend = c.execute(sql.SQL("""SELECT month_start, {node} AS node_code, {expr} AS value
                                     {base} GROUP BY 1, 2 ORDER BY 1, 2""").format(
            node=sql.SQL(node), expr=sql.SQL(MEASURES[measure][2]), base=base), p).fetchall()
    label, unit, _ = MEASURES[measure]
    return {"level": level, "parent": parent, "service": service, "measure": measure, "label": label, "unit": unit,
            "date_from": frm, "date_to": to, "scope": list(user.org_scope),
            "next_level": LEVELS[LEVELS.index(level) + 1] if level != "OFFICE" else None,
            "rows": rows, "trend": trend}


@router.get("/directory")
def directory(network: str | None = None, org_type: str | None = None,
              user: Principal = Depends(require("dashboard:view"))):
    """Every service point (HQ, regional and district offices, the RDB desk, posts, missions)
    with its place in the hierarchy, coordinates, services offered and countries served."""
    with _conn(user) as c:
        return c.execute("""SELECT org_code, org_name, org_type, level_num, network_code, network_name, region_code,
                                   region_name, parent_org_code, country_iso3, country_name, city, district_name,
                                   province_name, latitude::float AS latitude, longitude::float AS longitude, timezone,
                                   currency, mission_type, closed_on, is_active, is_overseas, services, countries_served,
                                   post_type, operational_status, is_one_stop, neighbour_country
                            FROM mart_network.office_directory
                            WHERE level_num >= 4 AND (%s::text IS NULL OR network_code = %s)
                              AND (%s::text IS NULL OR org_type = %s)
                            ORDER BY network_code, region_code, org_name""",
                         (network, network, org_type, org_type)).fetchall()


OVERSEAS_TYPES = ("MISSION", "CONSULATE", "HONORARY_CONSULATE")


@router.get("/world-map")
def world_map(on: date | None = None, user: Principal = Depends(require("dashboard:view"))):
    """Rwanda's presence abroad AS AT a date (default today): every mission, consulate-general and
    honorary consulate open that day, which mission serves each country (resident or concurrent),
    and the public source behind each fact. Countries join to the map on ISO 3166-1 numeric.
    Activity (last 12 months) comes from the caller's scoped cube, so it is empty outside scope."""
    with _conn(user) as c:
        as_of = on or c.execute("SELECT current_date AS d").fetchone()["d"]
        points = c.execute("""SELECT d.org_code, d.org_name, d.org_type, d.mission_type, d.region_code, d.region_name,
                                     d.city, d.country_iso3, d.country_name, d.country_iso_numeric,
                                     d.latitude::float AS latitude, d.longitude::float AS longitude, d.timezone, d.currency,
                                     d.opened_on, d.closed_on, d.supervising_org_code, d.source_code, d.evidence,
                                     (d.opened_on IS NULL OR d.opened_on <= %(on)s)
                                       AND (d.closed_on IS NULL OR d.closed_on > %(on)s) AS open_on_date,
                                     (SELECT count(*) FROM mart_network.mission_accreditation a
                                       WHERE a.org_code = d.org_code AND %(on)s BETWEEN a.valid_from AND a.valid_to)
                                       AS countries_served
                              FROM mart_network.office_directory d
                              WHERE d.org_type = ANY(%(types)s)
                              ORDER BY d.region_code, d.city""",
                           {"on": as_of, "types": list(OVERSEAS_TYPES)}).fetchall()
        countries = c.execute("""SELECT DISTINCT ON (a.country_iso3) a.country_iso3, a.country_iso_numeric, a.country_name,
                                        a.country_region, a.org_code AS mission_code, a.org_name AS mission_name,
                                        a.is_resident, a.basis, a.source_code, a.valid_from,
                                        (SELECT count(*) FROM mart_network.mission_accreditation x
                                          WHERE x.country_iso3 = a.country_iso3 AND %(on)s BETWEEN x.valid_from AND x.valid_to)
                                          AS missions_serving
                                 FROM mart_network.mission_accreditation a
                                 WHERE %(on)s BETWEEN a.valid_from AND a.valid_to
                                 ORDER BY a.country_iso3, a.is_resident DESC, a.mission_type, a.org_code""",
                              {"on": as_of}).fetchall()
        changes = c.execute("""SELECT a.country_iso3, a.country_name, a.org_code AS mission_code, a.org_name AS mission_name,
                                      a.is_resident, a.basis, a.valid_from, a.valid_to, a.source_code
                               FROM mart_network.mission_accreditation a
                               WHERE a.valid_from > DATE '2018-01-01' OR a.valid_to < DATE '9999-12-31'
                               ORDER BY a.country_iso3, a.valid_from""").fetchall()
        planned = c.execute("SELECT * FROM mart_network.mission_plan ORDER BY city").fetchall()
        sources = c.execute("SELECT * FROM mart_network.reference_source ORDER BY evidence, source_code").fetchall()
        last = c.execute("SELECT max(month_start) AS m FROM mart_network.network_cube WHERE org_level = 'OFFICE'").fetchone()["m"]
        activity = {}
        if last:
            for r in c.execute("""SELECT org_code, sum(consular_requests) AS consular_requests,
                                         sum(passports_dispatched) AS passports_dispatched, sum(tickets) AS office_visits,
                                         round(sum(transit_days_sum) / nullif(sum(passports_received), 0), 1) AS avg_transit_days
                                  FROM mart_network.network_cube
                                  WHERE org_level = 'OFFICE' AND service_code = '*' AND network_code = 'NET-OVS'
                                    AND month_start > (%s::date - interval '12 months')
                                  GROUP BY 1""", (last,)).fetchall():
                activity[r["org_code"]] = {k: (float(v) if v is not None else None) for k, v in r.items() if k != "org_code"}
    for p in points:
        p["activity_12m"] = activity.get(p["org_code"])
    open_pts = [p for p in points if p["open_on_date"]]
    summary = {
        "resident_missions": sum(1 for p in open_pts if p["org_type"] in ("MISSION", "CONSULATE")),
        "embassies": sum(1 for p in open_pts if p["mission_type"] in ("EMBASSY", "HIGH_COMMISSION")),
        "consulates_general": sum(1 for p in open_pts if p["mission_type"] == "CONSULATE_GENERAL"),
        "permanent_missions": sum(1 for p in open_pts if p["mission_type"] == "PERMANENT_MISSION"),
        "honorary_consulates": sum(1 for p in open_pts if p["org_type"] == "HONORARY_CONSULATE"),
        "countries_served": len(countries),
        "countries_resident": sum(1 for r in countries if r["is_resident"]),
        "countries_concurrent": sum(1 for r in countries if not r["is_resident"]),
        "by_basis": {b: sum(1 for r in countries if r["basis"] == b) for b in ("RESIDENT", "PUBLISHED", "RULE")},
        "host_countries": len({p["country_iso3"] for p in open_pts}),
    }
    return {"as_of": as_of, "activity_to": last, "summary": summary, "points": points, "countries": countries,
            "changes": changes, "planned": planned, "sources": sources,
            "note": "Public reference facts with sources; codes FICTIONAL; activity SYNTHETIC. No personal names stored."}


@router.get("/offices")
def offices(network: str | None = None, date_from: date | None = None, date_to: date | None = None,
            user: Principal = Depends(require("dashboard:view"))):
    """League table: every service point in scope with its measures for the window (office level of the cube)."""
    with _conn(user) as c:
        frm, to = _window(c, date_from, date_to)
        rows = c.execute(sql.SQL("""SELECT org_code, max(org_name) AS org_name, max(org_type) AS org_type,
                                           max(network_code) AS network_code, max(region_code) AS region_code,
                                           max(region_name) AS region_name, {m}
                                    FROM mart_network.network_cube
                                    WHERE org_level = 'OFFICE' AND service_code = '*'
                                      AND month_start >= %s AND month_start <= %s
                                      AND (%s::text IS NULL OR network_code = %s)
                                    GROUP BY org_code ORDER BY org_code""").format(m=_MEASURE_SQL),
                         (frm, to, network, network)).fetchall()
    return {"date_from": frm, "date_to": to, "rows": rows}


@router.get("/offices/{code}")
def office(code: str, date_from: date | None = None, date_to: date | None = None,
           user: Principal = Depends(require("dashboard:view"))):
    code = code.upper()
    with _conn(user) as c:
        d = c.execute("SELECT * FROM mart_network.office_directory WHERE org_code = %s", (code,)).fetchone()
        if not d:
            raise HTTPException(404, "unknown service point")
        frm, to = _window(c, date_from, date_to)
        win = (code, frm, to)
        trend = c.execute(sql.SQL("""SELECT month_start, {m} FROM mart_network.network_cube
                                     WHERE org_level = 'OFFICE' AND service_code = '*' AND org_code = %s
                                       AND month_start >= %s AND month_start <= %s
                                     GROUP BY 1 ORDER BY 1""").format(m=_MEASURE_SQL), win).fetchall()
        services = c.execute(sql.SQL("""SELECT service_code, {m} FROM mart_network.network_cube
                                        WHERE org_level = 'OFFICE' AND service_code <> '*' AND org_code = %s
                                          AND month_start >= %s AND month_start <= %s
                                        GROUP BY 1 ORDER BY 1""").format(m=_MEASURE_SQL), win).fetchall()
        hourly = c.execute("""SELECT day_of_week, hour_of_day, avg_tickets_per_day::float AS value
                              FROM mart_network.office_hourly_load WHERE org_code = %s
                              ORDER BY 1, 2""", (code,)).fetchall()
        queue = c.execute("""SELECT month_start, service_code, tickets, served, no_shows, avg_wait_minutes,
                                    p50_wait_minutes, p90_wait_minutes, avg_service_minutes
                             FROM mart_network.office_queue_monthly
                             WHERE org_code = %s AND month_start >= %s AND month_start <= %s
                             ORDER BY 1, 2""", win).fetchall()
        dispatch, accreditation = [], []
        if d["is_overseas"]:
            dispatch = c.execute("""SELECT month_start, dispatched, received, collected, returned, awaiting_collection,
                                           avg_transit_days, p90_transit_days, avg_dwell_days, avg_end_to_end_days
                                    FROM mart_network.mission_dispatch_monthly
                                    WHERE org_code = %s AND month_start >= %s AND month_start <= %s
                                    ORDER BY 1""", win).fetchall()
            accreditation = c.execute("""SELECT country_iso3, country_name, country_region, is_resident, basis
                                         FROM mart_network.mission_accreditation
                                         WHERE org_code = %s AND current_date BETWEEN valid_from AND valid_to
                                         ORDER BY is_resident DESC, country_name""", (code,)).fetchall()
    in_scope = bool(trend or services or queue or dispatch)
    return {"office": d, "date_from": frm, "date_to": to, "in_scope_data": in_scope, "trend": trend,
            "services": services, "hourly_load": hourly, "queue": queue, "dispatch": dispatch,
            "accreditation": accreditation}


@router.get("/backlog")
def backlog(network: str | None = None, service: str | None = None,
            user: Principal = Depends(require("dashboard:view"))):
    """Periodic snapshot: work in progress at each month end. Semi-additive: summed across
    offices and services, never across months (the latest month is the current position)."""
    with _conn(user) as c:
        rows = c.execute("""SELECT snapshot_month, service_code, max(service_name) AS service_name,
                                   sum(received_in_month) AS received, sum(decided_in_month) AS decided,
                                   sum(backlog_open) AS backlog_open, sum(backlog_over_target) AS over_target,
                                   round(sum(avg_open_age_days * backlog_open) / nullif(sum(backlog_open), 0), 1)
                                     AS avg_open_age_days,
                                   max(oldest_open_days) AS oldest_open_days
                            FROM mart_ops.backlog_monthly
                            WHERE (%s::text IS NULL OR network_code = %s) AND (%s::text IS NULL OR service_code = %s)
                            GROUP BY 1, 2 ORDER BY 1, 2""", (network, network, service, service)).fetchall()
        offices = c.execute("""SELECT org_code, org_name, network_code, sum(backlog_open) AS backlog_open,
                                      sum(backlog_over_target) AS over_target, max(oldest_open_days) AS oldest_open_days
                               FROM mart_ops.backlog_monthly
                               WHERE snapshot_month = (SELECT max(snapshot_month) FROM mart_ops.backlog_monthly)
                                 AND (%s::text IS NULL OR network_code = %s) AND (%s::text IS NULL OR service_code = %s)
                               GROUP BY 1, 2, 3 HAVING sum(backlog_open) > 0
                               ORDER BY backlog_open DESC LIMIT 25""", (network, network, service, service)).fetchall()
    return {"rows": rows, "current_by_office": offices}


@router.get("/permit-stock")
def permit_stock(user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        return c.execute("""SELECT snapshot_month, category_code, max(category_name) AS category_name,
                                   sum(permits_in_force) AS permits_in_force, sum(expiring_within_90d) AS expiring_90d,
                                   sum(issued_in_month) AS issued
                            FROM mart_strategic.permit_stock_monthly GROUP BY 1, 2 ORDER BY 1, 2""").fetchall()


@router.get("/bus-matrix")
def bus_matrix(user: Principal = Depends(require("catalog:view"))):
    """Kimball bus matrix derived from the warehouse's own foreign keys, with the fact registry."""
    with _conn(user) as c:
        facts = c.execute("SELECT * FROM gov.fact_registry ORDER BY fact_type, fact_table").fetchall()
        cells = c.execute("""SELECT fact_table, dimension, string_agg(coalesce(role, fk_column), ', ' ORDER BY fk_column) AS roles
                             FROM gov.v_bus_matrix GROUP BY 1, 2 ORDER BY 1, 2""").fetchall()
    dims = sorted({x["dimension"] for x in cells})
    return {"facts": facts, "dimensions": dims, "cells": cells}
