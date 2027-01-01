"""Retention (LR-05): ops.apply_retention() removes only SUPERSEDED Bronze versions older than
RAW-90D. The latest version of every record survives however old it is, and recent versions are kept."""
from __future__ import annotations

import psycopg

PKS = ("RET-TEST-A", "RET-TEST-B", "RET-TEST-C")


def test_retention_purges_only_old_superseded_versions(dw, settings):
    run_id = dw.execute("SELECT max(run_id) AS r FROM ops.etl_run").fetchone()["r"]
    rows = [  # (source_pk, record_hash, age_days)
        ("RET-TEST-A", "a" * 32, 200), ("RET-TEST-A", "b" * 32, 150),   # old superseded + old latest
        ("RET-TEST-B", "c" * 32, 120),                                   # single old version
        ("RET-TEST-C", "d" * 32, 30), ("RET-TEST-C", "e" * 32, 10),     # recent superseded + latest
    ]
    try:
        for pk, h, age in rows:
            dw.execute("""INSERT INTO bronze.visa_applicant (etl_run_id, source_system, source_pk, record_hash, payload, ingested_at)
                          VALUES (%s, 'visa_sys', %s, %s, '{}'::jsonb, now() - make_interval(days => %s))""", (run_id, pk, h, age))
        # Executed as the ETL service account, the only role granted EXECUTE.
        with psycopg.connect(settings.etl_dsn(), autocommit=True) as etl:
            deleted = dict(etl.execute("SELECT entity, deleted FROM ops.apply_retention()").fetchall())
        assert deleted["visa_applicant"] == 1
        left = {(r["source_pk"], r["record_hash"]) for r in dw.execute(
            "SELECT source_pk, record_hash FROM bronze.visa_applicant WHERE source_pk = ANY(%s)", (list(PKS),))}
        assert left == {("RET-TEST-A", "b" * 32), ("RET-TEST-B", "c" * 32),
                        ("RET-TEST-C", "d" * 32), ("RET-TEST-C", "e" * 32)}
    finally:
        dw.execute("DELETE FROM bronze.visa_applicant WHERE source_pk = ANY(%s)", (list(PKS),))


def test_retention_is_not_executable_by_business_roles(dw):
    for role in ("ridwip_analyst", "ridwip_viewer", "ridwip_steward", "ridwip_query_ro"):
        ok = dw.execute("SELECT has_function_privilege(%s, 'ops.apply_retention()', 'EXECUTE') AS ok", (role,)).fetchone()["ok"]
        assert not ok, role
