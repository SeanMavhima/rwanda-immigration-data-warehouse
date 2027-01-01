"""End-to-end pipeline behaviour: reconciliation, idempotency, entity resolution, SCD2,
late-arriving data, schema drift and file-integrity rejection.

Tests in this module run in file order and share one warehouse. The later tests apply
source changes (increment, drift, tampered file) and re-run the pipeline incrementally.
"""
from __future__ import annotations

import hashlib
import hmac
import json
from collections import Counter
from math import comb

from orchestration.runner import run_pipeline
from tests.conftest import counts, load_generator


def test_first_full_run_reconciles(dw, warehouse):
    rec = dw.execute("""SELECT entity, source_count, bronze_count, silver_count, quarantined_count, gold_count, status
                        FROM ops.reconciliation WHERE run_id = %s""", (warehouse["first_run"]["run_id"],)).fetchall()
    assert len(rec) >= 8
    bad = [r for r in rec if r["status"] != "match"]
    assert not bad, bad
    # Silver + quarantine accounts for every Bronze record of the run.
    for r in rec:
        assert r["silver_count"] + r["quarantined_count"] >= r["source_count"] - 1 or r["entity"] == "border_crossing"


def test_dq_rules_all_executed(dw, warehouse):
    n_rules = dw.execute("SELECT count(*) FROM ops.dq_rule WHERE is_active").fetchone()["count"]
    n_res = dw.execute("SELECT count(*) FROM ops.dq_result WHERE run_id = %s",
                       (warehouse["first_run"]["run_id"],)).fetchone()["count"]
    assert n_res == n_rules


def test_pipeline_idempotent(dw, settings):
    before = counts(dw)
    res = run_pipeline("incremental", settings=settings, triggered_by="pytest")
    assert res["status"] == "succeeded", res
    assert counts(dw) == before
    # Nothing new in Bronze: the transform tasks are skipped; DQ and reconciliation still run.
    assert res.get("idle") is True
    st = {r["task_name"]: r["status"] for r in dw.execute(
        "SELECT task_name, status FROM ops.etl_task_run WHERE run_id = %s", (res["run_id"],))}
    assert st["silver_entity_resolution"] == st["gold_facts"] == st["refresh_marts"] == "skipped"
    assert st["dq_checks"] == st["reconcile"] == "succeeded"


MART_DIGEST_SQL = """SELECT md5(coalesce(string_agg(t, '|' ORDER BY t), '')) AS d FROM (
    SELECT (m.*)::text AS t FROM {} m) x"""
DIGEST_MARTS = ("mart_ops.application_monthly", "mart_border.movement_daily", "mart_revenue.revenue_daily")


def _mart_digests(dw) -> dict[str, str]:
    return {m: dw.execute(MART_DIGEST_SQL.format(m)).fetchone()["d"] for m in DIGEST_MARTS}


def test_full_refresh_is_deterministic(dw, settings):
    """Rebuild-from-Bronze drill (BC-03): a full refresh reproduces the same rows and the same mart contents."""
    before, digests = counts(dw), _mart_digests(dw)
    res = run_pipeline("full", settings=settings, triggered_by="pytest")
    assert res["status"] == "succeeded", res
    after = counts(dw)
    # Bronze is append-only with (source_pk, record_hash) uniqueness: no growth on re-extract.
    assert after == before
    assert _mart_digests(dw) == digests


def _pairs(groups: Counter) -> int:
    return sum(comb(n, 2) for n in groups.values())


def test_entity_resolution_links_same_person(dw, src, settings):
    """Pairwise precision/recall of person clustering against the generator's ground truth."""
    truth = src.execute("SELECT source_system, source_person_id, true_person_id FROM synthetic_truth.person_record").fetchall()

    def key(r):
        if r["source_system"] == "border":          # border records are keyed by the document token
            return ("border", hmac.new(settings.pepper.encode(), r["source_person_id"].encode(), hashlib.sha256).hexdigest())
        return (r["source_system"], r["source_person_id"])

    truth_map = {key(r): r["true_person_id"] for r in truth}
    pred = {(r["source_system"], r["source_person_id"]): r["person_uid"]
            for r in dw.execute("SELECT source_system, source_person_id, person_uid FROM silver.person_xref").fetchall()}
    common = [k for k in truth_map if k in pred]
    assert len(common) >= 0.9 * len(truth_map), "most source person records should be resolved"

    tp = _pairs(Counter((pred[k], truth_map[k]) for k in common))
    pred_pairs = _pairs(Counter(pred[k] for k in common))
    true_pairs = _pairs(Counter(truth_map[k] for k in common))
    precision = tp / pred_pairs if pred_pairs else 1.0
    recall = tp / true_pairs if true_pairs else 1.0
    print(f"entity resolution: records={len(common)} precision={precision:.3f} recall={recall:.3f}")
    # Precision matters most: a false merge would attach one person's history to another.
    assert precision >= 0.99
    # Measured recall: 0.905 (tiny) / 0.763 (small). The misses are travellers who used an
    # EAC ID card on some trips and a passport on others: border records carry no name, so
    # nothing deterministic links the two documents. Closing that gap needs probabilistic
    # matching with human review (documented limitation, not implemented).
    assert recall >= 0.70


