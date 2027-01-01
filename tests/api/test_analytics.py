"""API: authentication, RBAC, organisational scope, query explorer controls and privacy of aggregates."""
import re

import pytest
from fastapi.testclient import TestClient

from app.security.crypto import totp
from app.seed_users import DEMO_PASSWORD, demo_secret

PERSON_FIELD = re.compile(r"(person|passport_no|doc_number|document_number|national_id|given|family|surname|email|phone|birth_date|dob)", re.I)


@pytest.fixture(scope="module")
def client(warehouse):
    from app.main import app
    with TestClient(app) as c:
        yield c


def login(client, user: str) -> dict:
    r = client.post("/api/auth/login", json={"username": user, "password": DEMO_PASSWORD, "otp": totp(demo_secret(user))})
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['access_token']}"}


@pytest.fixture(scope="module")
def analyst(client):
    return login(client, "analyst")


def test_login_requires_valid_otp(client):
    r = client.post("/api/auth/login", json={"username": "analyst", "password": DEMO_PASSWORD, "otp": "000000"})
    assert r.status_code == 401


def test_login_rejects_bad_password(client):
    r = client.post("/api/auth/login", json={"username": "viewer_does_not_exist", "password": "x" * 12, "otp": "123456"})
    assert r.status_code == 401


def test_unauthenticated_requests_rejected(client):
    assert client.get("/api/analytics/kpis").status_code == 401


ANALYTICS = ["/api/analytics/kpis", "/api/analytics/metrics", "/api/analytics/metric/applications_received?by=service_code",
             "/api/analytics/processing-times", "/api/analytics/applications/by-service", "/api/analytics/border/posts",
             "/api/analytics/border/nationality-groups", "/api/analytics/border/top-nationalities",
             "/api/analytics/border/hourly?post_code=KGL", "/api/analytics/border/flights", "/api/analytics/forecast"]


@pytest.mark.parametrize("path", ANALYTICS)
def test_analytics_endpoints_ok(client, analyst, path):
    assert client.get(path, headers=analyst).status_code == 200


def _keys(obj, out=None):
    out = set() if out is None else out
    if isinstance(obj, dict):
        for k, v in obj.items():
            out.add(k)
            _keys(v, out)
    elif isinstance(obj, list):
        for v in obj:
            _keys(v, out)
    return out


def test_api_aggregates_contain_no_person_fields(client, analyst):
    leaked = {}
    for path in ANALYTICS:
        keys = _keys(client.get(path, headers=analyst).json())
        bad = {k for k in keys if PERSON_FIELD.search(k)}
        if bad:
            leaked[path] = bad
    assert not leaked, leaked


def test_metric_rejects_unknown_dimension(client, analyst):
    r = client.get("/api/analytics/metric/applications_received?by=person_sk", headers=analyst)
    assert r.status_code == 400


def test_top_nationalities_suppressed(client, analyst):
    rows = client.get("/api/analytics/border/top-nationalities", headers=analyst).json()
    assert all(r["movements"] is None or r["movements"] >= 10 for r in rows)


def test_org_scope_applies_to_api(client):
    h = login(client, "analyst_rubavu")
    posts = {r["post_code"] for r in client.get("/api/analytics/border/posts", headers=h).json()}
    assert posts and posts <= {"RBG", "RBP"}


def test_query_explorer_executes_select(client, analyst):
    r = client.post("/api/query/execute", headers=analyst, json={"sql": "SELECT service_code FROM gold.dim_service", "mode": "execute"})
    assert r.status_code == 200 and r.json()["row_count"] >= 5


def test_query_explorer_explain_analyze(client, analyst):
    r = client.post("/api/query/execute", headers=analyst,
                    json={"sql": "SELECT count(*) FROM gold.fact_border_movement WHERE movement_date >= DATE '2026-01-01'", "mode": "analyze"})
    assert r.status_code == 200
    plan = r.json()["plan"][0]
    assert "Execution Time" in plan and "Plan" in plan


def test_query_explorer_blocks_ddl(client, analyst):
    r = client.post("/api/query/execute", headers=analyst, json={"sql": "DROP TABLE gold.dim_date", "mode": "execute"})
    assert r.status_code == 400


