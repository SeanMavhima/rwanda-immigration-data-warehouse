from fastapi import APIRouter, Depends

from app.db import scoped_conn
from app.security.auth import Principal, require

router = APIRouter(prefix="/dq", tags=["data-quality"])


@router.get("/summary")
def summary(user: Principal = Depends(require("dq:view"))):
    with scoped_conn(user.db_role, list(user.org_scope)) as c:
        latest = c.execute("""
            SELECT DISTINCT ON (r.rule_code) r.rule_code, r.dq_dimension, r.layer, r.target_table, r.description,
                   r.threshold_pct, r.severity, r.owner_role, d.total_count, d.failed_count, d.pass_pct, d.passed,
                   d.executed_at, d.error_message, d.run_id
            FROM ops.dq_rule r LEFT JOIN ops.dq_result d ON d.rule_code = r.rule_code
            WHERE r.is_active ORDER BY r.rule_code, d.executed_at DESC NULLS LAST""").fetchall()
        by_dim = c.execute("""
            WITH l AS (SELECT DISTINCT ON (d.rule_code) d.*, r.dq_dimension FROM ops.dq_result d
                       JOIN ops.dq_rule r USING (rule_code) ORDER BY d.rule_code, d.executed_at DESC)
            SELECT dq_dimension, round(avg(pass_pct), 2) AS avg_pass_pct, count(*) AS rules,
                   count(*) FILTER (WHERE passed) AS rules_passed FROM l GROUP BY 1 ORDER BY 1""").fetchall()
        trend = c.execute("""
            SELECT d.run_id, min(d.executed_at) AS executed_at, round(avg(d.pass_pct), 2) AS avg_pass_pct,
                   count(*) FILTER (WHERE NOT d.passed) AS failed_rules
            FROM ops.dq_result d GROUP BY d.run_id ORDER BY d.run_id DESC LIMIT 30""").fetchall()
        quarantine = c.execute("SELECT count(*) AS n FROM ops.dq_rule").fetchone()
    overall = round(sum(float(r["pass_pct"] or 0) for r in latest) / len(latest), 2) if latest else None
    return {"overall_score": overall, "rules": latest, "by_dimension": by_dim, "trend": list(reversed(trend)),
            "active_rules": quarantine["n"]}


@router.get("/rules/{rule_code}/history")
def history(rule_code: str, user: Principal = Depends(require("dq:view"))):
    with scoped_conn(user.db_role, list(user.org_scope)) as c:
        return c.execute("""SELECT run_id, executed_at, total_count, failed_count, pass_pct, passed, error_message
                            FROM ops.dq_result WHERE rule_code = %s ORDER BY executed_at DESC LIMIT 100""",
                         (rule_code,)).fetchall()
