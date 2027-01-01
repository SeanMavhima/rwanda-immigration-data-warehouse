"""Automatic insights over the network cube: explainable statistics, no machine-learning model
and no external service.

Every insight carries its evidence (the series it was computed from, the baseline and the
effect size), so an analyst can check it. Insights are computed only from aggregate, scoped
mart views (the caller's row-level security applies), with minimum-volume rules so that small
numbers never produce a "finding". They describe service performance (volumes, waits, backlog,
transit), never people, and never nationalities.

Detectors
---------
* anomaly   latest month vs the previous 12 months (z-score, with a minimum relative effect)
* trend     the last 3 months vs the same 3 months a year earlier, by network
* wait      the slowest and fastest service points over the last 3 months vs the scope average
* backlog   the service point with most applications open beyond the charter target
* no_show   the service point with an unusual queue no-show rate
* transit   the mission whose diplomatic-bag transit is slowest vs the network
* peak      the busiest weekday-hour across the network (staffing)
"""
from __future__ import annotations

import math
from datetime import date
from statistics import fmean, pstdev

import psycopg

SEVERITY_ORDER = {"critical": 0, "warning": 1, "good": 2, "info": 3}
VOLUME_MEASURES = {
    "tickets": "office visits",
    "received": "applications",
    "consular_requests": "consular requests",
    "entries": "border entries",
}
LEVEL_WORD = {"NETWORK": "network", "REGION": "region", "OFFICE": "service point"}
DAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

# Thresholds (documented so they can be governed like any other rule).
MIN_BASELINE_MEAN = 25      # anomaly: average monthly volume needed for a stable baseline
MIN_Z = 2.2                 # anomaly: standard deviations from the baseline
MIN_REL_EFFECT = 0.25       # anomaly: and at least 25 % away from the baseline mean
MIN_TREND_BASE = 60         # trend: minimum volume in the comparison window
MIN_TREND_CHANGE = 0.10     # trend: at least 10 %
MIN_WAITS = 30              # wait: tickets with a measured wait in the window
MIN_TICKETS_NO_SHOW = 40
MIN_TRANSIT_RECEIVED = 5


def _months_back(m: date, n: int) -> date:
    y, mo = divmod((m.year * 12 + m.month - 1) - n, 12)
    return date(y, mo + 1, 1)


def _pct(a: float, b: float) -> float | None:
    return None if not b else round(100.0 * (a - b) / b, 1)


def _fmt(v: float) -> str:
    return f"{v:,.0f}" if abs(v) >= 100 else f"{v:,.1f}".rstrip("0").rstrip(".")


def horizon(conn: psycopg.Connection) -> date | None:
    return conn.execute("SELECT max(month_start) AS m FROM mart_network.network_cube").fetchone()["m"]


def _series(conn, last: date) -> dict[tuple, dict]:
    """Monthly volumes per node (network, region, office), 25 months ending at ``last``."""
    first = _months_back(last, 24)
    rows = conn.execute("""
        SELECT org_level,
               CASE org_level WHEN 'NETWORK' THEN network_code WHEN 'REGION' THEN region_code ELSE org_code END AS code,
               max(CASE org_level WHEN 'NETWORK' THEN network_name WHEN 'REGION' THEN region_name ELSE org_name END) AS name,
               max(network_code) AS network_code, month_start,
               sum(tickets) AS tickets, sum(received) AS received, sum(consular_requests) AS consular_requests,
               sum(entries) AS entries
        FROM mart_network.network_cube
        WHERE org_level IN ('NETWORK', 'REGION', 'OFFICE') AND service_code = '*'
          AND month_start BETWEEN %s AND %s
          AND network_code NOT IN ('UNK')
        GROUP BY 1, 2, 5""", (first, last)).fetchall()
    months = [_months_back(last, i) for i in range(24, -1, -1)]
    out: dict[tuple, dict] = {}
    for r in rows:
        key = (r["org_level"], r["code"])
        node = out.setdefault(key, {"level": r["org_level"], "code": r["code"], "name": r["name"],
                                    "network_code": r["network_code"], "values": {}})
        node["values"][r["month_start"]] = r
    for node in out.values():
        node["months"] = months
    return out