def test_query_explorer_enforces_column_security(client, analyst):
    r = client.post("/api/query/execute", headers=analyst, json={"sql": "SELECT person_sk FROM gold.fact_application", "mode": "execute"})
    assert r.status_code == 403


def test_query_explorer_cannot_reach_silver(client, analyst):
    r = client.post("/api/query/execute", headers=analyst, json={"sql": "SELECT * FROM silver.person_xref", "mode": "execute"})
    assert r.status_code == 403


def test_query_row_cap(client, analyst):
    r = client.post("/api/query/execute", headers=analyst,
                    json={"sql": "SELECT * FROM generate_series(1, 5000) g", "mode": "execute"})
    assert r.status_code == 200 and r.json()["truncated"] and r.json()["row_count"] == r.json()["max_rows"]


def test_director_cannot_use_query_explorer(client):
    h = login(client, "director")
    assert client.post("/api/query/execute", headers=h, json={"sql": "SELECT 1", "mode": "execute"}).status_code == 403
    assert client.get("/api/analytics/kpis", headers=h).status_code == 200


def test_auditor_sees_audit_but_not_dashboards(client):
    h = login(client, "auditor")
    assert client.get("/api/audit/verify", headers=h).json()["is_valid"] is True
    assert client.get("/api/analytics/kpis", headers=h).status_code == 403


def test_admin_endpoints_need_users_manage(client, analyst):
    assert client.get("/api/admin/users", headers=analyst).status_code == 403
    h = login(client, "admin")
    users = client.get("/api/admin/users", headers=h).json()
    assert {"admin", "analyst"} <= {u["username"] for u in users}
    assert all("password_hash" not in u and "mfa_secret" not in u for u in users)


def test_export_is_audited(client, warehouse, dw):
    h = login(client, "analyst")
    r = client.get("/api/analytics/export?metric=applications_received&by=service_code", headers=h)
    assert r.status_code == 200 and r.text.startswith("period")
    assert dw.execute("SELECT count(*) FROM audit.event WHERE action = 'data.export'").fetchone()["count"] >= 1


def test_security_headers(client):
    r = client.get("/api/health")
    assert r.headers.get("x-content-type-options") == "nosniff"
    assert "frame-ancestors 'none'" in r.headers.get("content-security-policy", "")


def test_pooled_connections_do_not_leak_role_or_scope(warehouse):
    from app.db import pool, scoped_conn, service_conn
    pids = set()
    for _ in range(pool().max_size * 2):          # cycle every pooled connection at least once
        with scoped_conn("ridwip_analyst", ["RBG"]) as c:
            assert c.execute("SELECT current_user AS u").fetchone()["u"] == "ridwip_analyst"
            pids.add(c.execute("SELECT pg_backend_pid() AS p").fetchone()["p"])
    for _ in range(pool().max_size * 2):
        with service_conn() as c:
            r = c.execute("SELECT current_user AS u, current_setting('ridwip.org_scope', true) AS s, "
                          "pg_backend_pid() AS p").fetchone()
            assert r["u"] == "ridwip_api" and not r["s"]
            pids.add(r["p"])
    # Connections must actually be REUSED: a reset that leaves a transaction open makes the
    # pool discard every connection, so each request would get a new backend.
    assert len(pids) <= pool().max_size, f"{len(pids)} backends for {pool().max_size * 4} checkouts"
    assert pool().get_stats().get("connections_lost", 0) == 0


def test_forecast_reports_reliability_per_mape_rule(client):
    """The 20 % MAPE acceptance rule is applied server-side, for every indicator."""
    h = login(client, "director")
    codes = client.get("/api/analytics/forecast", headers=h).json()["available_indicators"]
    for code in codes:
        d = client.get(f"/api/analytics/forecast?indicator={code}", headers=h).json()
        assert d["mape_threshold"] == 20.0
        if d["holdout_mape"] is None:
            assert d["reliability"] == "unvalidated" and d["reliability_warning"]
        elif d["holdout_mape"] <= 20.0:
            assert d["reliability"] == "indicative" and d["reliability_warning"] is None
        else:
            assert d["reliability"] == "low" and str(round(d["holdout_mape"], 1)) in d["reliability_warning"]
