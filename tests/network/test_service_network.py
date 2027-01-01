"""Enterprise warehouse features of the DGIE service network: organisation hierarchy, mission
accreditation, the network facts, periodic snapshots, the OLAP cube, hierarchy-aware row
security, time-zone handling, the bus matrix and the network API."""
from __future__ import annotations

import psycopg
import pytest
from psycopg.rows import dict_row

from common import network as net


@pytest.fixture()
def api(settings, warehouse):
    with psycopg.connect(settings.api_dsn(), row_factory=dict_row) as c:
        yield c


def _as(c, role: str, scope: str):
    c.execute(f"SET ROLE {role}")
    c.execute("SELECT set_config('ridwip.org_scope', %s, false)", (scope,))


# ---------------------------------------------------------------------------- reference network
def test_network_reference_covers_country_and_missions(dw):
    by_type = {r["org_type"]: r["n"] for r in dw.execute(
        "SELECT org_type, count(*) AS n FROM ref.org_unit GROUP BY 1").fetchall()}
    assert by_type["DISTRICT_OFFICE"] == 30                        # every district of Rwanda
    assert by_type["BORDER_POST"] == len(net.POSTS)                # airports, lake ports and land posts
    assert by_type["MISSION"] + by_type.get("CONSULATE", 0) == len(net.MISSIONS)
    assert by_type["REGION"] == 15 and by_type["NETWORK"] == 3


def test_accreditation_covers_many_countries(dw):
    n = dw.execute("""SELECT count(DISTINCT country_iso3) AS n FROM ref.mission_accreditation
                      WHERE effective_to = DATE '9999-12-31'""").fetchone()["n"]
    assert n >= 120
    # Each country has one accrediting embassy / high commission at a time (a consulate-general,
    # e.g. Dubai, may sit alongside it).
    dup = dw.execute("""SELECT count(*) AS n FROM (SELECT a.country_iso3 FROM ref.mission_accreditation a
                        JOIN ref.org_unit o ON o.org_code = a.mission_code
                        WHERE a.effective_to = DATE '9999-12-31' AND o.org_type = 'MISSION'
                        GROUP BY 1 HAVING count(*) > 1) d""").fetchone()["n"]
    assert dup == 0
    # Brussels closed on 17 March 2025: its accreditation is end-dated, not deleted (history kept).
    bru = dw.execute("SELECT effective_to FROM ref.mission_accreditation WHERE mission_code = 'M-BRU'").fetchone()
    assert bru and str(bru["effective_to"]) == "2025-03-16"


def test_org_dimension_hierarchy_and_closure_bridge(dw):
    r = dw.execute("""SELECT level_num, network_code, region_code, ancestor_codes, is_overseas, timezone
                      FROM gold.dim_organisation WHERE org_code = 'M-PAR'""").fetchone()
    assert r["level_num"] == 4 and r["network_code"] == "NET-OVS" and r["region_code"] == "CONT-EUR"
    assert {"HQ", "NET-OVS", "CONT-EUR", "M-PAR"} <= set(r["ancestor_codes"]) and r["is_overseas"]
    assert r["timezone"] == "Europe/Paris"
    # The closure bridge has a (node, node) row at depth 0 and one row per ancestor.
    bad = dw.execute("""SELECT count(*) AS n FROM gold.dim_organisation o
                        WHERE (SELECT count(*) FROM gold.bridge_org_hierarchy b
                                                WHERE b.descendant_sk = o.organisation_sk) <> cardinality(o.ancestor_codes)""").fetchone()["n"]
    assert bad == 0


def test_rusizi_ii_one_stop_post_is_a_scd2_version(dw):
    rows = dw.execute("SELECT is_one_stop FROM ref.border_post WHERE post_code = 'RZ2' ORDER BY effective_from").fetchall()
    assert [r["is_one_stop"] for r in rows] == [False, True]


def test_calendar_marks_holidays_and_umuganda(dw):
    r = dw.execute("""SELECT is_public_holiday, is_working_day FROM gold.dim_date WHERE full_date = DATE '2025-07-04'""").fetchone()
    assert r["is_public_holiday"] and not r["is_working_day"]       # Liberation Day
    u = dw.execute("""SELECT count(*) AS n FROM gold.dim_date WHERE is_umuganda AND (day_of_week <> 6)""").fetchone()["n"]
    assert u == 0                                                    # always the last Saturday