def _anomalies(nodes: dict, last: date) -> list[dict]:
    found = []
    for node in nodes.values():
        months = node["months"]
        for measure, noun in VOLUME_MEASURES.items():
            vals = [float((node["values"].get(m) or {}).get(measure) or 0) for m in months]
            current, base = vals[-1], vals[-13:-1]
            mean = fmean(base)
            sd = pstdev(base)
            if mean < MIN_BASELINE_MEAN or sd == 0:
                continue
            z = (current - mean) / sd
            rel = (current - mean) / mean
            if abs(z) < MIN_Z or abs(rel) < MIN_REL_EFFECT:
                continue
            yoy = _pct(current, vals[-13])
            up = z > 0
            found.append({
                "kind": "anomaly", "severity": "warning" if up else "info",
                "title": f"{noun.capitalize()} {'surged' if up else 'fell'} {abs(rel) * 100:.0f}% at {node['name']}",
                "detail": (f"{_fmt(current)} {noun} in {last:%B %Y} against a 12-month average of {_fmt(mean)} "
                           f"({z:+.1f} standard deviations)."
                           + (f" Same month last year: {_fmt(vals[-13])} ({yoy:+.0f}%)." if yoy is not None else "")
                           + (" Check staffing and appointment capacity." if up else " Check for a closure, outage or late data.")),
                "metric": measure, "org_code": node["code"], "org_name": node["name"], "level": node["level"],
                "network_code": node["network_code"], "direction": 1 if up else -1,
                "value": current, "baseline": round(mean, 1), "change_pct": round(rel * 100, 1), "score": abs(z),
                "series": [{"x": m.isoformat(), "y": v} for m, v in zip(months[-13:], vals[-13:])],
            })
    # Report the most specific node once: a region's surge also lifts its network total, so a
    # NETWORK anomaly is dropped when a region or office below it moved the same way.
    specific = {(f["network_code"], f["metric"], f["direction"]) for f in found if f["level"] != "NETWORK"}
    found = [f for f in found if f["level"] != "NETWORK" or (f["network_code"], f["metric"], f["direction"]) not in specific]
    found.sort(key=lambda x: (-x["score"]))
    return found[:6]


def _trends(nodes: dict, last: date) -> list[dict]:
    found = []
    for node in nodes.values():
        if node["level"] != "NETWORK" or node["code"] in ("HQ",):
            continue
        months = node["months"]
        for measure, noun in VOLUME_MEASURES.items():
            vals = [float((node["values"].get(m) or {}).get(measure) or 0) for m in months]
            recent, prior = sum(vals[-3:]), sum(vals[-15:-12])
            if prior < MIN_TREND_BASE:
                continue
            ch = (recent - prior) / prior
            if abs(ch) < MIN_TREND_CHANGE:
                continue
            found.append({
                "kind": "trend", "severity": "info",
                "title": f"{node['name']}: {noun} {'up' if ch > 0 else 'down'} {abs(ch) * 100:.0f}% year on year",
                "detail": (f"{_fmt(recent)} {noun} in the last three months ({_months_back(last, 2):%b}–{last:%b %Y}) "
                           f"against {_fmt(prior)} in the same months a year earlier."),
                "metric": measure, "org_code": node["code"], "org_name": node["name"], "level": "NETWORK",
                "value": recent, "baseline": prior, "change_pct": round(ch * 100, 1), "score": abs(ch) * 3,
                "series": [{"x": m.isoformat(), "y": v} for m, v in zip(months[-13:], vals[-13:])],
            })
    return sorted(found, key=lambda x: -x["score"])[:3]


