"""Insight engine and command-centre overview: detector maths on known inputs, scope safety,
no personal or nationality fields, and the overview endpoint."""
from __future__ import annotations

import re
from datetime import date

import pytest

from app.services import insights as engine

PERSONAL = re.compile(r"(person|passport_no|doc_number|national_id|nid|given|family|surname|birth|dob|nationality)", re.I)


def _node(level: str, code: str, network: str, values: list[float], measure: str = "tickets") -> dict:
    last = date(2026, 11, 1)
    months = [engine._months_back(last, i) for i in range(24, -1, -1)]
    return {"level": level, "code": code, "name": code, "network_code": network, "months": months,
            "values": {m: {measure: v} for m, v in zip(months, values)}}


def test_anomaly_detector_flags_a_spike_and_ignores_noise():
    steady = [100.0 + (i % 3) for i in range(24)]
    spike = _node("REGION", "PRV-WST", "NET-DOM", steady + [180.0])
    calm = _node("REGION", "PRV-STH", "NET-DOM", steady + [102.0])
    found = engine._anomalies({("REGION", "PRV-WST"): spike, ("REGION", "PRV-STH"): calm}, date(2026, 11, 1))
    assert [f["org_code"] for f in found] == ["PRV-WST"]
    f = found[0]
    assert f["severity"] == "warning" and f["change_pct"] > 70 and len(f["series"]) == 13


def test_anomaly_detector_needs_volume():
    tiny = _node("OFFICE", "DO-X", "NET-DOM", [3.0, 4.0] * 12 + [20.0])          # baseline mean below the floor
    assert engine._anomalies({("OFFICE", "DO-X"): tiny}, date(2026, 11, 1)) == []


def test_parent_anomaly_suppressed_when_child_explains_it():
    base = [100.0 + (i % 3) for i in range(24)]
    region = _node("REGION", "PRV-WST", "NET-DOM", base + [200.0])
    network = _node("NETWORK", "NET-DOM", "NET-DOM", [v * 5 for v in base] + [800.0])
    found = engine._anomalies({("REGION", "PRV-WST"): region, ("NETWORK", "NET-DOM"): network}, date(2026, 11, 1))
    assert [f["level"] for f in found] == ["REGION"]


@pytest.fixture(scope="module")
def client(warehouse):
    from fastapi.testclient import TestClient
    from app.main import app
    with TestClient(app) as c:
        yield c


def _login(client, user):
    from app.security.crypto import totp
    from app.seed_users import DEMO_PASSWORD, demo_secret
    r = client.post("/api/auth/login", json={"username": user, "password": DEMO_PASSWORD, "otp": totp(demo_secret(user))})
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['access_token']}"}


def test_insights_endpoint_shape_and_privacy(client):
    r = client.get("/api/insights", headers=_login(client, "analyst"))
    assert r.status_code == 200
    body = r.json()
    assert "no ML model" in body["method"]
    for i in body["insights"]:
        assert i["severity"] in ("critical", "warning", "good", "info") and i["title"] and i["detail"]
        assert not [k for k in i if PERSONAL.search(k)]
        assert not PERSONAL.search(i["title"])


def test_insights_respect_scope(client, dw):
    europe = {r["org_code"] for r in dw.execute(
        "SELECT org_code FROM gold.dim_organisation WHERE 'CONT-EUR' = ANY (ancestor_codes)").fetchall()}
    body = client.get("/api/insights", headers=_login(client, "consul_europe")).json()
    for i in body["insights"]:
        assert i["org_code"] is None or i["org_code"] in europe, i


def test_overview_headline_is_scope_safe(client, dw):
    full = client.get("/api/insights/overview", headers=_login(client, "analyst")).json()
    eur = client.get("/api/insights/overview", headers=_login(client, "consul_europe")).json()
    assert full["network"]["missions"] == 50 and full["network"]["district_offices"] == 30
    assert eur["headline"]["consular_requests"] <= full["headline"]["consular_requests"]
    assert eur["headline"]["border_movements"] == 0                     # no border posts under CONT-EUR
    q = full["platform"]["quality"]
    assert q and q["entities_reconciled"] == q["entities"] == 11
    # A management viewer cannot read governance metadata: those sections are null, not an error.
    viewer = client.get("/api/insights/overview", headers=_login(client, "director")).json()
    assert viewer["platform"]["sources"] is None and viewer["headline"]["applications"] == full["headline"]["applications"]
