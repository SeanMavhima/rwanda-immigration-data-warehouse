"""Data quality engine.

Rules live in ``ops.dq_rule`` (database/warehouse/085_governance_seed_dq_rules.sql), so
stewards can tune thresholds and enable or disable rules without a code change. Each
rule's SQL returns ``(total_count, failed_count)``. The engine records pass % and
pass/fail in ``ops.dq_result``. A rule whose SQL errors is recorded as failed with the
error message. It never aborts the run.

A *quality gate* can stop publication: if any ``error``-severity rule fails, the
orchestrator does not refresh the marts (see orchestration/runner.py).
"""
from __future__ import annotations

from dataclasses import dataclass

import psycopg


@dataclass
class RuleOutcome:
    rule_code: str
    dimension: str
    severity: str
    total: int
    failed: int
    pass_pct: float
    passed: bool
    error: str | None = None


def run_rules(conn: psycopg.Connection, run_id: int | None) -> list[RuleOutcome]:
    rules = conn.execute("""SELECT rule_code, dq_dimension, severity, threshold_pct, check_sql
                            FROM ops.dq_rule WHERE is_active ORDER BY rule_code""").fetchall()
    outcomes: list[RuleOutcome] = []
    for code, dim, severity, threshold, check_sql in rules:
        error = None
        try:
            with conn.transaction():
                total, failed = conn.execute(check_sql).fetchone()
            total, failed = int(total or 0), int(failed or 0)
            pass_pct = 100.0 if total == 0 else round(100.0 * (total - failed) / total, 2)
            passed = pass_pct >= float(threshold)
        except psycopg.Error as exc:            # recorded, never fatal
            total = failed = 0
            pass_pct, passed, error = 0.0, False, str(exc).strip()[:500]
        conn.execute("""INSERT INTO ops.dq_result (run_id, rule_code, total_count, failed_count, pass_pct, passed, error_message)
                        VALUES (%s, %s, %s, %s, %s, %s, %s)""", (run_id, code, total, failed, pass_pct, passed, error))
        outcomes.append(RuleOutcome(code, dim, severity, total, failed, pass_pct, passed, error))
    return outcomes


def gate_failures(outcomes: list[RuleOutcome]) -> list[RuleOutcome]:
    return [o for o in outcomes if o.severity == "error" and not o.passed]