def _waits(conn, last: date) -> list[dict]:
    rows = conn.execute("""
        SELECT org_code, max(org_name) AS org_name, max(org_type) AS org_type,
               sum(wait_minutes_sum) AS wait_sum, sum(waits_measured) AS waits, sum(tickets) AS tickets,
               sum(no_shows) AS no_shows
        FROM mart_network.network_cube
        WHERE org_level = 'OFFICE' AND service_code = '*' AND month_start BETWEEN %s AND %s AND network_code <> 'UNK'
        GROUP BY 1""", (_months_back(last, 2), last)).fetchall()
    measured = [r for r in rows if (r["waits"] or 0) >= MIN_WAITS]
    if len(measured) < 3:
        return []
    overall = sum(float(r["wait_sum"]) for r in measured) / sum(float(r["waits"]) for r in measured)
    for r in measured:
        r["avg"] = float(r["wait_sum"]) / float(r["waits"])
    slow, fast = max(measured, key=lambda r: r["avg"]), min(measured, key=lambda r: r["avg"])
    out = []
    if slow["avg"] >= 1.25 * overall:
        out.append({
            "kind": "wait", "severity": "warning",
            "title": f"Longest queue: {slow['org_name']} averages {slow['avg']:.0f} min",
            "detail": (f"Over the last three months visitors waited {slow['avg']:.0f} minutes on average, "
                       f"{(slow['avg'] / overall - 1) * 100:.0f}% above the {overall:.0f}-minute average for your scope "
                       f"({_fmt(float(slow['waits']))} tickets measured). Consider an extra counter at peak hours."),
            "metric": "avg_wait_minutes", "org_code": slow["org_code"], "org_name": slow["org_name"], "level": "OFFICE",
            "value": round(slow["avg"], 1), "baseline": round(overall, 1),
            "change_pct": round((slow["avg"] / overall - 1) * 100, 1), "score": slow["avg"] / overall})
    out.append({
        "kind": "wait", "severity": "good",
        "title": f"Fastest service: {fast['org_name']} at {fast['avg']:.0f} min",
        "detail": (f"The shortest average wait in your scope over the last three months, against {overall:.0f} minutes "
                   f"overall. A candidate for sharing its queue practice."),
        "metric": "avg_wait_minutes", "org_code": fast["org_code"], "org_name": fast["org_name"], "level": "OFFICE",
        "value": round(fast["avg"], 1), "baseline": round(overall, 1),
        "change_pct": round((fast["avg"] / overall - 1) * 100, 1), "score": 1.0})
    # No-show outlier
    ns = [r for r in rows if (r["tickets"] or 0) >= MIN_TICKETS_NO_SHOW]
    if len(ns) >= 3:
        rate_all = sum(float(r["no_shows"]) for r in ns) / sum(float(r["tickets"]) for r in ns)
        worst = max(ns, key=lambda r: float(r["no_shows"]) / float(r["tickets"]))
        rate = float(worst["no_shows"]) / float(worst["tickets"])
        if rate_all and rate >= 1.5 * rate_all:
            out.append({
                "kind": "no_show", "severity": "warning",
                "title": f"No-shows at {worst['org_name']}: {rate * 100:.0f}% of tickets",
                "detail": (f"{rate * 100:.0f}% of queue tickets were not answered, against {rate_all * 100:.0f}% across your "
                           f"scope. SMS reminders or appointment slots could free capacity."),
                "metric": "no_show_rate", "org_code": worst["org_code"], "org_name": worst["org_name"], "level": "OFFICE",
                "value": round(rate * 100, 1), "baseline": round(rate_all * 100, 1),
                "change_pct": round((rate / rate_all - 1) * 100, 1), "score": rate / rate_all})
    return out


def _backlog(conn) -> list[dict]:
    snap = conn.execute("SELECT max(snapshot_month) AS m FROM mart_ops.backlog_monthly").fetchone()["m"]
    if snap is None:
        return []
    top = conn.execute("""
        SELECT org_code, max(org_name) AS org_name, sum(backlog_open) AS open, sum(backlog_over_target) AS over,
               max(oldest_open_days) AS oldest
        FROM mart_ops.backlog_monthly WHERE snapshot_month = %s
        GROUP BY 1 HAVING sum(backlog_over_target) >= 5 ORDER BY over DESC LIMIT 1""", (snap,)).fetchone()
    trend = conn.execute("""
        SELECT snapshot_month, sum(backlog_open) AS open, sum(backlog_over_target) AS over
        FROM mart_ops.backlog_monthly WHERE snapshot_month > %s::date - interval '13 months'
        GROUP BY 1 ORDER BY 1""", (snap,)).fetchall()
    out = []
    if top:
        share = float(top["over"]) / float(top["open"]) if top["open"] else 0
        out.append({
            "kind": "backlog", "severity": "critical" if share >= 0.5 else "warning",
            "title": f"{top['org_name']}: {int(top['over'])} applications past the service charter",
            "detail": (f"At the end of {snap:%B %Y}, {int(top['over'])} of its {int(top['open'])} open applications "
                       f"({share * 100:.0f}%) were older than the charter target; the oldest has waited "
                       f"{float(top['oldest'] or 0):.0f} days."),
            "metric": "backlog_over_target", "org_code": top["org_code"], "org_name": top["org_name"], "level": "OFFICE",
            "value": float(top["over"]), "baseline": float(top["open"]), "change_pct": None, "score": 3 + share,
            "series": [{"x": r["snapshot_month"].isoformat(), "y": float(r["over"])} for r in trend]})
    if len(trend) >= 4:
        now, before = float(trend[-1]["open"]), float(trend[-4]["open"])
        ch = _pct(now, before)
        if ch is not None and abs(ch) >= 15 and max(now, before) >= 20:
            out.append({
                "kind": "backlog", "severity": "warning" if ch > 0 else "good",
                "title": f"Work in progress {'grew' if ch > 0 else 'shrank'} {abs(ch):.0f}% in three months",
                "detail": f"{_fmt(now)} applications open at the latest month end, against {_fmt(before)} three months earlier.",
                "metric": "backlog_open", "org_code": None, "org_name": "All service points in scope", "level": "SCOPE",
                "value": now, "baseline": before, "change_pct": ch, "score": abs(ch) / 20,
                "series": [{"x": r["snapshot_month"].isoformat(), "y": float(r["open"])} for r in trend]})
    return out


