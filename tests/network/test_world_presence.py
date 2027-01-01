"""V5 world presence: honorary consulates, opening dates as SCD2 history, published accreditations
with provenance, ISO numeric map keys, the world-map endpoint (as-at time travel) and privacy."""
from __future__ import annotations

import json
import re
from datetime import date
from pathlib import Path

import pytest

from common import network as net

ROOT = Path(__file__).resolve().parents[2]
NAMEY = re.compile(r"\b(consul_name|ambassador|given|family|surname|person)\b", re.I)


def test_honorary_consulates_are_org_units_with_a_supervising_mission(dw):
    rows = dw.execute("""SELECT h.org_code, h.parent_org, h.supervising_org, s.org_type AS sup_type, h.source_code
                         FROM ref.org_unit h JOIN ref.org_unit s ON s.org_code = h.supervising_org
                         WHERE h.org_type = 'HONORARY_CONSULATE'""").fetchall()
    assert len(rows) == len(net.HONORARY_CONSULATES)
    assert all(r["sup_type"] == "MISSION" and r["parent_org"].startswith("CONT-") and r["source_code"] for r in rows)
    # They run no DGIE system: no transactions, no service capability.
    assert dw.execute("""SELECT count(*) AS n FROM gold.fact_office_visit f JOIN gold.dim_organisation o USING (organisation_sk)
                         WHERE o.org_type = 'HONORARY_CONSULATE'""").fetchone()["n"] == 0
    assert dw.execute("""SELECT count(*) AS n FROM ref.org_service_capability c JOIN ref.org_unit o USING (org_code)
                         WHERE o.org_type = 'HONORARY_CONSULATE'""").fetchone()["n"] == 0


def test_every_overseas_fact_cites_a_source(dw):
    assert dw.execute("""SELECT count(*) AS n FROM ref.org_unit
                         WHERE org_type IN ('MISSION','CONSULATE','HONORARY_CONSULATE') AND source_code IS NULL""").fetchone()["n"] == 0
    bad = dw.execute("""SELECT count(*) AS n FROM ref.mission_accreditation
                        WHERE basis IN ('RESIDENT','PUBLISHED') AND source_code IS NULL""").fetchone()["n"]
    assert bad == 0
    ev = {r["evidence"] for r in dw.execute("SELECT evidence FROM ref.reference_source").fetchall()}
    assert ev <= {"OFFICIAL", "SECONDARY"} and "OFFICIAL" in ev


def test_new_embassies_are_scd2_history(dw):
    def at(iso3: str, on: date):
        return [r["mission_code"] for r in dw.execute(
            """SELECT mission_code FROM ref.mission_accreditation
               WHERE country_iso3 = %s AND %s BETWEEN effective_from AND effective_to""", (iso3, on)).fetchall()]
    assert at("ESP", date(2025, 1, 1)) == ["M-PAR"] and at("ESP", date(2026, 12, 1)) == ["M-MAD"]
    assert at("LUX", date(2024, 1, 1)) == ["M-BRU"] and at("LUX", date(2025, 6, 1)) == ["M-LUX"]
    assert at("BEL", date(2024, 1, 1)) == ["M-BRU"] and at("BEL", date(2025, 6, 1)) == ["M-HAG"]
    # Rule-based rows never point at a mission before it opened.
    early = dw.execute("""SELECT count(*) AS n FROM ref.mission_accreditation a JOIN ref.org_unit o ON o.org_code = a.mission_code
                          WHERE o.opened_on IS NOT NULL AND a.effective_from < o.opened_on""").fetchone()["n"]
    assert early == 0


def test_no_activity_before_a_mission_opened(dw):
    for code, opened in (("M-MAD", date(2026, 10, 2)), ("M-LUX", date(2025, 3, 20))):
        n = dw.execute("""SELECT count(*) AS n FROM gold.fact_office_visit f
                          JOIN gold.dim_organisation o USING (organisation_sk) JOIN gold.dim_date d ON d.date_key = f.date_key
                          WHERE o.org_code = %s AND d.full_date < %s""", (code, opened)).fetchone()["n"]
        assert n == 0, code


def test_published_accreditations_replace_rules(dw):
    pairs = {(m, c) for m, cs in net.PUBLISHED_ACCREDITATIONS.items() for c in cs}
    got = {(r["mission_code"], r["country_iso3"]) for r in dw.execute(
        """SELECT mission_code, country_iso3 FROM ref.mission_accreditation
           WHERE basis = 'PUBLISHED' AND effective_to = '9999-12-31'""").fetchall()}
    assert got == pairs
    # Every country except Rwanda is served today, and every one has a map key.
    assert dw.execute("""SELECT count(*) AS n FROM ref.country c WHERE NOT c.is_special AND c.iso3 <> 'RWA'
                         AND NOT EXISTS (SELECT 1 FROM ref.mission_accreditation a WHERE a.country_iso3 = c.iso3
                                         AND current_date BETWEEN a.effective_from AND a.effective_to)""").fetchone()["n"] == 0
    assert dw.execute("SELECT count(*) AS n FROM gold.dim_country WHERE country_sk > 0 AND NOT is_special AND iso_numeric IS NULL"
                      ).fetchone()["n"] == 0


def test_iso_numeric_codes_match_bundled_geometry():
    geo = ROOT / "frontend" / "public" / "geo" / "countries-50m.json"
    if not geo.exists():
        pytest.skip("frontend geometry not bundled")
    ids = {g.get("id") for g in json.loads(geo.read_text(encoding="utf-8"))["objects"]["countries"]["geometries"]}
    missing = [k for k, v in net.ISO_NUMERIC.items() if v not in ids]
    assert missing == []


def test_no_personal_names_in_world_presence_reference():
    for h in net.HONORARY_CONSULATES:
        assert not NAMEY.search(h.note)
    sql = (ROOT / "database" / "migrations" / "V5__world_presence.sql").read_text(encoding="utf-8")
    for name in ("Rudra", "Chatterjee", "Fukuoka", "Pandey", "Mimosa", "Nkulikiyinka", "Mukangira"):
        assert name not in sql


# ---------------------------------------------------------------------------- API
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


def test_world_map_endpoint_and_time_travel(client):
    h = _login(client, "director")
    now = client.get("/api/network/world-map", headers=h).json()
    s = now["summary"]
    assert s["resident_missions"] == 50 and s["honorary_consulates"] >= 10 and s["countries_served"] >= 140
    assert all(c["country_iso_numeric"] for c in now["countries"])
    assert {p["org_type"] for p in now["points"]} == {"MISSION", "CONSULATE", "HONORARY_CONSULATE"}
    assert now["sources"] and now["planned"]
    past = client.get("/api/network/world-map?on=2024-06-30", headers=h).json()
    open_past = {p["org_code"] for p in past["points"] if p["open_on_date"]}
    assert "M-BRU" in open_past and "M-MAD" not in open_past and "M-LUX" not in open_past and "HC-MAD" in open_past
    esp = next(c for c in past["countries"] if c["country_iso3"] == "ESP")
    assert esp["mission_code"] == "M-PAR" and not esp["is_resident"]
    flat = json.dumps(now)
    assert not NAMEY.search(flat)


def test_world_map_activity_respects_scope(client):
    h = _login(client, "consul_europe")
    d = client.get("/api/network/world-map", headers=h).json()
    with_activity = {p["region_code"] for p in d["points"] if p["activity_12m"]}
    assert with_activity <= {"CONT-EUR"} and with_activity
    assert client.get("/api/network/world-map").status_code == 401
