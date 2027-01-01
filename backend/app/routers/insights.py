"""Command-centre overview and automatic insights.

Scope-safe: headline figures are sums of the OFFICE level of the scoped cube, so a scoped
user sees the totals of their own subtree only. Platform statistics come from governance
and operations metadata; a role without access to a section gets null for that section
rather than an error.
"""
from __future__ import annotations

from datetime import date

from fastapi import APIRouter, Depends

from app.db import scoped_conn
from app.security.auth import Principal, require
from app.services import insights as engine

router = APIRouter(prefix="/insights", tags=["insights"])

SUMS = ["received", "decided", "approved", "processing_days_sum", "within_target", "fees_usd", "tickets", "served",
        "no_shows", "wait_minutes_sum", "waits_measured", "consular_requests", "consular_completed",
        "consular_fees_usd", "passports_dispatched", "passports_received", "passports_collected", "transit_days_sum",
        "entries", "exits"]


def _conn(user: Principal):
    return scoped_conn(user.db_role, list(user.org_scope))


def _months_back(m: date, n: int) -> date:
    y, mo = divmod((m.year * 12 + m.month - 1) - n, 12)
    return date(y, mo + 1, 1)


def _headline(rows: list[dict]) -> dict:
    t = {k: sum(float(r[k] or 0) for r in rows) for k in SUMS}
    div = lambda a, b: round(a / b, 2) if b else None  # noqa: E731
    return {
        "applications": t["received"], "decided": t["decided"],
        "approval_rate": div(100 * t["approved"], t["decided"]),
        "avg_processing_days": div(t["processing_days_sum"], t["decided"]),
        "pct_within_target": div(100 * t["within_target"], t["decided"]),
        "office_visits": t["tickets"], "avg_wait_minutes": div(t["wait_minutes_sum"], t["waits_measured"]),
        "no_show_rate": div(100 * t["no_shows"], t["tickets"]),
        "consular_requests": t["consular_requests"], "consular_completion": div(100 * t["consular_completed"], t["consular_requests"]),
        "passports_dispatched": t["passports_dispatched"], "passports_collected": t["passports_collected"],
        "avg_transit_days": div(t["transit_days_sum"], t["passports_received"]),
        "border_entries": t["entries"], "border_exits": t["exits"], "border_movements": t["entries"] + t["exits"],
        "fees_usd": round(t["fees_usd"] + t["consular_fees_usd"], 2),
    }