def _transit(conn, last: date) -> list[dict]:
    rows = conn.execute("""
        SELECT org_code, max(org_name) AS org_name, max(country_name) AS country,
               sum(received) AS received, sum(avg_transit_days * received) AS transit_sum
        FROM mart_network.mission_dispatch_monthly
        WHERE month_start BETWEEN %s AND %s AND avg_transit_days IS NOT NULL
        GROUP BY 1""", (_months_back(last, 5), last)).fetchall()
    rows = [r for r in rows if (r["received"] or 0) >= MIN_TRANSIT_RECEIVED]
    if len(rows) < 3:
        return []
    overall = sum(float(r["transit_sum"]) for r in rows) / sum(float(r["received"]) for r in rows)
    slow = max(rows, key=lambda r: float(r["transit_sum"]) / float(r["received"]))
    avg = float(slow["transit_sum"]) / float(slow["received"])
    if avg < 1.3 * overall:
        return []
    return [{
        "kind": "transit", "severity": "warning",
        "title": f"Diplomatic bag to {slow['org_name']} takes {avg:.0f} days",
        "detail": (f"Passports printed in Kigali reached {slow['org_name']} ({slow['country']}) in {avg:.1f} days on average "
                   f"over six months, against {overall:.1f} days across the network. Diaspora applicants there wait longest."),
        "metric": "avg_transit_days", "org_code": slow["org_code"], "org_name": slow["org_name"], "level": "OFFICE",
        "value": round(avg, 1), "baseline": round(overall, 1), "change_pct": round((avg / overall - 1) * 100, 1),
        "score": avg / overall}]


def _peak(conn) -> list[dict]:
    r = conn.execute("""
        SELECT day_of_week, hour_of_day, sum(avg_tickets_per_day) AS load,
               (SELECT sum(avg_tickets_per_day) FROM mart_network.office_hourly_load) AS total
        FROM mart_network.office_hourly_load GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 1""").fetchone()
    if not r or not r["total"]:
        return []
    share = float(r["load"]) / float(r["total"]) * 100
    return [{
        "kind": "peak", "severity": "info",
        "title": f"Peak demand: {DAYS[r['day_of_week'] - 1]}s at {r['hour_of_day']:02d}:00",
        "detail": (f"The single busiest hour of the week across your service points ({share:.1f}% of weekly footfall in "
                   f"one hour). Rostering more counters then shortens every queue that follows."),
        "metric": "tickets", "org_code": None, "org_name": "All service points in scope", "level": "SCOPE",
        "value": round(float(r["load"]), 1), "baseline": None, "change_pct": None, "score": 0.5}]


def generate(conn: psycopg.Connection, limit: int = 12) -> dict:
    last = horizon(conn)
    if last is None:
        return {"as_of": None, "insights": []}
    nodes = _series(conn, last)
    found = (_backlog(conn) + _anomalies(nodes, last) + _waits(conn, last) + _transit(conn, last)
             + _trends(nodes, last) + _peak(conn))
    found.sort(key=lambda x: (SEVERITY_ORDER[x["severity"]], -x.get("score", 0)))
    for i, f in enumerate(found):
        f["id"] = f"{f['kind']}:{f.get('org_code') or 'scope'}:{f['metric']}:{i}"
        f["score"] = round(float(f.get("score", 0)), 2) if not math.isnan(float(f.get("score", 0))) else 0
        f.setdefault("series", [])
        f.pop("direction", None)
    return {"as_of": last, "method": "explainable statistics on scoped aggregates (no ML model, no external service)",
            "insights": found[:limit]}
