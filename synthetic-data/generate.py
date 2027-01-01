"""RIDWIP synthetic data generator.

Produces ENTIRELY FICTIONAL data for the mock source systems:

* relational rows in the mock source database (visa, passport, permit, border, nationality)
* CSV payment files + SHA-256 manifests in the landing zone (secure-file-transfer simulation)
* JSON-lines flight-level API aggregate events (event-stream simulation)
* ground truth (synthetic_truth.person_record) so tests can measure entity resolution

Nothing here is derived from real people or real records. Names are random combinations
from generic lists, document numbers use the fictional prefixes "ZX"/"F9" and the national
IDs use the fictional prefix "99". Carrier codes are fictional. Volumes are illustrative
scales, NOT estimates of DGIE workloads.

Deliberate data-quality defects (so the DQ framework has something to find):
  alpha-2 / variant nationality codes (standardisation), invalid codes (quarantine),
  missing birth dates, decision-before-submission timestamps, wrong fees,
  duplicate applicant registrations, border double scans, late-arriving border
  records, unknown border-post codes, inverted permit validity ranges,
  payment reversals and orphan payment references, re-transmitted API messages.

Usage::

    python synthetic-data/generate.py --scale small            # 1,000 border movements
    python synthetic-data/generate.py --scale medium           # 100,000
    python synthetic-data/generate.py --scale large            # 1,000,000
    python synthetic-data/generate.py --increment              # one more day of activity + updates
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import random
import sys
import time
import uuid
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import psycopg

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from common.config import Settings, get_settings  # noqa: E402
from common import network as net  # noqa: E402
from zoneinfo import ZoneInfo  # noqa: E402

KIGALI = timezone(timedelta(hours=2))  # Africa/Kigali is UTC+2 with no DST
SCALES = {"tiny": 400, "small": 1_000, "medium": 100_000, "large": 1_000_000}
START = date(2023, 1, 1)
END = date(2026, 11, 30)

GIVEN = ["Aline", "Eric", "Grace", "Jean", "Claudine", "Patrick", "Diane", "Emmanuel", "Josiane", "Olivier",
         "Amina", "Peter", "Sarah", "David", "Fatou", "Kwame", "Liu", "Mei", "Arjun", "Priya", "Lucas",
         "Sofia", "Noah", "Emma", "Ahmed", "Leila", "Ivan", "Anna", "Mateo", "Chloé", "Samuel", "Ruth",
         "Brian", "Esther", "Moses", "Joy", "Hassan", "Zawadi", "Kofi", "Nia", "Théo", "Inès", "Yuki", "Hana"]
FAMILY = ["Mugisha", "Uwase", "Niyonzima", "Habimana", "Ingabire", "Nshimiyimana", "Mukamana", "Hakizimana",
          "Okello", "Kamau", "Mwangi", "Ndayishimiye", "Kabila", "Banda", "Mensah", "Okafor", "Diallo",
          "Smith", "Johnson", "Martin", "Bernard", "Müller", "Schmidt", "Rossi", "García", "Wang", "Li",
          "Zhang", "Patel", "Sharma", "Kim", "Sato", "Silva", "Santos", "Novak", "Ivanova", "Haddad", "Yilmaz"]

# (iso3, weight, alpha2); weights are illustrative
NATIONALITIES = [("UGA", 14, "UG"), ("COD", 16, "CD"), ("BDI", 8, "BI"), ("KEN", 7, "KE"), ("TZA", 6, "TZ"),
                 ("SSD", 1, "SS"), ("ETH", 2, "ET"), ("NGA", 3, "NG"), ("GHA", 1, "GH"), ("ZAF", 2, "ZA"),
                 ("CMR", 1, "CM"), ("SEN", 1, "SN"), ("EGY", 1, "EG"), ("USA", 6, "US"), ("GBR", 4, "GB"),
                 ("FRA", 3, "FR"), ("DEU", 3, "DE"), ("BEL", 3, "BE"), ("NLD", 2, "NL"), ("ITA", 1, "IT"),
                 ("CHN", 4, "CN"), ("IND", 4, "IN"), ("JPN", 1, "JP"), ("KOR", 1, "KR"), ("TUR", 1, "TR"),
                 ("ARE", 1, "AE"), ("CAN", 2, "CA"), ("AUS", 1, "AU"), ("BRA", 1, "BR"), ("SWE", 1, "SE")]
EAC = {"UGA", "COD", "BDI", "KEN", "TZA", "SSD", "SOM", "RWA"}
AFRICA = EAC | {"ETH", "NGA", "GHA", "ZAF", "CMR", "SEN", "EGY"}

# Every operational entry point of the national network (common/network.py), plus ZZZ = unknown post code defect.
POSTS = [(p.code, p.weight, p.transport) for p in net.POSTS if p.status == "OPERATIONAL" and p.weight > 0] + \
        [("ZZZ", 0.2, "ROAD")]
POST_NEIGHBOUR = {p.code: p.neighbour for p in net.POSTS if p.neighbour} | {"ZZZ": "COD"}
# SCENARIOS planted in the synthetic data so that the insight engine has something real to find
# (documented, fictional events; they only use the service-network random stream):
#   * a visitor surge with longer waits at the Rubavu offices in the last month of data;
#   * diplomatic bags to the London mission held about 9 extra days from July 2026.
SCENARIO_SURGE_OFFICES = ["PO-RBV", "PO-RBV", "DO-WE-RUB"]
SCENARIO_POUCH_MISSION, SCENARIO_POUCH_FROM = "M-LON", date(2026, 7, 1)
OFFICES = ["PO-KGL"] * 6 + ["PO-HUY", "PO-MUS", "PO-RBV", "PO-NYG"]
DISTRICTS = ["KG-GAS", "KG-KIC", "KG-NYR", "SO-HUY", "NO-MUS", "WE-RUB", "EA-NYA", "EA-RWA", "SO-MUH", "WE-RUS"]
AIRPORTS = ["NBO", "EBB", "DAR", "ADD", "DXB", "DOH", "BRU", "AMS", "IST", "JNB", "LOS", "ACC", "BJM", "FIH"]
CARRIERS = ["XQ", "ZK", "YR", "QJ"]  # fictional carrier codes

VISA_FEES = {"TOUR": 50, "TRAN": 30, "BUS": 50, "EATV": 100, "CONF": 30}
PERMIT_CLASSES = [("TR", 30, 100), ("PR", 5, 300), ("DEP", 15, 50), ("EMP", 35, 150), ("INV", 8, 200), ("SELF", 7, 150)]
PASSPORT_FEES = {"ORD": 75000, "SRV": 50000, "DIP": 0}
ROUTES = [("NATURALISATION", 45), ("MARRIAGE", 30), ("ADOPTION", 5), ("STATELESSNESS", 5), ("REACQUISITION", 15)]


@dataclass
class Person:
    pid: int
    given: str
    family: str
    dob: date | None
    sex: str
    nat: str
    nat2: str
    passport: str
    nid: str = ""          # national ID (citizens only; fictional prefix 99)


def day_weights(days: list[date]) -> list[float]:
    """Trend (+8%/yr) x seasonality (Jun–Aug, Dec peaks) x weekday pattern. Illustrative."""
    w = []
    for d in days:
        trend = 1 + 0.08 * ((d - START).days / 365.25)
        season = 1 + 0.25 * math.cos((d.month - 7.5) / 12 * 2 * math.pi) + (0.2 if d.month == 12 else 0)
        weekday = {5: 1.15, 6: 0.85}.get(d.weekday(), 1.0)
        w.append(trend * season * weekday)
    return w


def cumulative(weights: list[float]) -> list[float]:
    acc, out = 0.0, []
    for x in weights:
        acc += x
        out.append(acc)
    return out


class Generator:
    def __init__(self, settings: Settings, scale: str, seed: int):
        self.s = settings
        self.movements = SCALES[scale]
        self.rng = random.Random(seed)
        self.days = [START + timedelta(days=i) for i in range((END - START).days + 1)]
        self.cum = cumulative(day_weights(self.days))
        self.landing = settings.landing_dir
        self.payments: list[tuple] = []
        self.truth: list[tuple] = []
        # The service-network data uses its own random stream so the legacy streams (and the
        # entity-resolution truth they produce) are unchanged by the network extension.
        self.net = random.Random(seed + 7)
        self.overseas_apps: list[tuple] = []     # (app_ref, mission_code, submitted, status, issued_at, nid)
        district_w = {"KG-GAS": 5, "KG-KIC": 4, "KG-NYR": 4, "WE-RUB": 2, "SO-HUY": 1.5, "NO-MUS": 1.5,
                      "EA-NYA": 1.2, "WE-RUS": 1.5, "SO-MUH": 1.2, "EA-RWA": 1.0, "EA-BUG": 1.2}
        self.district_offices = [net.district_office_code(d[0]) for d in net.DISTRICTS]
        self.district_w = [district_w.get(d[0], 0.6) for d in net.DISTRICTS]

    # -- helpers --------------------------------------------------------
    def pick_days(self, k: int) -> list[date]:
        return self.rng.choices(self.days, cum_weights=self.cum, k=k)

    def local_ts(self, d: date, hour_profile: str = "office") -> datetime:
        r = self.rng
        if hour_profile == "air":
            hour = r.choice([1, 2, 6, 7, 8, 9, 13, 14, 17, 19, 20, 21, 22, 23])
        elif hour_profile == "land":
            hour = min(21, max(6, int(r.gauss(12, 3.5))))
        else:
            hour = min(17, max(8, int(r.gauss(11, 2.5))))
        return datetime(d.year, d.month, d.day, hour, r.randrange(60), r.randrange(60), tzinfo=KIGALI)

    def person(self, pid: int, nat: str, nat2: str) -> Person:
        r = self.rng
        dob = date(r.randint(1950, 2008), r.randint(1, 12), r.randint(1, 28))
        prefix = "ZX" if nat == "RWA" else "F9"
        return Person(pid, r.choice(GIVEN), r.choice(FAMILY), dob, r.choice("MF"), nat, nat2,
                      f"{prefix}{r.randrange(10**7):07d}")

    # -- populations -----------------------------------------------------
    def build_people(self) -> None:
        r, m = self.rng, self.movements
        nat_codes = [n for n, _, _ in NATIONALITIES]
        nat_w = [w for _, w, _ in NATIONALITIES]
        alpha2 = {n: a for n, _, a in NATIONALITIES}
        self.foreigners = []
        for i in range(max(200, int(m * 0.12))):
            nat = r.choices(nat_codes, nat_w)[0]
            self.foreigners.append(self.person(1_000_000 + i, nat, alpha2[nat]))
        self.citizens = [self.person(5_000_000 + i, "RWA", "RW") for i in range(max(100, int(m * 0.05)))]
        for c in self.citizens:
            c.passport = ""  # citizens get passport numbers when a passport is issued
            # One national ID per citizen, used by the passport system AND on ID-card border crossings.
            c.nid = f"99{c.dob.year}{(c.pid * 104729) % 10**10:010d}"

    # -- source systems --------------------------------------------------------
    def visa(self, conn) -> None:
        r = self.rng
        n_apps = max(150, int(self.movements * 0.15))
        candidates = [p for p in self.foreigners if p.nat not in EAC]
        applicants: dict[int, tuple] = {}
        apps = []
        next_applicant = 100_000
        by_person: dict[int, int] = {}
        for i, d in enumerate(self.pick_days(n_apps)):
            p = r.choice(candidates)
            # 3% of repeat applicants register again under a new applicant_id (duplicate registration)
            if p.pid in by_person and r.random() > 0.03:
                aid = by_person[p.pid]
            else:
                aid = next_applicant
                next_applicant += 1
                by_person.setdefault(p.pid, aid)
                code = p.nat
                u = r.random()
                if u < 0.15:
                    code = p.nat2                 # alpha-2 (standardisable)
                elif u < 0.155:
                    code = r.choice(["XYZ", "R0", "??"])  # invalid -> quarantine
                dob = None if r.random() < 0.02 else p.dob
                created = self.local_ts(d) - timedelta(days=r.randint(0, 3))
                applicants[aid] = (aid, f"{p.given} {p.family}".upper() if r.random() < 0.3 else f"{p.given} {p.family}",
                                   dob, p.sex, code, p.passport, f"user{aid}@example.invalid",
                                   created.replace(tzinfo=None), created.replace(tzinfo=None))
                self.truth.append((p.pid, "visa", str(aid)))
            vtype = "AUV" if p.nat in AFRICA else r.choices(["TOUR", "BUS", "TRAN", "EATV", "CONF"], [60, 20, 8, 7, 5])[0]
            channel = "ONLINE" if r.random() < 0.6 else "ARRIVAL"
            port = "KGL" if channel == "ARRIVAL" and r.random() < 0.85 else (r.choice(["GTN", "RSM", "RBG", "KGT"]) if channel == "ARRIVAL" else None)
            submitted = self.local_ts(d, "air" if channel == "ARRIVAL" else "office")
            fee = 0 if (vtype == "AUV" and d >= date(2024, 1, 1)) else (50 if vtype == "AUV" else VISA_FEES[vtype])
            if r.random() < 0.01:
                fee = fee + r.choice([5, 10, 20])      # wrong fee (accuracy defect)
            recent = (END - d).days < 7
            if recent and channel == "ONLINE" and r.random() < 0.7:
                status, decision = r.choice(["SUBMITTED", "UNDER_REVIEW"]), None
            else:
                lag = timedelta(minutes=r.randint(5, 40)) if channel == "ARRIVAL" else timedelta(hours=r.lognormvariate(3.3, 0.8))
                decision = submitted + lag
                if r.random() < 0.003:
                    decision = submitted - timedelta(hours=r.randint(1, 48))   # sequence defect
                approved = r.random() < 0.93
                status = ("ISSUED" if r.random() < 0.9 else "APPROVED") if approved else "REJECTED"
            app_id = 10_000_000 + i
            upd = (decision or submitted)
            apps.append((app_id, aid, vtype, channel, port, submitted.replace(tzinfo=None), status,
                         decision.replace(tzinfo=None) if decision else None, fee, upd.replace(tzinfo=None)))
            if fee > 0:
                self.payments.append(("VISA", str(app_id), fee, "USD", submitted))
        with conn.cursor() as cur:
            with cur.copy("COPY visa_sys.applicant FROM STDIN") as cp:
                for row in applicants.values():
                    cp.write_row(row)
            with cur.copy("COPY visa_sys.visa_application FROM STDIN") as cp:
                for row in apps:
                    cp.write_row(row)

    def passports(self, conn) -> None:
        r = self.rng
        n = max(60, int(self.movements * 0.04))
        citizens_rows, apps = {}, []
        for i, d in enumerate(self.pick_days(n)):
            c = r.choice(self.citizens)
            if c.pid not in citizens_rows:
                nid = c.nid
                citizens_rows[c.pid] = (c.pid, nid, c.family, c.given, c.dob, "MALE" if c.sex == "M" else "FEMALE",
                                        r.choice(["Gasabo", "Kicukiro", "Nyarugenge", "Huye", "Musanze", "Rubavu"]),
                                        self.local_ts(d) - timedelta(days=400))
                self.truth.append((c.pid, "passport", str(c.pid)))
            cat = r.choices(["ORD", "SRV", "DIP"], [97, 2.5, 0.5])[0]
            submitted = self.local_ts(d)
            recent = (END - d).days < 21
            if recent and r.random() < 0.6:
                status, changed, issued, number = r.choice(["RECEIVED", "ENROLLED"]), submitted + timedelta(days=1), None, None
            elif r.random() < 0.02:
                status, changed, issued, number = "REJECTED", submitted + timedelta(days=r.randint(2, 15)), None, None
            else:
                changed = submitted + timedelta(days=max(1.0, r.lognormvariate(1.9, 0.5)))
                if r.random() < 0.9:
                    number = f"ZX{r.randrange(10**7):07d}"
                    status, issued = "ISSUED", changed
                    c.passport = number
                else:
                    status, issued, number = "PRINTED", None, None
            ref = f"PA-{d.year}-{i:07d}"
            office = r.choice(OFFICES)              # legacy draw kept: preserves the main random stream
            office = self.passport_service_point(d, office)
            if office.startswith("M-") and cat == "ORD":
                self.overseas_apps.append((ref, office, submitted, status, issued, c.nid))
            apps.append((ref, c.pid, cat, office, submitted, status, changed, issued, number,
                         PASSPORT_FEES[cat], changed))
            if PASSPORT_FEES[cat] > 0:
                self.payments.append(("PASSPORT", ref, PASSPORT_FEES[cat], "RWF", submitted))
        with conn.cursor() as cur:
            with cur.copy("COPY passport_sys.citizen FROM STDIN") as cp:
                for row in citizens_rows.values():
                    cp.write_row(row)
            with cur.copy("COPY passport_sys.passport_application FROM STDIN") as cp:
                for row in apps:
                    cp.write_row(row)

    def permits(self, conn) -> None:
        r = self.rng
        n = max(40, int(self.movements * 0.02))
        pool = self.foreigners[: max(60, len(self.foreigners) // 5)]
        residents, apps = {}, []
        classes = [c for c, _, _ in PERMIT_CLASSES]
        weights = [w for _, w, _ in PERMIT_CLASSES]
        fees = {c: f for c, _, f in PERMIT_CLASSES}
        for i, d in enumerate(self.pick_days(n)):
            p = r.choice(pool)
            if p.pid not in residents:
                residents[p.pid] = (p.pid, p.family, p.given, p.dob, p.sex, p.nat, p.passport,
                                    r.choice(["ICT", "Education", "Health", "Construction", "Hospitality", "Finance", "NGO"]),
                                    self.local_ts(d) - timedelta(days=30))
                self.truth.append((p.pid, "permit", str(p.pid)))
            cls = r.choices(classes, weights)[0]
            submitted = self.local_ts(d)
            if (END - d).days < 30 and r.random() < 0.6:
                code, decision, vf, vt = "P", None, None, None
            else:
                decision = submitted + timedelta(days=max(2.0, r.lognormvariate(2.8, 0.6)))
                code = "A" if r.random() < 0.92 else "R"
                vf = decision.date() if code == "A" else None
                vt = (vf + timedelta(days=730)) if vf else None
                if vf and r.random() < 0.003:
                    vt = vf - timedelta(days=10)       # inverted validity defect
            pid = 20_000_000 + i
            apps.append((pid, p.pid, cls, submitted, code, decision, vf, vt, fees[cls], "USD", decision or submitted))
            self.payments.append(("WORK_PERMIT" if cls in ("EMP", "INV", "SELF") else "RES_PERMIT", str(pid), fees[cls], "USD", submitted))
        self.residents = residents
        with conn.cursor() as cur:
            with cur.copy("COPY permit_sys.foreign_resident FROM STDIN") as cp:
                for row in residents.values():
                    cp.write_row(row)
            with cur.copy("COPY permit_sys.permit_application FROM STDIN") as cp:
                for row in apps:
                    cp.write_row(row)

    def citizenship(self, conn) -> None:
        r = self.rng
        n = max(10, int(self.movements * 0.002))
        res_ids = list(self.residents)
        rows = []
        for i, d in enumerate(self.pick_days(n)):
            route = r.choices([x for x, _ in ROUTES], [w for _, w in ROUTES])[0]
            out_date = d + timedelta(days=r.randint(90, 400))
            outcome = "PENDING" if out_date > END else ("GRANTED" if r.random() < 0.7 else "REFUSED")
            rows.append((30_000_000 + i, r.choice(res_ids), route, d, outcome,
                         None if outcome == "PENDING" else out_date,
                         datetime.combine(min(out_date, END), datetime.min.time(), KIGALI)))
        with conn.cursor() as cur:
            with cur.copy("COPY nationality_sys.citizenship_case FROM STDIN") as cp:
                for row in rows:
                    cp.write_row(row)

    # -- service network ---------------------------------------------------
    def passport_service_point(self, d: date, legacy: str) -> str:
        """Where the application was enrolled: regional office (legacy code), one of the 30 district
        offices, or (diaspora) a mission abroad after applying on Irembo. Shares are ILLUSTRATIVE."""
        u = self.net.random()
        if u < 0.14:
            missions = net.consular_missions(on=d)
            return self.net.choices([m.code for m in missions], [m.weight for m in missions])[0]
        if u < 0.42:
            return self.net.choices(self.district_offices, self.district_w)[0]
        return legacy

    @staticmethod
    def mission_local(ts: datetime, tz: str) -> datetime:
        """Naive wall-clock time at the mission (the consular system stores no zone)."""
        return ts.astimezone(ZoneInfo(tz)).replace(tzinfo=None)

    def office_hours_ts(self, d: date, tz: str, mean_hour: float = 10.5) -> datetime:
        n = self.net
        minute = int(min(16.5, max(8.0, n.gauss(mean_hour, 2.0))) * 60)
        return datetime(d.year, d.month, d.day, minute // 60, minute % 60, n.randrange(60), tzinfo=ZoneInfo(tz))

    def consular(self, conn) -> tuple[int, int]:
        """Mission case management: biometrics for diaspora passport applications, collection of the
        booklet after the diplomatic pouch arrives, emergency travel documents and NID enrolment."""
        n = self.net
        end_ts = datetime.combine(END, datetime.max.time(), KIGALI)
        requests, dispatches = [], []
        rid = 1

        def add(mission: net.Mission, rtype: str, requested: datetime, irembo: str | None, nid: str | None,
                fee: tuple | None = None, done_at: datetime | None = None, forced_status: str | None = None):
            nonlocal rid
            appt = requested + timedelta(days=n.randint(2, 21), hours=n.randint(0, 5))
            if forced_status:
                status, completed = forced_status, done_at
            elif appt > end_ts:
                status, completed = "BOOKED", None
            else:
                u = n.random()
                if u < 0.07:
                    status, completed = "NO_SHOW", None
                elif u < 0.11:
                    status, completed = "CANCELLED", None
                elif rtype == "NID_ENROLMENT" and u < 0.20:
                    status, completed = "ATTENDED", None
                else:
                    status, completed = "COMPLETED", appt + timedelta(minutes=n.randint(10, 90))
            if done_at is not None and not forced_status:
                appt, completed, status = done_at - timedelta(minutes=n.randint(5, 40)), done_at, "COMPLETED"
            code = mission.code
            if n.random() < 0.003:
                code = "M-ZZZ"                                            # defect: unknown mission
            req_l = self.mission_local(requested, mission.tz)
            appt_l = self.mission_local(appt, mission.tz)
            comp_l = self.mission_local(completed, mission.tz) if completed else None
            if comp_l and n.random() < 0.002:
                comp_l = req_l - timedelta(days=1)                        # defect: completed before requested
            upd = max(x for x in (req_l, appt_l if status != "BOOKED" else None, comp_l) if x)
            requests.append((rid, code, rtype, nid, n.choice(["RW", "RWA", "RWA"]), irembo, req_l,
                             appt_l, comp_l, status, fee[0] if fee else None, fee[1] if fee else None, upd))
            rid += 1

        by_code = net.MISSION_BY_CODE
        pouch_seq = 0
        for ref, mcode, submitted, status, issued, nid in self.overseas_apps:
            m = by_code[mcode]
            requested = submitted + timedelta(hours=n.randint(1, 12))
            if status == "RECEIVED":                     # biometrics not yet captured: appointment pending
                add(m, "PASSPORT_BIOMETRICS", requested, ref, nid)
            else:                                        # captured at the mission before the booklet is printed
                done = submitted + timedelta(hours=n.randint(20, 96))
                if issued is not None:
                    done = min(done, issued - timedelta(hours=2))
                add(m, "PASSPORT_BIOMETRICS", requested, ref, nid, done_at=done)
            if status != "ISSUED" or issued is None:
                continue
            # Booklets travel in the weekly diplomatic bag (Thursday) from Kigali to the mission.
            printed = issued
            dispatched = printed + timedelta(days=(3 - printed.weekday()) % 7 or 7, hours=n.randint(1, 6))
            far = m.region in ("CONT-AME", "CONT-ASI")
            transit = timedelta(days=max(2.0, n.lognormvariate(2.2 if far else 1.8, 0.35)))
            if mcode == SCENARIO_POUCH_MISSION and dispatched.date() >= SCENARIO_POUCH_FROM:
                transit += timedelta(days=9)                    # SCENARIO: bags held in transit (see SCENARIOS)
            received = dispatched + transit
            collected = received + timedelta(days=max(0.2, n.lognormvariate(1.8, 0.8)))
            pouch_seq += 1
            pouch = f"DB-{dispatched:%Y%W}-{mcode[2:]}"
            if dispatched > end_ts:
                st, dispatched, received, collected = "PRINTED", None, None, None
            elif received > end_ts:
                st, received, collected = "IN_TRANSIT", None, None
            elif collected > end_ts:
                st, collected = "AT_MISSION", None
            elif n.random() < 0.01:
                st, collected = "RETURNED", None
            else:
                st = "COLLECTED"
            if received and n.random() < 0.003:
                received = dispatched - timedelta(hours=6)                # defect: milestone out of order
            upd = max(x for x in (printed, dispatched, received, collected) if x)
            dispatches.append((pouch_seq, ref, mcode, pouch, printed, dispatched, received, collected, st, upd))
            if collected is not None and st == "COLLECTED":
                add(m, "PASSPORT_COLLECTION", received + timedelta(hours=2), ref, nid, done_at=collected)

        # Emergency travel documents and diaspora NID enrolment, by mission demand.
        missions = net.consular_missions()
        weights = [mm.weight for mm in missions]
        k = max(40, int(self.movements * 0.025))
        for d in self.pick_days_net(k):
            live = [mm for mm in missions if mm.is_open(d)]
            m = n.choices(live, [mm.weight for mm in live])[0] if len(live) != len(missions) else n.choices(missions, weights)[0]
            requested = self.office_hours_ts(d, m.tz)
            if n.random() < 0.55:
                usd = 50.0
                local = round(usd * net.fx_rate(m.currency, date(d.year, d.month, 1)), 2)
                if n.random() < 0.002:
                    local = -local                                         # defect: negative fee
                add(m, "ETD", requested, None, None, fee=(local, m.currency))
            else:
                add(m, "NID_ENROLMENT", requested, None, None)

        with conn.cursor() as cur:
            with cur.copy("COPY consular_sys.mission_request (request_id, mission_code, request_type, applicant_nid, "
                          "applicant_nationality, irembo_ref, requested_at, appointment_at, completed_at, status, "
                          "fee_local, fee_currency, updated_at) FROM STDIN") as cp:
                for row in requests:
                    cp.write_row(row)
            with cur.copy("COPY consular_sys.document_dispatch (dispatch_id, app_ref, mission_code, pouch_ref, printed_at, "
                          "dispatched_at, received_at, collected_at, status, updated_at) FROM STDIN") as cp:
                for row in dispatches:
                    cp.write_row(row)
        return len(requests), len(dispatches)

    def pick_days_net(self, k: int, working_only: bool = False) -> list[date]:
        days = self.net.choices(self.days, cum_weights=self.cum, k=k)
        if working_only:
            days = [self._next_working(d) for d in days]
            days = [d if d <= END else self._prev_working(END) for d in days]
        return days

    @staticmethod
    def _prev_working(d: date) -> date:
        while not net.is_rwanda_working_day(d):
            d -= timedelta(days=1)
        return d

    @staticmethod
    def _next_working(d: date) -> date:
        while not net.is_rwanda_working_day(d):
            d += timedelta(days=1)
        return d

    def queue_points(self) -> tuple[list[tuple[str, str, str]], list[float]]:
        """(office_code, office_type, timezone) with illustrative footfall weights."""
        pts, w = [("HQ", "HQ", "Africa/Kigali")], [6.0]
        for code, otype, district, _ in net.domestic_offices():
            pts.append((code, otype, "Africa/Kigali"))
            if code in ("PO-KGL", "SD-RDB"):
                w.append(14.0 if code == "PO-KGL" else 5.0)
            elif otype == "PASSPORT_OFFICE":
                w.append(3.0)
            else:
                w.append(self.district_w[self.district_offices.index(code)])
        for p in net.POSTS:
            if p.status == "OPERATIONAL" and p.weight >= 1:
                pts.append((p.code, "BORDER_POST", "Africa/Kigali"))
                w.append(p.weight / 6)
        for m in net.consular_missions():
            pts.append((m.code, "MISSION" if m.kind != "CONSULATE_GENERAL" else "CONSULATE", m.tz))
            w.append(m.weight * 0.12)
        return pts, w

    def queue(self, conn, k: int | None = None, day_choices: list[date] | None = None, first_id: int = 1,
              until: date = END) -> int:
        """Visitor tickets at every service point (domestic offices, posts, missions), working days only."""
        n = self.net
        pts, w = self.queue_points()
        k = k or max(300, int(self.movements * 0.35))
        days = day_choices or self.pick_days_net(k, working_only=True)
        end_ts = datetime.combine(until, datetime.max.time(), KIGALI)   # tickets still open at extraction
        written = 0
        with conn.cursor() as cur:
            with cur.copy("COPY queue_sys.service_ticket (ticket_id, office_code, service_code, issued_at, called_at, "
                          "closed_at, outcome, counter_no, updated_at) FROM STDIN") as cp:
                for i, d in enumerate(days):
                    code, otype, tz = n.choices(pts, w)[0]
                    m = net.MISSION_BY_CODE.get(code)
                    if m and not m.is_open(d):                    # not yet opened, or closed
                        code, otype, tz = "PO-KGL", "PASSPORT_OFFICE", "Africa/Kigali"
                    services = net.CAPABILITIES[otype]
                    service = n.choice(services)[0]
                    busy = 1.0 + (0.6 if code in ("PO-KGL", "HQ") else 0.0)
                    issued = self.office_hours_ts(d, tz, 10.0)
                    wait = timedelta(minutes=max(1.0, n.lognormvariate(2.7, 0.6) * busy))
                    serve = timedelta(minutes=max(2.0, n.lognormvariate(2.3, 0.45)))
                    u = n.random()
                    if issued + wait > end_ts:
                        called, closed, outcome = None, None, "OPEN"
                    elif u < 0.06:
                        called, closed, outcome = None, issued + timedelta(hours=3), "NO_SHOW"
                    elif u < 0.09:
                        called, closed, outcome = issued + wait, issued + wait + timedelta(minutes=3), "REDIRECTED"
                    else:
                        called, closed, outcome = issued + wait, issued + wait + serve, "SERVED"
                    if closed and called and n.random() < 0.003:
                        closed = called - timedelta(minutes=5)                     # defect: out of sequence
                    if n.random() < 0.002:
                        code = "DO-XX-ZZZ"                                         # defect: unknown office
                    upd = max(x for x in (issued, called, closed) if x)
                    cp.write_row((first_id + i, code, service, issued, called, closed, outcome,
                                  n.randint(1, 8) if called else None, upd))
                    written += 1
        return written

    def scenario_surge(self, conn, first_id: int) -> int:
        """SCENARIO: a surge of visitors at the Rubavu offices in the last month (for example after a
        regional event), with longer waits. Planted so that the insight engine has a real signal to
        find; it is documented in SCENARIOS and is not a claim about real events."""
        n = self.net
        k = int(self.movements * 0.003)
        month = [END - timedelta(days=i) for i in range(END.day)]
        days = [d for d in month if net.is_rwanda_working_day(d)]
        if not k or not days:
            return 0
        end_ts = datetime.combine(END, datetime.max.time(), KIGALI)
        with conn.cursor() as cur:
            with cur.copy("COPY queue_sys.service_ticket (ticket_id, office_code, service_code, issued_at, called_at, "
                          "closed_at, outcome, counter_no, updated_at) FROM STDIN") as cp:
                for i in range(k):
                    code = n.choice(SCENARIO_SURGE_OFFICES)
                    otype = "PASSPORT_OFFICE" if code.startswith("PO-") else "DISTRICT_OFFICE"
                    service = n.choice(net.CAPABILITIES[otype])[0]
                    issued = self.office_hours_ts(n.choice(days), "Africa/Kigali", 10.0)
                    wait = timedelta(minutes=max(5.0, n.lognormvariate(3.4, 0.5)))
                    serve = timedelta(minutes=max(2.0, n.lognormvariate(2.3, 0.45)))
                    if issued + wait > end_ts:
                        called, closed, outcome = None, None, "OPEN"
                    elif n.random() < 0.12:
                        called, closed, outcome = None, issued + timedelta(hours=3), "NO_SHOW"
                    else:
                        called, closed, outcome = issued + wait, issued + wait + serve, "SERVED"
                    upd = max(x for x in (issued, called, closed) if x)
                    cp.write_row((first_id + i, code, service, issued, called, closed, outcome,
                                  n.randint(1, 8) if called else None, upd))
        return k

    def border(self, conn, n_events: int | None = None, day_choices: list[date] | None = None) -> int:
        r = self.rng
        n_events = n_events or self.movements
        post_codes = [p for p, _, _ in POSTS]
        post_w = [w for _, w, _ in POSTS]
        mode_of = {p: m for p, _, m in POSTS}
        trips = max(1, n_events // 2)
        days = day_choices or self.pick_days(trips)
        written = 0
        truth_seen: set[str] = set()
        with conn.cursor() as cur:
            with cur.copy("COPY border_sys.crossing_event (event_id, post_code, direction, event_ts, doc_type, doc_number, "
                          "doc_country, nationality, traveller_dob, traveller_sex, transport_mode, officer_id, created_at) FROM STDIN") as cp:
                for d in days:
                    if written >= n_events:
                        break
                    post = r.choices(post_codes, post_w)[0]
                    citizen = r.random() < 0.35
                    p = r.choice(self.citizens if citizen else self.foreigners)
                    neighbour_trip = post in POST_NEIGHBOUR and (p.nat in EAC)
                    if citizen and not p.passport:
                        doc_type, doc_no = ("ID", p.nid) if neighbour_trip else ("P", f"ZX{(p.pid * 7919) % 10**7:07d}")
                    elif neighbour_trip and r.random() < 0.6:
                        doc_type, doc_no = "ID", (p.nid or f"ID{p.pid:09d}")
                    else:
                        doc_type, doc_no = "P", p.passport
                    key = f"{p.nat}:{doc_no}"
                    if key not in truth_seen:
                        truth_seen.add(key)
                        self.truth.append((p.pid, "border", key))
                    first_dir, second_dir = ("OUT", "IN") if citizen else ("IN", "OUT")
                    t1 = self.local_ts(d, "air" if mode_of[post] == "AIR" else "land")
                    stay = timedelta(hours=r.choice([4, 8, 30, 72, 168, 336])) if neighbour_trip else timedelta(days=r.randint(2, 21))
                    for direction, ts in ((first_dir, t1), (second_dir, t1 + stay)):
                        if written >= n_events or ts.date() > END:
                            break
                        created = ts + timedelta(seconds=r.randint(1, 90))
                        if r.random() < 0.015:
                            created = ts + timedelta(days=r.randint(2, 20))         # late upload
                        dob = None if r.random() < 0.005 else p.dob
                        row = (uuid.UUID(int=r.getrandbits(128), version=4), post, direction, ts, doc_type, doc_no,
                               p.nat, p.nat, dob, p.sex, mode_of[post], f"OF{r.randrange(999):03d}", created)
                        cp.write_row(row)
                        written += 1
                        if r.random() < 0.01 and written < n_events:                 # double scan
                            dup = (uuid.UUID(int=r.getrandbits(128), version=4),) + row[1:3] + \
                                  (ts + timedelta(seconds=r.randint(20, 200)),) + row[4:12] + (created + timedelta(seconds=200),)
                            cp.write_row(dup)
                            written += 1
        return written

    def payment_files(self) -> int:
        r = self.rng
        out = self.landing / "payments"
        out.mkdir(parents=True, exist_ok=True)
        by_month: dict[str, list[list]] = {}
        seq = 0
        for service, ref, amount, cur, ts in self.payments:
            seq += 1
            paid = ts + timedelta(minutes=r.randint(1, 120))
            channel = r.choices(["MOBILE_MONEY", "BANK", "CARD"], [55, 25, 20])[0]
            app_ref = ref if r.random() > 0.01 else f"UNKNOWN-{seq}"                 # orphan reference defect
            row = [f"PAY{seq:010d}", service, app_ref, f"{amount:.2f}", cur, channel, paid.isoformat(), "PAID"]
            by_month.setdefault(paid.strftime("%Y%m"), []).append(row)
            if r.random() < 0.005:                                                   # reversal
                rev = [f"REV{seq:010d}", service, app_ref, f"{-amount:.2f}", cur, channel,
                       (paid + timedelta(days=1)).isoformat(), "REVERSED"]
                by_month.setdefault(paid.strftime("%Y%m"), []).append(rev)
        total = 0
        header = "payment_ref,service_code,application_ref,amount,currency,channel,paid_at,status\n"
        for month, rows in sorted(by_month.items()):
            name = f"payments_{month}.csv"
            body = header + "".join(",".join(x) + "\n" for x in rows)
            (out / name).write_bytes(body.encode("utf-8"))   # exact bytes: the checksum must match
            sha = hashlib.sha256(body.encode("utf-8")).hexdigest()
            (out / f"{name}.manifest.json").write_text(json.dumps({"file": name, "sha256": sha, "rows": len(rows)}), encoding="utf-8")
            total += len(rows)
        return total

    def api_events(self, first: date = START, last: date = END) -> int:
        r = self.rng
        out = self.landing / "api_flight"
        out.mkdir(parents=True, exist_ok=True)
        files: dict[str, list[str]] = {}
        n = 0
        d = first
        while d <= last:
            flights = max(1, int(round(r.gauss(12, 2) * (self.movements / 1_000_000) ** 0.25 * 2)))
            for k in range(flights):
                direction = "IN" if k % 2 == 0 else "OUT"
                flight_no = f"{r.choice(CARRIERS)}{r.randint(100, 999)}"
                sched = datetime(d.year, d.month, d.day, r.choice([1, 6, 8, 13, 17, 20, 22]), r.choice([0, 15, 30, 45]), tzinfo=KIGALI)
                pax = r.randint(40, 260)
                for transmission, count in (("CI_CLOSE", pax), ("OFF_BLOCKS", max(0, pax - r.randint(0, 4)))):
                    msg = {"message_id": hashlib.md5(f"{flight_no}{sched}{direction}{transmission}".encode()).hexdigest(),
                           "flight_no": flight_no, "carrier_code": flight_no[:2], "other_airport": r.choice(AIRPORTS),
                           "scheduled_at": sched.isoformat(), "direction": direction, "transmission": transmission,
                           "passengers_total": count, "crew_total": r.randint(4, 12)}
                    line = json.dumps(msg)
                    files.setdefault(d.strftime("%Y%m"), []).append(line)
                    n += 1
                    if r.random() < 0.02:                     # re-transmission of the same message
                        files[d.strftime("%Y%m")].append(line)
            d += timedelta(days=1)
        for month, lines in files.items():
            (out / f"api_flight_{month}_{first:%d}.jsonl").write_bytes(("\n".join(lines) + "\n").encode("utf-8"))
        return n

    def write_truth(self, conn) -> None:
        with conn.cursor() as cur:
            cur.execute("CREATE TEMP TABLE t (LIKE synthetic_truth.person_record) ON COMMIT DROP")
            with cur.copy("COPY t FROM STDIN") as cp:
                for row in self.truth:
                    cp.write_row(row)
            cur.execute("INSERT INTO synthetic_truth.person_record SELECT * FROM t ON CONFLICT DO NOTHING")

    # -- entry points -----------------------------------------------------------
    def full(self) -> dict:
        t0 = time.time()
        self.build_people()
        with psycopg.connect(self.s.source_dsn()) as conn:
            conn.execute("TRUNCATE visa_sys.visa_application, visa_sys.applicant, passport_sys.passport_application, "
                         "passport_sys.citizen, permit_sys.permit_application, permit_sys.foreign_resident, "
                         "border_sys.crossing_event, nationality_sys.citizenship_case, synthetic_truth.person_record, "
                         "consular_sys.mission_request, consular_sys.document_dispatch, queue_sys.service_ticket")
            self.visa(conn)
            self.passports(conn)      # before border: citizens get passport numbers
            self.permits(conn)
            self.citizenship(conn)
            moved = self.border(conn)
            consular, dispatched = self.consular(conn)
            tickets = self.queue(conn)
            tickets += self.scenario_surge(conn, first_id=tickets + 1)
            self.write_truth(conn)
        for sub in ("payments", "api_flight"):
            d = self.landing / sub
            if d.exists():
                for f in d.iterdir():
                    f.unlink()
        pays = self.payment_files()
        msgs = self.api_events()
        return {"border_events": moved, "payments": pays, "api_messages": msgs, "consular_requests": consular,
                "document_dispatches": dispatched, "queue_tickets": tickets, "seconds": round(time.time() - t0, 1)}


def increment(settings: Settings, seed: int) -> dict:
    """Simulate the next day: new crossings (some late for old dates), decisions on pending
    visa applications, and nationality corrections (drives SCD2)."""
    rng = random.Random(seed + 1)
    now_local = datetime.combine(END + timedelta(days=1), datetime.min.time(), KIGALI) + timedelta(hours=18)
    stats = {}
    with psycopg.connect(settings.source_dsn()) as conn:
        cur = conn.cursor()
        # Late arrivals in the base data carry created_at values after END (up to the day the data
        # was generated). The increment must happen after all of them, as the next day would in a
        # real source; otherwise its rows sit behind the extraction watermark.
        latest = cur.execute("SELECT max(created_at) FROM border_sys.crossing_event").fetchone()[0]
        if latest is not None and latest >= now_local:
            now_local = (latest + timedelta(hours=1)).astimezone(KIGALI)
        cur.execute("""UPDATE visa_sys.visa_application
                       SET status = 'ISSUED', decision_at = %s, updated_at = %s
                       WHERE status IN ('SUBMITTED','UNDER_REVIEW')""",
                    (now_local.replace(tzinfo=None), now_local.replace(tzinfo=None)))
        stats["visa_decided"] = cur.rowcount
        cur.execute("""UPDATE permit_sys.foreign_resident SET nationality_iso3 = 'CAN', last_modified = %s
                       WHERE resident_id IN (SELECT resident_id FROM permit_sys.foreign_resident
                                             WHERE nationality_iso3 <> 'CAN' ORDER BY resident_id LIMIT 3)""", (now_local,))
        stats["nationality_corrections"] = cur.rowcount
        # New crossings on the new day and late-arriving crossings dated 30 days earlier.
        rows = cur.execute("""SELECT post_code, direction, doc_type, doc_number, doc_country, nationality,
                                     traveller_dob, traveller_sex, transport_mode
                              FROM border_sys.crossing_event ORDER BY event_id LIMIT 200""").fetchall()
        new = 0
        with cur.copy("COPY border_sys.crossing_event (event_id, post_code, direction, event_ts, doc_type, doc_number, "
                      "doc_country, nationality, traveller_dob, traveller_sex, transport_mode, officer_id, created_at) FROM STDIN") as cp:
            for i, r in enumerate(rows):
                late = i % 10 == 0
                ts = now_local - (timedelta(days=30) if late else timedelta(hours=rng.randint(1, 10)))
                cp.write_row((uuid.UUID(int=rng.getrandbits(128), version=4), r[0], r[1], ts, *r[2:], "OF001", now_local))
                new += 1
        stats["new_border_events"] = new
        # The next working day's queue at the service points, and pouches reaching missions.
        g = Generator(settings, "tiny", seed + 11)
        next_day = g._next_working(END + timedelta(days=1))
        first = (cur.execute("SELECT coalesce(max(ticket_id), 0) FROM queue_sys.service_ticket").fetchone()[0]) + 1
        stats["new_queue_tickets"] = g.queue(conn, k=60, day_choices=[next_day] * 60, first_id=first, until=next_day)
        cur.execute("""UPDATE consular_sys.document_dispatch
                       SET status = 'AT_MISSION', received_at = %s, updated_at = %s
                       WHERE dispatch_id IN (SELECT dispatch_id FROM consular_sys.document_dispatch
                                             WHERE status = 'IN_TRANSIT' ORDER BY dispatch_id LIMIT 5)""",
                    (now_local, now_local))
        stats["pouches_received"] = cur.rowcount
    return stats


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--scale", choices=list(SCALES), default="small")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--increment", action="store_true")
    args = ap.parse_args()
    s = get_settings()
    if args.increment:
        print(json.dumps(increment(s, args.seed)))
    else:
        print(json.dumps(Generator(s, args.scale, args.seed).full()))


if __name__ == "__main__":
    main()