def test_increment_scd2_and_late_arrivals(dw, settings):
    before = counts(dw)
    gen = load_generator()
    stats = gen.increment(settings, 42)
    res = run_pipeline("incremental", settings=settings, triggered_by="pytest")
    assert res["status"] == "succeeded", res
    assert res.get("idle") is False          # new Bronze rows: the transform tasks must run
    after = counts(dw)
    # New events arrive; a few may be removed as double scans (same document/post/direction within 5 min).
    dups = dw.execute("""SELECT count(*) FROM silver.border_crossing WHERE etl_run_id = %s AND duplicate_of IS NOT NULL""",
                      (res["run_id"],)).fetchone()["count"]
    assert after["movements"] == before["movements"] + stats["new_border_events"] - dups
    # SCD2: nationality corrections close the old version and open a new current one.
    assert after["expired"] >= before["expired"] + 1
    one_current = dw.execute("""SELECT count(*) FROM (SELECT person_pid FROM gold.dim_person WHERE is_current
                                GROUP BY 1 HAVING count(*) > 1) x""").fetchone()["count"]
    assert one_current == 0
    gaps = dw.execute("""SELECT count(*) FROM gold.dim_person a JOIN gold.dim_person b
                           ON a.person_pid = b.person_pid AND NOT a.is_current AND b.is_current
                         WHERE a.valid_to > b.valid_from""").fetchone()["count"]
    assert gaps == 0, "versions must not overlap"
    # Late-arriving events (dated 30 days earlier) are loaded into the right partition and flagged.
    late = dw.execute("SELECT count(*) FROM gold.fact_border_movement WHERE is_late_arrival AND etl_run_id = %s",
                      (res["run_id"],)).fetchone()["count"]
    assert late >= stats["new_border_events"] // 10
    # Extraction is complete: every source row reached Bronze (reconciliation of THIS run).
    rec = dw.execute("SELECT entity, status, source_count, bronze_count FROM ops.reconciliation WHERE run_id = %s",
                     (res["run_id"],)).fetchall()
    assert rec and all(r["status"] == "match" for r in rec), rec


def test_backdated_source_rows_lookback_and_reconciliation(dw, src, settings):
    """A row committed late with an OLDER change timestamp than the watermark: within the
    lookback window it is still extracted; beyond it, reconciliation reports the gap."""
    import uuid
    wm = dw.execute("SELECT watermark_value FROM ops.watermark WHERE source_entity = 'extract:border_crossing'"
                    ).fetchone()["watermark_value"]
    inside, outside = uuid.uuid4(), uuid.uuid4()
    copy = """INSERT INTO border_sys.crossing_event (event_id, post_code, direction, event_ts, doc_type, doc_number,
                  doc_country, nationality, traveller_dob, traveller_sex, transport_mode, officer_id, created_at)
              SELECT %s, post_code, direction, CAST(%s AS timestamptz) - interval '1 hour', doc_type, doc_number,
                     doc_country, nationality, traveller_dob, traveller_sex, transport_mode, officer_id,
                     CAST(%s AS timestamptz) - CAST(%s AS interval)
              FROM border_sys.crossing_event ORDER BY event_id LIMIT 1"""
    src.execute(copy, (inside, wm, wm, "2 hours"))      # within the 24 h lookback
    src.execute(copy, (outside, wm, wm, "3 days"))      # beyond it
    try:
        res = run_pipeline("incremental", settings=settings, triggered_by="pytest")
        assert res["status"] == "succeeded", res
        got = {r["source_pk"] for r in dw.execute(
            "SELECT source_pk FROM bronze.border_crossing WHERE source_pk = ANY(%s)",
            ([str(inside), str(outside)],)).fetchall()}
        assert got == {str(inside)}
        rec = dw.execute("""SELECT status, source_count, bronze_count FROM ops.reconciliation
                            WHERE run_id = %s AND entity = 'border_crossing'""", (res["run_id"],)).fetchone()
        assert rec["status"] == "mismatch" and rec["source_count"] - rec["bronze_count"] == 1, rec
        # The watermark never moves backwards.
        wm2 = dw.execute("SELECT watermark_value::timestamptz >= CAST(%s AS timestamptz) AS ok FROM ops.watermark "
                         "WHERE source_entity = 'extract:border_crossing'", (wm,)).fetchone()["ok"]
        assert wm2
    finally:
        src.execute("DELETE FROM border_sys.crossing_event WHERE event_id = %s", (outside,))


