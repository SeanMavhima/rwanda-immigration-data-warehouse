"""Create the DEMO users for the development prototype (fictional staff, synthetic data).

    python backend/app/seed_users.py            # create/refresh demo users
    python backend/app/seed_users.py --otp analyst   # print the current TOTP code for a demo user

All demo users share a development password and have FIXED, publicly known TOTP
secrets so the prototype can be demonstrated. This is refused when RIDWIP_ENV=production.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT), str(ROOT / "backend")]

import psycopg  # noqa: E402

from app.security.crypto import hash_password, totp  # noqa: E402
from common.config import get_settings  # noqa: E402

DEMO_PASSWORD = "Ridwip-Demo-2026!"
DEMO_USERS = [
    ("admin", "Platform Administrator (demo)", ["PLATFORM_ADMIN"], ["ALL"]),
    ("dwadmin", "Warehouse Administrator (demo)", ["DW_ADMIN"], ["ALL"]),
    ("engineer", "Data Engineer (demo)", ["DATA_ENGINEER"], ["ALL"]),
    ("analyst", "Data Analyst (demo)", ["DATA_ANALYST"], ["ALL"]),
    ("analyst_rubavu", "Analyst, Rubavu posts only (demo)", ["DATA_ANALYST"], ["RBG", "RBP"]),
    # Hierarchy-aware scopes: a node covers its whole subtree (see gold.bridge_org_hierarchy).
    ("analyst_west", "Analyst, Western Province offices and posts (demo)", ["DATA_ANALYST"], ["PRV-WST"]),
    ("consul_europe", "Consular analyst, missions in Europe (demo)", ["DATA_ANALYST"], ["CONT-EUR"]),
    ("director_overseas", "Director, overseas missions network (demo)", ["MANAGEMENT_VIEWER"], ["NET-OVS"]),
    ("bidev", "BI Developer (demo)", ["BI_DEVELOPER"], ["ALL"]),
    ("director", "Management Viewer (demo)", ["MANAGEMENT_VIEWER"], ["ALL"]),
    ("steward", "Data Governance Officer (demo)", ["GOVERNANCE_OFFICER"], ["ALL"]),
    ("auditor", "Security Auditor (demo)", ["SECURITY_AUDITOR"], ["ALL"]),
]


def demo_secret(username: str) -> str:
    """Deterministic demo TOTP secret (development only)."""
    return base64.b32encode(hashlib.sha256(f"ridwip-demo:{username}".encode()).digest()[:20]).decode().rstrip("=")


def seed() -> None:
    s = get_settings()
    if s.environment == "production":
        raise SystemExit("demo users are refused in production")
    pw = hash_password(DEMO_PASSWORD)
    with psycopg.connect(s.super_dsn(s.dw_db)) as c:
        for username, name, roles, scope in DEMO_USERS:
            uid = c.execute("""INSERT INTO app.user_account (username, display_name, password_hash, mfa_secret, org_scope)
                               VALUES (%s,%s,%s,%s,%s)
                               ON CONFLICT (username) DO UPDATE SET display_name = EXCLUDED.display_name,
                                 password_hash = EXCLUDED.password_hash, mfa_secret = EXCLUDED.mfa_secret,
                                 org_scope = EXCLUDED.org_scope, is_active = true, failed_attempts = 0, locked_until = NULL
                               RETURNING user_id""", (username, name, pw, demo_secret(username), scope)).fetchone()[0]
            c.execute("DELETE FROM app.user_role WHERE user_id = %s", (uid,))
            for r in roles:
                c.execute("INSERT INTO app.user_role (user_id, role_code, granted_by) VALUES (%s,%s,'seed')", (uid, r))
    print(f"seeded {len(DEMO_USERS)} demo users (password: {DEMO_PASSWORD})")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--otp", metavar="USERNAME")
    a = ap.parse_args()
    if a.otp:
        print(totp(demo_secret(a.otp)))
    else:
        seed()