# ---------------------------------------------------------------------------- facts and snapshots
def test_network_facts_are_loaded_and_reconciled(dw):
    for t in ("fact_office_visit", "fact_consular_service", "fact_document_dispatch"):
        assert dw.execute(f"SELECT count(*) AS n FROM gold.{t}").fetchone()["n"] > 0, t
    rec = dw.execute("""SELECT entity, status FROM ops.reconciliation
                        WHERE run_id = (SELECT max(run_id) FROM ops.reconciliation)
                          AND entity IN ('consular_request','document_dispatch','service_ticket')""").fetchall()
    assert len(rec) == 3 and all(r["status"] == "match" for r in rec), rec


def test_office_visits_only_on_working_days_and_overseas_missions_present(dw):
    off = dw.execute("""SELECT count(*) FILTER (WHERE NOT d.is_working_day) AS off_days,
                               count(*) FILTER (WHERE o.is_overseas) AS overseas,
                               count(DISTINCT o.network_code) AS networks
                        FROM gold.fact_office_visit v JOIN gold.dim_date d ON d.date_key = v.date_key
                        JOIN gold.dim_organisation o USING (organisation_sk)""").fetchone()
    assert off["off_days"] == 0 and off["overseas"] > 0 and off["networks"] >= 2


def test_mission_local_time_converted_to_utc(dw, src):
    """consular_sys stores naive MISSION-LOCAL times; Silver must convert with the mission's zone."""
    s = src.execute("""SELECT request_id, mission_code, requested_at FROM consular_sys.mission_request
                       WHERE mission_code IN ('M-WAS','M-OTT','M-TYO','M-LON','M-PAR','M-BRU') ORDER BY request_id LIMIT 1""").fetchone()
    if not s:
        pytest.skip("no request at a mission far from Kigali in this sample")
    w = dw.execute("SELECT requested_at FROM silver.consular_request WHERE request_id = %s", (s["request_id"],)).fetchone()
    from zoneinfo import ZoneInfo
    expected = s["requested_at"].replace(tzinfo=ZoneInfo(net.MISSION_BY_CODE[s["mission_code"]].tz))
    assert w["requested_at"] == expected


def test_backlog_snapshot_reconciles_with_accumulating_snapshot(dw):
    r = dw.execute("SELECT passed, failed_count FROM ops.dq_result WHERE rule_code = 'DQ22_BACKLOG_RECONCILES' ORDER BY result_id DESC LIMIT 1").fetchone()
    assert r and r["passed"] and r["failed_count"] == 0
    last = dw.execute("SELECT max(snapshot_month) AS m, min(snapshot_month) AS f FROM gold.fact_application_backlog_monthly").fetchone()
    horizon = dw.execute("SELECT max(date_trunc('month', submitted_at AT TIME ZONE 'Africa/Kigali'))::date AS m FROM gold.fact_application").fetchone()
    assert last["m"] == horizon["m"]                                 # no snapshot past the data horizon


def test_permit_stock_is_consistent_with_validity_ranges(dw):
    r = dw.execute("""SELECT snapshot_month, sum(permits_in_force) AS n FROM gold.fact_permit_stock_monthly
                      GROUP BY 1 ORDER BY 1 DESC LIMIT 1""").fetchone()
    if not r:
        pytest.skip("no approved permits in this sample")
    e = dw.execute("""SELECT count(*) AS n FROM gold.fact_application f JOIN gold.dim_service s USING (service_sk)
                      WHERE f.source_system = 'permit_sys' AND f.valid_from_date IS NOT NULL AND f.valid_to_date > f.valid_from_date
                        AND f.valid_from_date <= (%s::date + interval '1 month - 1 day')::date
                        AND f.valid_to_date   >  (%s::date + interval '1 month - 1 day')::date""",
                   (r["snapshot_month"], r["snapshot_month"])).fetchone()
    assert r["n"] == e["n"]


def test_service_coverage_is_factless_and_matches_capabilities(dw):
    n = dw.execute("SELECT count(*) AS n FROM gold.fact_service_coverage").fetchone()["n"]
    assert n == dw.execute("SELECT count(*) AS n FROM ref.org_service_capability").fetchone()["n"]