@router.get("")
def insights(limit: int = 12, user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        return engine.generate(c, limit=min(max(limit, 1), 30))


@router.get("/overview")
def overview(user: Principal = Depends(require("dashboard:view"))):
    with _conn(user) as c:
        last = engine.horizon(c)
        if last is None:
            return {"as_of": None}
        cols = ", ".join(f"sum({k}) AS {k}" for k in SUMS)
        monthly = c.execute(f"""SELECT month_start, {cols} FROM mart_network.network_cube
                                WHERE org_level = 'OFFICE' AND service_code = '*' AND month_start BETWEEN %s AND %s
                                GROUP BY 1 ORDER BY 1""", (_months_back(last, 23), last)).fetchall()
        cur = [r for r in monthly if r["month_start"] > _months_back(last, 12)]
        prev = [r for r in monthly if r["month_start"] <= _months_back(last, 12)]
        h_now, h_prev = _headline(cur), _headline(prev)
        delta = {k: (round(100 * (v - h_prev[k]) / h_prev[k], 1) if isinstance(v, (int, float)) and h_prev.get(k) else None)
                 for k, v in h_now.items()}
        series = [{"month": r["month_start"].isoformat(), "applications": float(r["received"] or 0),
                   "office_visits": float(r["tickets"] or 0), "consular_requests": float(r["consular_requests"] or 0),
                   "border_movements": float((r["entries"] or 0) + (r["exits"] or 0)),
                   "passports_dispatched": float(r["passports_dispatched"] or 0)} for r in monthly]
        by_network = c.execute("""SELECT network_code, max(network_name) AS network_name, count(DISTINCT org_code) AS points,
                                         sum(received) AS applications, sum(tickets) AS office_visits,
                                         sum(consular_requests) AS consular_requests, sum(entries) + sum(exits) AS border_movements
                                  FROM mart_network.network_cube
                                  WHERE org_level = 'OFFICE' AND service_code = '*' AND month_start > %s
                                  GROUP BY 1 ORDER BY 1""", (_months_back(last, 12),)).fetchall()
        # Honorary consulates are reference data (no DGIE system): counted separately, not as service points.
        net = c.execute("""SELECT count(*) FILTER (WHERE level_num >= 4 AND is_active AND org_type <> 'HONORARY_CONSULATE') AS service_points,
                                  count(*) FILTER (WHERE org_type = 'DISTRICT_OFFICE') AS district_offices,
                                  count(*) FILTER (WHERE org_type = 'BORDER_POST' AND operational_status = 'OPERATIONAL') AS entry_points,
                                  count(*) FILTER (WHERE org_type IN ('MISSION','CONSULATE') AND is_active) AS missions,
                                  count(*) FILTER (WHERE org_type = 'HONORARY_CONSULATE' AND is_active) AS honorary_consulates,
                                  (SELECT count(DISTINCT country_iso3) FROM mart_network.mission_accreditation
                                    WHERE current_date BETWEEN valid_from AND valid_to) AS countries_served,
                                  count(DISTINCT timezone) FILTER (WHERE level_num >= 4 AND org_type <> 'HONORARY_CONSULATE') AS time_zones,
                                  count(DISTINCT currency) FILTER (WHERE level_num >= 4 AND org_type <> 'HONORARY_CONSULATE') AS currencies
                           FROM mart_network.office_directory""").fetchone()
        platform: dict = {}
        sections = {
            "sources": "SELECT count(*) AS n FROM gov.data_source",
            "datasets": "SELECT count(*) AS n FROM gov.dataset",
            "lineage_edges": "SELECT count(*) AS n FROM gov.lineage_edge",
            "glossary_terms": "SELECT count(*) AS n FROM gov.glossary_term",
            "metrics": "SELECT count(*) AS n FROM semantic.metric",
            "dq_rules": "SELECT count(*) AS n FROM ops.dq_rule WHERE is_active",
        }
        for key, q in sections.items():
            try:
                with c.transaction():
                    platform[key] = c.execute(q).fetchone()["n"]
            except Exception:                                   # role cannot read that catalogue
                platform[key] = None
        try:
            with c.transaction():
                platform["facts_by_type"] = c.execute(
                    "SELECT fact_type, count(*) AS n FROM gov.fact_registry GROUP BY 1 ORDER BY 2 DESC").fetchall()
        except Exception:
            platform["facts_by_type"] = None
        try:
            with c.transaction():
                dq = c.execute("""WITH l AS (SELECT DISTINCT ON (rule_code) pass_pct, passed FROM ops.dq_result
                                             ORDER BY rule_code, executed_at DESC)
                                  SELECT round(avg(pass_pct), 2) AS score, count(*) FILTER (WHERE passed) AS passed,
                                         count(*) AS total FROM l""").fetchone()
                rec = c.execute("""SELECT count(*) FILTER (WHERE status = 'match') AS matched, count(*) AS total
                                   FROM ops.reconciliation WHERE run_id = (SELECT max(run_id) FROM ops.reconciliation)""").fetchone()
                run = c.execute("""SELECT run_id, mode, status, started_at, finished_at,
                                          round(extract(epoch FROM finished_at - started_at)::numeric, 1) AS seconds
                                   FROM ops.etl_run WHERE status = 'succeeded' ORDER BY run_id DESC LIMIT 1""").fetchone()
                platform["quality"] = {"score": dq["score"], "rules_passed": dq["passed"], "rules": dq["total"],
                                       "entities_reconciled": rec["matched"], "entities": rec["total"]}
                platform["last_run"] = run
        except Exception:
            platform["quality"], platform["last_run"] = None, None
        try:
            with c.transaction():
                platform["gold_rows"] = c.execute("""SELECT coalesce(sum(greatest(c.reltuples, 0)), 0)::bigint AS n
                    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                    WHERE n.nspname = 'gold' AND c.relkind = 'r' AND c.relname LIKE 'fact\\_%'""").fetchone()["n"]
        except Exception:
            platform["gold_rows"] = None
    return {"as_of": last, "window": "last 12 months", "scope": list(user.org_scope), "headline": h_now, "delta_pct": delta,
            "series": series, "by_network": by_network, "network": net, "platform": platform}
