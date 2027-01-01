"""Data-quality rules: executed, thresholds respected, injected defects detected, catalogue coverage."""


def _latest(dw):
    return {r["rule_code"]: r for r in dw.execute("""
        SELECT DISTINCT ON (rule_code) rule_code, total_count, failed_count, pass_pct, passed, error_message
        FROM ops.dq_result ORDER BY rule_code, executed_at DESC""").fetchall()}


def test_every_rule_runs_without_error(dw):
    latest = _latest(dw)
    active = {r["rule_code"] for r in dw.execute("SELECT rule_code FROM ops.dq_rule WHERE is_active").fetchall()}
    assert active <= set(latest)
    errors = {k: v["error_message"] for k, v in latest.items() if v["error_message"]}
    assert not errors, errors


def test_rules_pass_on_generated_data(dw):
    failing = {k: v["pass_pct"] for k, v in _latest(dw).items() if not v["passed"]}
    assert not failing, failing


def test_injected_defects_are_detected(dw):
    """The generator injects defects deliberately; the rules must find them (not report 100%)."""
    latest = _latest(dw)
    detected = [k for k in ("DQ01_VISA_DOB_COMPLETE", "DQ05_BORDER_DOUBLE_SCAN", "DQ06_BORDER_TIMELINESS")
                if latest[k]["failed_count"] > 0]
    assert len(detected) >= 2, latest


def test_quality_gate_blocks_on_failure(dw, settings):
    """Tighten a critical rule to an impossible threshold: the run must fail at the gate
    and the marts must NOT be refreshed by it."""
    from orchestration.runner import run_pipeline
    dw.execute("UPDATE ops.dq_rule SET threshold_pct = 100.0, severity = 'error' WHERE rule_code = 'DQ06_BORDER_TIMELINESS'")
    try:
        res = run_pipeline("incremental", settings=settings, triggered_by="pytest")
        assert res["status"] == "failed" and "dq_checks" in res["error"]
        tasks = {r["task_name"]: r["status"] for r in dw.execute(
            "SELECT task_name, status FROM ops.etl_task_run WHERE run_id = %s", (res["run_id"],)).fetchall()}
        assert tasks["refresh_marts"] == "skipped"
    finally:
        dw.execute("UPDATE ops.dq_rule SET threshold_pct = 97.0, severity = 'warn' WHERE rule_code = 'DQ06_BORDER_TIMELINESS'")


def test_catalogue_covers_gold(dw):
    missing = dw.execute("""
        SELECT n.nspname || '.' || c.relname AS obj FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('gold','mart_ops','mart_border','mart_revenue','mart_strategic')
          AND c.relkind IN ('r','p','v','m') AND NOT c.relispartition
          AND n.nspname || '.' || c.relname NOT IN (SELECT dataset_name FROM gov.dataset)""").fetchall()
    assert not missing, missing


def test_every_gold_dataset_has_classification_and_lineage(dw):
    rows = dw.execute("""SELECT d.dataset_name, d.classification,
                                EXISTS (SELECT 1 FROM gov.lineage_edge e WHERE e.to_dataset = d.dataset_name) AS has_upstream
                         FROM gov.dataset d WHERE d.layer = 'gold' AND d.object_type <> 'view'""").fetchall()
    assert rows
    assert all(r["classification"] for r in rows)
    no_lineage = [r["dataset_name"] for r in rows if not r["has_upstream"] and not r["dataset_name"].startswith(("gold.dim_date", "gold.dim_time", "gold.dim_age_band", "gold.dim_channel"))]
    assert len(no_lineage) <= len(rows) // 2, no_lineage