# ---------------------------------------------------------------------------- cube
def test_cube_rolls_up_consistently(dw):
    """Every level of the GROUPING SETS cube adds up to the same national total, and the
    national total equals the base facts (drill-across integrity)."""
    rows = dw.execute("""SELECT org_level, sum(received) AS received, sum(tickets) AS tickets, sum(entries) AS entries,
                                sum(consular_requests) AS consular, sum(passports_dispatched) AS dispatched
                         FROM mart_network.mv_network_cube WHERE service_code = '*' GROUP BY 1""").fetchall()
    totals = {r["org_level"]: (r["received"], r["tickets"], r["entries"], r["consular"], r["dispatched"]) for r in rows}
    assert set(totals) == {"NATIONAL", "NETWORK", "REGION", "OFFICE"}
    assert len(set(totals.values())) == 1, totals
    base = dw.execute("""SELECT (SELECT count(*) FROM gold.fact_application) AS received,
                                (SELECT count(*) FROM gold.fact_office_visit) AS tickets,
                                (SELECT count(*) FROM gold.fact_consular_service) AS consular""").fetchone()
    nat = totals["NATIONAL"]
    assert (nat[0], nat[1], nat[3]) == (base["received"], base["tickets"], base["consular"])


def test_cube_service_slices_add_up(dw):
    bad = dw.execute("""SELECT count(*) AS n FROM (
                          SELECT month_start, org_level, network_code, region_code, org_code,
                                 sum(received) FILTER (WHERE service_code = '*') AS whole,
                                 sum(received) FILTER (WHERE service_code <> '*') AS parts
                          FROM mart_network.mv_network_cube GROUP BY 1,2,3,4,5) x
                        WHERE whole IS DISTINCT FROM coalesce(parts, 0)""").fetchone()["n"]
    assert bad == 0


# ---------------------------------------------------------------------------- hierarchy-aware security
def test_hierarchy_scope_expands_to_subtree(api):
    _as(api, "ridwip_analyst", "CONT-EUR")
    codes = {r["c"] for r in api.execute("SELECT unnest(gold.allowed_org_codes()) AS c").fetchall()}
    europe = {m.code for m in net.MISSIONS if m.region == "CONT-EUR"}
    assert europe <= codes and "PO-KGL" not in codes and "M-WAS" not in codes and "NET-OVS" not in codes


def test_hierarchy_scope_filters_facts_and_cube(api):
    _as(api, "ridwip_analyst", "CONT-EUR")
    regions = {r["region_code"] for r in api.execute(
        """SELECT DISTINCT o.region_code FROM gold.fact_consular_service f
           JOIN gold.dim_organisation o USING (organisation_sk)""").fetchall()}
    assert regions <= {"CONT-EUR"}
    levels = {r["org_level"]: r for r in api.execute(
        "SELECT org_level, count(*) AS n, array_agg(DISTINCT region_code) AS regions FROM mart_network.network_cube GROUP BY 1").fetchall()}
    assert "NATIONAL" not in levels and "NETWORK" not in levels        # no totals that include other regions
    for lvl in levels.values():
        assert set(lvl["regions"]) <= {"CONT-EUR"}


def test_province_scope_covers_offices_and_posts(api):
    _as(api, "ridwip_analyst", "PRV-WST")
    codes = {r["c"] for r in api.execute("SELECT unnest(gold.allowed_org_codes()) AS c").fetchall()}
    assert {"PO-RBV", "DO-WE-RUB", "DO-WE-RUS"} <= codes
    # Border posts sit in the border network, not under the province: not covered.
    assert "RBG" not in codes


def test_unknown_scope_sees_nothing(api):
    _as(api, "ridwip_analyst", "NOPE")
    assert api.execute("SELECT count(*) AS n FROM mart_network.network_cube").fetchone()["n"] == 0
    assert api.execute("SELECT count(*) AS n FROM gold.fact_office_visit").fetchone()["n"] == 0


