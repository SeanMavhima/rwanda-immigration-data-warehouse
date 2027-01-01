"""Database-enforced controls: RLS, column security, layer isolation, pseudonymisation, audit immutability."""
import re

import psycopg
import pytest
from psycopg.rows import dict_row

PII_COLUMN = re.compile(r"(passport_no|passport_number|doc_number|document_number|national_id|nid\b|email|phone|"
                        r"given_name|family_name|full_name|first_name|last_name|surname|address|biometric|officer)", re.I)


@pytest.fixture()
def api(settings, warehouse):
    with psycopg.connect(settings.api_dsn(), row_factory=dict_row) as c:
        yield c


def _as(c, role: str, scope: str):
    c.execute(f"SET ROLE {role}")
    c.execute("SELECT set_config('ridwip.org_scope', %s, false)", (scope,))


def test_no_pii_columns_in_gold_or_marts(dw):
    cols = dw.execute("""SELECT table_schema || '.' || table_name || '.' || column_name AS c FROM information_schema.columns
                         WHERE table_schema IN ('gold','mart_ops','mart_border','mart_revenue','mart_strategic','semantic')""").fetchall()
    leaked = [r["c"] for r in cols if PII_COLUMN.search(r["c"].split(".")[-1])]
    assert not leaked, leaked


def test_no_raw_document_numbers_in_silver(dw):
    """Silver keeps tokens, never raw document or national-ID numbers (fictional prefixes ZX/F9 and 99)."""
    cols = dw.execute("""SELECT table_name, column_name FROM information_schema.columns
                         WHERE table_schema = 'silver' AND data_type IN ('text','character varying','character')""").fetchall()
    for r in cols:
        n = dw.execute(f'SELECT count(*) FROM silver."{r["table_name"]}" WHERE "{r["column_name"]}" ~ \'^((ZX|F9)[0-9]{{6,}}|99[0-9]{{14}})$\'').fetchone()["count"]
        assert n == 0, f"raw document number in silver.{r['table_name']}.{r['column_name']}"


def test_rls_limits_rows_to_org_scope(api):
    _as(api, "ridwip_analyst", "RBG,RBP")
    posts = {r["post_code"] for r in api.execute("""SELECT DISTINCT p.post_code FROM gold.fact_border_movement f
                                                     JOIN gold.dim_border_post p USING (border_post_sk)""").fetchall()}
    assert posts and posts <= {"RBG", "RBP"}
    _as(api, "ridwip_analyst", "ALL")
    assert len({r["post_code"] for r in api.execute("""SELECT DISTINCT p.post_code FROM gold.fact_border_movement f
                                                     JOIN gold.dim_border_post p USING (border_post_sk)""").fetchall()}) > 2


def test_rls_fails_closed_without_scope(api):
    api.execute("SET ROLE ridwip_analyst")
    assert api.execute("SELECT count(*) FROM gold.fact_border_movement").fetchone()["count"] == 0
    assert api.execute("SELECT count(*) FROM mart_border.movement_daily").fetchone()["count"] == 0


def test_query_role_cannot_read_person_keys(api):
    _as(api, "ridwip_query_ro", "ALL")
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        api.execute("SELECT person_sk FROM gold.fact_border_movement LIMIT 1")


def test_analyst_cannot_read_person_pid(api):
    _as(api, "ridwip_analyst", "ALL")
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        api.execute("SELECT person_pid FROM gold.dim_person LIMIT 1")


def test_viewer_reads_marts_only(api):
    _as(api, "ridwip_viewer", "ALL")
    api.execute("SELECT count(*) FROM mart_ops.application_monthly")
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        api.execute("SELECT 1 FROM gold.fact_application LIMIT 1")


@pytest.mark.parametrize("obj", ["silver.person", "silver.person_xref", "bronze.visa_applicant", "silver.identity_token"])
def test_analyst_cannot_read_silver_or_bronze(api, obj):
    _as(api, "ridwip_analyst", "ALL")
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        api.execute(f"SELECT 1 FROM {obj} LIMIT 1")


def test_api_login_role_has_no_direct_data_access(api):
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        api.execute("SELECT 1 FROM gold.fact_application LIMIT 1")


def test_etl_cannot_update_bronze(settings, warehouse):
    with psycopg.connect(settings.etl_dsn()) as c:
        with pytest.raises(psycopg.errors.InsufficientPrivilege):
            c.execute("UPDATE bronze.border_crossing SET payload = '{}'::jsonb")


def test_tokenisation_fails_closed_without_pepper(settings, warehouse):
    with psycopg.connect(settings.super_dsn(settings.dw_db)) as c:
        with pytest.raises(psycopg.Error):
            c.execute("SELECT silver.tok('X')").fetchone()


def test_audit_log_is_append_only(dw):
    for stmt in ("UPDATE audit.event SET actor = 'x' WHERE event_id = 1", "DELETE FROM audit.event WHERE event_id = 1"):
        with pytest.raises(psycopg.Error):
            dw.execute(stmt)


def test_audit_chain_detects_tampering(dw):
    assert dw.execute("SELECT is_valid FROM audit.verify_chain()").fetchone()["is_valid"]
    orig = dw.execute("SELECT event_id, actor FROM audit.event ORDER BY event_id LIMIT 1").fetchone()
    # Simulate a privileged attacker who bypasses the triggers (superuser only).
    dw.execute("ALTER TABLE audit.event DISABLE TRIGGER USER")
    try:
        dw.execute("UPDATE audit.event SET actor = 'mallory' WHERE event_id = %s", (orig["event_id"],))
        v = dw.execute("SELECT * FROM audit.verify_chain()").fetchone()
        assert not v["is_valid"] and v["first_broken_event"] == orig["event_id"]
        dw.execute("UPDATE audit.event SET actor = %s WHERE event_id = %s", (orig["actor"], orig["event_id"]))
    finally:
        dw.execute("ALTER TABLE audit.event ENABLE TRIGGER USER")
    assert dw.execute("SELECT is_valid FROM audit.verify_chain()").fetchone()["is_valid"]


def test_small_cells_suppressed(dw):
    bad = dw.execute("""SELECT count(*) FROM mart_border.movement_by_nationality
                        WHERE movements IS NOT NULL AND movements < 10""").fetchone()["count"]
    assert bad == 0