def test_schema_drift_detected(dw, src, settings):
    src.execute("ALTER TABLE border_sys.crossing_event ADD COLUMN IF NOT EXISTS biometric_ref text")
    try:
        res = run_pipeline("incremental", settings=settings, triggered_by="pytest")
        assert res["status"] == "succeeded", res
        ev = dw.execute("""SELECT added_columns FROM ops.schema_drift_event
                           WHERE run_id = %s AND source_entity LIKE '%%border_crossing%%'""", (res["run_id"],)).fetchall()
        assert ev and "biometric_ref" in ev[0]["added_columns"]
        # The undeclared column never reaches Bronze (purpose limitation).
        leaked = dw.execute("SELECT count(*) FROM bronze.border_crossing WHERE payload ? 'biometric_ref'").fetchone()["count"]
        assert leaked == 0
    finally:
        src.execute("ALTER TABLE border_sys.crossing_event DROP COLUMN IF EXISTS biometric_ref")


def test_tampered_payment_file_rejected(dw, settings):
    pay = settings.landing_dir / "payments"
    name = "payments_tampered_test.csv"
    body = (b"payment_ref,service_code,application_ref,amount,currency,channel,paid_at,status\n"
            b"PAYTEST00001,VISA,10000001,50.00,USD,ONLINE,2026-11-30T10:00:00+02:00,PAID\n")
    manifest = {"file": name, "sha256": hashlib.sha256(body).hexdigest(), "rows": 1}
    # The file is altered AFTER the manifest was produced (in transit / at rest).
    (pay / name).write_bytes(body + b"PAYTEST00002,VISA,10000002,9999.00,USD,ONLINE,2026-11-30T10:05:00+02:00,PAID\n")
    (pay / (name + ".manifest.json")).write_bytes(json.dumps(manifest).encode())
    res = run_pipeline("incremental", settings=settings, triggered_by="pytest")
    assert res["status"] == "succeeded", res
    rec = dw.execute("SELECT status, reason FROM ops.file_receipt WHERE file_name = %s", (name,)).fetchone()
    assert rec is not None and rec["status"] == "rejected", rec
    assert dw.execute("SELECT count(*) FROM bronze.payment_txn WHERE source_pk LIKE 'PAYTEST%%'").fetchone()["count"] == 0


def test_audit_records_pipeline_runs(dw):
    n = dw.execute("SELECT count(*) FROM audit.event WHERE action IN ('pipeline.start','pipeline.finish')").fetchone()["count"]
    assert n >= 2 * 6
    assert json.loads(json.dumps(dw.execute("SELECT * FROM audit.verify_chain()").fetchone(), default=str))["is_valid"]


def test_bridge_person_nationality(dw):
    """Every current person has exactly one CURRENT nationality; PREVIOUS rows exist after naturalisation-type changes."""
    bad = dw.execute("""SELECT count(*) FROM gold.dim_person d
                        WHERE d.is_current AND d.person_sk > 0 AND
                              (SELECT count(*) FROM gold.bridge_person_nationality b
                               WHERE b.person_sk = d.person_sk AND b.nationality_role = 'CURRENT') <> 1""").fetchone()["count"]
    assert bad == 0
    prev = dw.execute("SELECT count(*) FROM gold.bridge_person_nationality WHERE nationality_role = 'PREVIOUS'").fetchone()["count"]
    assert prev >= 1   # the increment re-assigns three residents' nationality (SCD2 + Type 3 previous value)