# ---------------------------------------------------------------------------- semantic layer and metadata
def test_semi_additive_metric_is_not_summed_over_time(dw):
    from app.services.semantic import MetricError, query_metric
    with pytest.raises(MetricError):
        query_metric(dw, "backlog_open", grain="day")
    months = query_metric(dw, "backlog_open", grain="month")["rows"]
    years = query_metric(dw, "backlog_open", grain="year")["rows"]
    if not months:
        pytest.skip("no backlog in this sample")
    last_by_year = {}
    for r in months:
        last_by_year[r["period"][:4]] = r["value"]                   # months are ordered: keeps the last
    assert {r["period"][:4]: r["value"] for r in years} == last_by_year


def test_bus_matrix_derived_from_foreign_keys(dw):
    rows = dw.execute("SELECT fact_table, dimension FROM gov.v_bus_matrix").fetchall()
    facts = {r["fact_table"] for r in rows}
    assert {"gold.fact_office_visit", "gold.fact_consular_service", "gold.fact_application"} <= facts
    conformed = {r["dimension"] for r in rows if r["fact_table"] == "gold.fact_office_visit"} & \
                {r["dimension"] for r in rows if r["fact_table"] == "gold.fact_application"}
    assert {"dim_organisation", "dim_service"} <= conformed            # drill-across is possible
    types = {r["fact_type"] for r in dw.execute("SELECT DISTINCT fact_type FROM gov.fact_registry").fetchall()}
    assert {"TRANSACTION", "ACCUMULATING_SNAPSHOT", "PERIODIC_SNAPSHOT", "FACTLESS"} <= types


def test_no_pii_in_network_marts(dw):
    from tests.security.test_db_security import PII_COLUMN
    cols = dw.execute("""SELECT table_name || '.' || column_name AS c FROM information_schema.columns
                         WHERE table_schema = 'mart_network'""").fetchall()
    assert not [r["c"] for r in cols if PII_COLUMN.search(r["c"].split(".")[-1])]
    nid = dw.execute("""SELECT count(*) AS n FROM information_schema.columns
                        WHERE table_schema IN ('silver','gold') AND column_name ILIKE '%nid%'
                          AND column_name NOT LIKE '%\_token'""").fetchone()["n"]
    assert nid == 0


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


def test_api_cube_drill_path(client):
    h = _login(client, "analyst")
    top = client.get("/api/network/cube?level=NETWORK&measure=tickets", headers=h).json()
    assert top["next_level"] == "REGION" and {r["node_code"] for r in top["rows"]} >= {"NET-DOM", "NET-OVS"}
    reg = client.get("/api/network/cube?level=REGION&parent=NET-OVS&measure=consular_requests", headers=h).json()
    assert reg["rows"] and all(r["network_code"] == "NET-OVS" for r in reg["rows"])
    first = reg["rows"][0]["node_code"]
    off = client.get(f"/api/network/cube?level=OFFICE&parent={first}&measure=consular_requests", headers=h).json()
    assert off["rows"] and all(r["region_code"] == first for r in off["rows"])
    assert client.get("/api/network/cube?level=GALAXY", headers=h).status_code == 400
    assert client.get("/api/network/cube?measure=drop_table", headers=h).status_code == 400


def test_api_scoped_user_sees_only_subtree(client):
    h = _login(client, "consul_europe")
    rows = client.get("/api/network/cube?level=OFFICE&measure=consular_requests", headers=h).json()["rows"]
    assert rows and {r["region_code"] for r in rows} == {"CONT-EUR"}
    nat = client.get("/api/network/cube?level=NATIONAL", headers=h).json()["rows"]
    assert nat == []


def test_api_office_scorecard_and_directory(client):
    h = _login(client, "analyst")
    d = client.get("/api/network/directory", headers=h).json()
    assert len([x for x in d if x["is_overseas"]]) >= 45 and len([x for x in d if x["org_type"] == "DISTRICT_OFFICE"]) == 30
    m = client.get("/api/network/offices/M-PAR", headers=h).json()
    assert m["office"]["org_code"] == "M-PAR" and m["accreditation"]
    assert client.get("/api/network/offices/NOPE", headers=h).status_code == 404


def test_api_bus_matrix_requires_catalog_permission(client):
    assert client.get("/api/network/bus-matrix", headers=_login(client, "analyst")).status_code == 200
    assert client.get("/api/network/bus-matrix", headers=_login(client, "director")).status_code == 403
