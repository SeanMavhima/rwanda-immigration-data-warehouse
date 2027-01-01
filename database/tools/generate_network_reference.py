"""Generate database/migrations/V3__service_network_reference.sql from common/network.py.

The network (HQ, provinces, regional and district offices, every DGIE entry point, Rwanda's
missions abroad, accreditations, service capabilities, holidays, currencies) is defined once in
Python, because the synthetic source generator needs the same codes. This tool renders it as an
ordinary, reviewable SQL migration.

Migrations are immutable once applied (database/migrate.py refuses checksum drift), so only
regenerate this file BEFORE it has been applied anywhere; afterwards add a new migration.

    python database/tools/generate_network_reference.py
"""
from __future__ import annotations

import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from common import network as n  # noqa: E402

OUT = ROOT / "database" / "migrations" / "V3__service_network_reference.sql"


def q(v) -> str:
    if v is None:
        return "NULL"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, date):
        return f"'{v.isoformat()}'"
    return "'" + str(v).replace("'", "''") + "'"


def rows(values: list[tuple]) -> str:
    return ",\n".join(" (" + ", ".join(q(x) for x in r) + ")" for r in values)


def build() -> str:
    out: list[str] = [HEADER]

    # ------------------------------------------------------------------ org_unit structure
    out.append("""
-- ---------------------------------------------------------------------------
-- 1. ref.org_unit becomes a ragged hierarchy: HQ > network > region > office
-- ---------------------------------------------------------------------------
ALTER TABLE ref.org_unit DROP CONSTRAINT org_unit_org_type_check;
ALTER TABLE ref.org_unit ADD CONSTRAINT org_unit_org_type_check CHECK (org_type IN
  ('HQ','NETWORK','REGION','PASSPORT_OFFICE','DISTRICT_OFFICE','SERVICE_DESK','BORDER_POST','MISSION','CONSULATE'));
ALTER TABLE ref.org_unit
  ADD COLUMN region_type   varchar(20),                       -- PROVINCE / BORDER_SECTOR / CONTINENT (REGION rows)
  ADD COLUMN country_iso3  char(3) NOT NULL DEFAULT 'RWA' REFERENCES ref.country(iso3),
  ADD COLUMN city          varchar(60),
  ADD COLUMN latitude      numeric(7,4),
  ADD COLUMN longitude     numeric(7,4),
  ADD COLUMN timezone      varchar(40) NOT NULL DEFAULT 'Africa/Kigali',   -- IANA zone of the office's local clock
  ADD COLUMN currency      char(3) NOT NULL DEFAULT 'RWF',               -- currency fees are collected in
  ADD COLUMN mission_type  varchar(20),                       -- EMBASSY / HIGH_COMMISSION / CONSULATE_GENERAL / PERMANENT_MISSION
  ADD COLUMN opened_on     date,
  ADD COLUMN closed_on     date;
COMMENT ON TABLE ref.org_unit IS 'DGIE organisational hierarchy (prototype): HQ > network > region (province, border sector, continent) > office, post or mission. Codes are FICTIONAL.';
UPDATE ref.org_unit SET city = 'Kigali', latitude = -1.9536, longitude = 30.0922 WHERE org_code = 'HQ';
""")

    # ------------------------------------------------------------------ countries
    out.append("-- 2. Countries needed by resident missions and accreditations (ISO 3166-1)\n")
    out.append("INSERT INTO ref.country (iso3, iso2, name, region, subregion, is_eac) VALUES\n"
               + rows([(i3, i2, nm, rg, sr, False) for i3, i2, nm, rg, sr in n.EXTRA_COUNTRIES]) + ";\n")
    out.append("INSERT INTO ref.code_map SELECT '*', 'country', iso2, iso3 FROM ref.country\n"
               " WHERE iso3 IN (" + ", ".join(q(c[0]) for c in n.EXTRA_COUNTRIES) + ")\n"
               "UNION ALL SELECT '*', 'country', iso3, iso3 FROM ref.country\n"
               " WHERE iso3 IN (" + ", ".join(q(c[0]) for c in n.EXTRA_COUNTRIES) + ");\n")

    # ------------------------------------------------------------------ services
    out.append("\n-- 3. Additional DGIE services (public service catalogue); charter targets ILLUSTRATIVE\n")
    out.append("INSERT INTO ref.service VALUES\n" + rows(n.NEW_SERVICES) + ";\n")

    # ------------------------------------------------------------------ networks & regions
    out.append("\n-- 4. Networks (level 2) and regions (level 3)\n")
    out.append("INSERT INTO ref.org_unit (org_code, org_name, org_type, district_code, parent_org, city) VALUES\n"
               + rows([(c, nm, "NETWORK", "KG-NYR", "HQ", "Kigali") for c, nm in n.NETWORKS]) + ";\n")
    out.append("INSERT INTO ref.org_unit (org_code, org_name, org_type, district_code, parent_org, region_type) VALUES\n"
               + rows([(c, nm, "REGION", None, net, rt) for c, nm, net, rt in n.REGIONS]) + ";\n")

    # ------------------------------------------------------------------ domestic offices
    out.append("\n-- 5. Domestic service points (level 4). District offices are an ASSUMPTION (see research doc)\n")
    reg = []
    for code, name, dist, region in n.REGIONAL_OFFICES:
        d = n.DISTRICT_BY_CODE[dist]
        reg.append((code, name, region, d[1], d[3], d[4]))
    out.append("UPDATE ref.org_unit o SET parent_org = v.region, city = v.city, latitude = v.lat, longitude = v.lon\n"
               "FROM (VALUES\n" + rows(reg) + "\n) AS v(code, name, region, city, lat, lon) WHERE o.org_code = v.code;\n")
    desks = [(c, nm, "SERVICE_DESK", d, r, "Kigali", lat, lon) for c, nm, d, r, lat, lon in n.SERVICE_DESKS]
    dos = [(n.district_office_code(d), f"{nm} District Immigration Office (fictional)", "DISTRICT_OFFICE", d,
            n.PROVINCE_REGION[p], nm, lat, lon) for d, nm, p, lat, lon in n.DISTRICTS]
    out.append("INSERT INTO ref.org_unit (org_code, org_name, org_type, district_code, parent_org, city, latitude, longitude) VALUES\n"
               + rows(desks + dos) + ";\n")

    # ------------------------------------------------------------------ border posts
    out.append("""
-- ---------------------------------------------------------------------------
-- 6. Entry points: every airport, lake port and land border post on DGIE's Border Management page
-- ---------------------------------------------------------------------------
ALTER TABLE ref.border_post
  ADD COLUMN operational_status varchar(12) NOT NULL DEFAULT 'OPERATIONAL'
             CHECK (operational_status IN ('OPERATIONAL','PLANNED','CLOSED')),
  ADD COLUMN sector_code varchar(10),
  ADD COLUMN latitude    numeric(7,4),
  ADD COLUMN longitude   numeric(7,4);
""")
    old = [(p.code, p.name, p.sector, p.lat, p.lon) for p in n.POSTS if p.in_v1]
    out.append("UPDATE ref.border_post b SET post_name = v.name, sector_code = v.sector, latitude = v.lat, longitude = v.lon\n"
               "FROM (VALUES\n" + rows(old) + "\n) AS v(code, name, sector, lat, lon) WHERE b.post_code = v.code;\n")
    new = [(p.code, p.name, p.post_type, p.district, p.neighbour, p.one_stop, date(2018, 1, 1), p.status, p.sector, p.lat, p.lon)
           for p in n.POSTS if not p.in_v1]
    out.append("INSERT INTO ref.border_post (post_code, post_name, post_type, district_code, neighbour_iso3, is_one_stop,\n"
               "                            effective_from, operational_status, sector_code, latitude, longitude) VALUES\n"
               + rows(new) + ";\n")
    out.append(f"""
-- SCD2 demonstration from public facts: the Rusizi II one-stop border post facility was handed
-- over on {n.RZ2_OSBP_FROM.isoformat()} (MININFRA). The old version is closed, a new one opens.
UPDATE ref.border_post SET effective_to = DATE {q(n.RZ2_OSBP_FROM)} - 1 WHERE post_code = 'RZ2' AND effective_to = '9999-12-31';
INSERT INTO ref.border_post (post_code, post_name, post_type, district_code, neighbour_iso3, is_one_stop, effective_from,
                             operational_status, sector_code, latitude, longitude)
SELECT post_code, post_name || ' OSBP', post_type, district_code, neighbour_iso3, true, {q(n.RZ2_OSBP_FROM)},
       operational_status, sector_code, latitude, longitude
FROM ref.border_post WHERE post_code = 'RZ2' AND effective_from = '2018-01-01';

-- Posts are org units too (RLS scopes): name updates for the original posts, then the new ones.
UPDATE ref.org_unit o SET org_name = b.post_name || ' border post', parent_org = b.sector_code,
       latitude = b.latitude, longitude = b.longitude, city = g.district_name
FROM ref.border_post b JOIN ref.geography g USING (district_code)
WHERE o.org_code = b.post_code AND b.effective_from = '2018-01-01';
INSERT INTO ref.org_unit (org_code, org_name, org_type, district_code, parent_org, city, latitude, longitude)
SELECT b.post_code, b.post_name || ' border post', 'BORDER_POST', b.district_code, b.sector_code, g.district_name,
       b.latitude, b.longitude
FROM ref.border_post b JOIN ref.geography g USING (district_code)
WHERE b.effective_from = '2018-01-01' AND NOT EXISTS (SELECT 1 FROM ref.org_unit o WHERE o.org_code = b.post_code);
""")

    # ------------------------------------------------------------------ missions
    out.append("-- 7. Rwanda's missions abroad (49 diplomatic missions + 1 consulate-general, plus closed Brussels)\n")
    ms = [(m.code, f"Rwanda {m.kind.replace('_', ' ').title()}, {m.city}",
           "CONSULATE" if m.kind == "CONSULATE_GENERAL" else "MISSION", m.region, m.iso3, m.city, m.lat, m.lon,
           m.tz, m.currency, m.kind, m.closed_on) for m in n.MISSIONS]
    out.append("INSERT INTO ref.org_unit (org_code, org_name, org_type, parent_org, country_iso3, city, latitude, longitude,\n"
               "                         timezone, currency, mission_type, closed_on) VALUES\n" + rows(ms) + ";\n")

    out.append("""
-- ---------------------------------------------------------------------------
-- 8. Consular jurisdiction: which mission serves the diaspora in which country (M:N over time)
-- ---------------------------------------------------------------------------
CREATE TABLE ref.mission_accreditation (
    mission_code    varchar(10) NOT NULL REFERENCES ref.org_unit(org_code),
    country_iso3    char(3)     NOT NULL REFERENCES ref.country(iso3),
    is_resident     boolean     NOT NULL,      -- the mission is located in this country
    basis           varchar(12) NOT NULL CHECK (basis IN ('RESIDENT','PUBLISHED','RULE')),
    effective_from  date NOT NULL DEFAULT '2018-01-01',
    effective_to    date NOT NULL DEFAULT '9999-12-31',
    PRIMARY KEY (mission_code, country_iso3, effective_from)
);
COMMENT ON TABLE ref.mission_accreditation IS 'Consular jurisdiction of each mission. RESIDENT and PUBLISHED rows follow public lists; RULE rows are an ILLUSTRATIVE assignment (same subregion, then region).';
INSERT INTO ref.mission_accreditation (mission_code, country_iso3, is_resident, basis, effective_to)
SELECT org_code, country_iso3, true, 'RESIDENT', coalesce(closed_on - 1, '9999-12-31')
FROM ref.org_unit WHERE org_type IN ('MISSION','CONSULATE') AND mission_type <> 'PERMANENT_MISSION';
""")
    out.append("INSERT INTO ref.mission_accreditation (mission_code, country_iso3, is_resident, basis)\n"
               "SELECT v.m, v.c, false, 'PUBLISHED' FROM (VALUES\n" + rows(n.EXPLICIT_ACCREDITATIONS) + "\n) AS v(m, c)\n"
               "WHERE NOT EXISTS (SELECT 1 FROM ref.mission_accreditation a WHERE a.country_iso3 = v.c);\n")
    out.append("""
-- Belgium after the Brussels closure: assigned to The Hague (ILLUSTRATIVE).
INSERT INTO ref.mission_accreditation (mission_code, country_iso3, is_resident, basis, effective_from)
SELECT 'M-HAG', 'BEL', false, 'RULE', closed_on FROM ref.org_unit WHERE org_code = 'M-BRU';

-- Every other country: nearest mission by subregion, else by region (deterministic, ILLUSTRATIVE).
WITH m AS (
  SELECT o.org_code, c.region, c.subregion, row_number() OVER (PARTITION BY c.subregion ORDER BY o.org_code) AS rk_sub,
         row_number() OVER (PARTITION BY c.region ORDER BY o.org_code) AS rk_reg
  FROM ref.org_unit o JOIN ref.country c ON c.iso3 = o.country_iso3
  WHERE o.org_type IN ('MISSION','CONSULATE') AND o.mission_type <> 'PERMANENT_MISSION' AND o.closed_on IS NULL
    AND o.country_iso3 <> 'RWA'
), todo AS (
  SELECT c.iso3, c.region, c.subregion FROM ref.country c
  WHERE NOT c.is_special AND c.iso3 <> 'RWA'
    AND NOT EXISTS (SELECT 1 FROM ref.mission_accreditation a WHERE a.country_iso3 = c.iso3)
)
INSERT INTO ref.mission_accreditation (mission_code, country_iso3, is_resident, basis)
SELECT coalesce((SELECT m.org_code FROM m WHERE m.subregion = t.subregion AND m.rk_sub = 1),
                (SELECT m.org_code FROM m WHERE m.region = t.region AND m.rk_reg = 1),
                CASE t.region WHEN 'Oceania' THEN 'M-SIN' WHEN 'Americas' THEN 'M-WAS' WHEN 'Europe' THEN 'M-PAR'
                              WHEN 'Asia' THEN 'M-AUH' ELSE 'M-ADD' END),
       t.iso3, false, 'RULE'
FROM todo t;
""")

    # ------------------------------------------------------------------ capabilities
    cap = []
    for otype, services in n.CAPABILITIES.items():
        for svc, level in services:
            cap.append((otype, svc, level))
    out.append("""
-- ---------------------------------------------------------------------------
-- 9. Service capability per office (drives the factless coverage fact). ASSUMPTION, illustrative.
-- ---------------------------------------------------------------------------
CREATE TABLE ref.org_service_capability (
    org_code        varchar(10) NOT NULL REFERENCES ref.org_unit(org_code),
    service_code    varchar(20) NOT NULL REFERENCES ref.service(service_code),
    capability      varchar(12) NOT NULL CHECK (capability IN ('FULL','ENROLMENT','ON_ARRIVAL','COLLECTION')),
    effective_from  date NOT NULL DEFAULT '2018-01-01',
    effective_to    date NOT NULL DEFAULT '9999-12-31',
    PRIMARY KEY (org_code, service_code, effective_from)
);
""")
    out.append("INSERT INTO ref.org_service_capability (org_code, service_code, capability, effective_to)\n"
               "SELECT o.org_code, v.svc, v.cap, coalesce(o.closed_on - 1, '9999-12-31')\n"
               "FROM ref.org_unit o JOIN (VALUES\n" + rows(cap) + "\n) AS v(otype, svc, cap) ON v.otype = o.org_type\n"
               "WHERE coalesce(o.mission_type, '') <> 'PERMANENT_MISSION'\n"
               "  AND NOT EXISTS (SELECT 1 FROM ref.border_post b WHERE b.post_code = o.org_code AND b.operational_status = 'PLANNED');\n")

    # ------------------------------------------------------------------ holidays
    hol = [(d, name) for y in range(2015, 2031) for d, name in n.rwanda_holidays(y)]
    out.append("""
-- ---------------------------------------------------------------------------
-- 10. Public holidays (fixed and Easter-based dates; Eid dates ILLUSTRATIVE; in-lieu days not modelled)
-- ---------------------------------------------------------------------------
CREATE TABLE ref.public_holiday (
    holiday_date  date PRIMARY KEY,
    holiday_name  varchar(60) NOT NULL
);
""")
    # two holidays can coincide (e.g. Eid on 7 April): keep the first name, mark both
    seen: dict[date, str] = {}
    for d, name in hol:
        seen[d] = seen[d] + " / " + name if d in seen else name
    out.append("INSERT INTO ref.public_holiday VALUES\n" + rows(sorted(seen.items())) + ";\n")

    # ------------------------------------------------------------------ fx
    fx = []
    for cur in sorted(n.FX_BASE):
        if cur == "USD":
            continue
        for y in range(2022, 2028):
            for mth in range(1, 13):
                fx.append((date(y, mth, 1), cur, n.fx_rate(cur, date(y, mth, 1))))
    out.append("\n-- 11. ILLUSTRATIVE monthly exchange rates for mission currencies (NOT official rates)\n")
    out.append("INSERT INTO ref.fx_rate VALUES\n" + rows(fx) + ";\n")
    return "".join(out)


HEADER = """-- =============================================================================
-- Migration V3: DGIE SERVICE NETWORK REFERENCE DATA (schema ref)
-- GENERATED by database/tools/generate_network_reference.py from common/network.py. DO NOT EDIT.
-- -----------------------------------------------------------------------------
-- VERIFIED (see docs/research/02-service-network-research.md): entry-point names, the list
--   of missions abroad, provinces and districts, the Rusizi II OSBP hand-over date.
-- ASSUMPTION: one immigration office per district, district of the posts added here, the
--   services each office type offers, consular jurisdiction assigned by rule.
-- FICTIONAL / ILLUSTRATIVE: every code, coordinates (rounded), FX rates and Eid dates.
-- =============================================================================
"""

if __name__ == "__main__":
    OUT.write_text(build(), encoding="utf-8")
    print(f"wrote {OUT.relative_to(ROOT)} ({OUT.stat().st_size:,} bytes)")
