"""RIDWIP database migration runner.

Applies the ordered plan in ``database/migrations/manifest.json``:

1. ``source``    mock operational systems  -> source database (synthetic only)
2. ``cluster``   roles                     -> cluster (superuser)
3. ``warehouse`` warehouse objects          -> DW database, executed as ``ridwip_owner``

Each file is applied once and recorded with its SHA-256 in ``public.schema_migration``.
A changed checksum for an already-applied file is reported as drift, and the run fails
unless ``--allow-drift`` is given (a migration must be a new file, never an edit).

Usage::

    python database/migrate.py                 # apply pending migrations
    python database/migrate.py --reset         # DEV ONLY: drop and recreate both databases
    python database/migrate.py --status
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

import psycopg
from psycopg import sql

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from common.config import REPO_ROOT, Settings, get_settings  # noqa: E402

MANIFEST = REPO_ROOT / "database" / "migrations" / "manifest.json"


def _sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _render(path: Path, s: Settings) -> str:
    text = path.read_text(encoding="utf-8")
    # psql-style variables used by 000_roles.sql
    with psycopg.connect(s.super_dsn()) as c:
        lit = lambda v: sql.Literal(v).as_string(c)  # noqa: E731
        text = text.replace(":'etl_password'", lit(s.etl_password))
        text = text.replace(":'api_password'", lit(s.api_password))
    return text


def _ensure_db(s: Settings, name: str, reset: bool) -> None:
    with psycopg.connect(s.super_dsn(), autocommit=True) as c:
        if reset:
            if s.environment == "production":
                raise SystemExit("--reset is refused when RIDWIP_ENV=production")
            c.execute(sql.SQL("DROP DATABASE IF EXISTS {} WITH (FORCE)").format(sql.Identifier(name)))
        exists = c.execute("SELECT 1 FROM pg_database WHERE datname = %s", (name,)).fetchone()
        if not exists:
            c.execute(sql.SQL("CREATE DATABASE {} ENCODING 'UTF8' TEMPLATE template0").format(sql.Identifier(name)))
        # Sessions default to Rwanda local time (CAT, UTC+2), whatever the server's own timezone.
        # Storage is timestamptz, so this affects display and date casts only; the SQL also uses
        # explicit AT TIME ZONE 'Africa/Kigali' wherever a local calendar date matters.
        c.execute(sql.SQL("ALTER DATABASE {} SET timezone = 'Africa/Kigali'").format(sql.Identifier(name)))


def _ledger(conn: psycopg.Connection) -> dict[str, str]:
    conn.execute("""CREATE TABLE IF NOT EXISTS public.schema_migration (
                      file text PRIMARY KEY, sha256 char(64) NOT NULL,
                      applied_at timestamptz NOT NULL DEFAULT now())""")
    return dict(conn.execute("SELECT file, sha256 FROM public.schema_migration").fetchall())


def _apply(conn: psycopg.Connection, files: list[str], s: Settings, as_owner: bool, allow_drift: bool) -> int:
    applied = _ledger(conn)
    conn.commit()
    count = 0
    for rel in files:
        path = REPO_ROOT / rel
        digest = _sha(path)
        if rel in applied:
            if applied[rel] != digest:
                msg = f"CHECKSUM DRIFT: {rel} was modified after it was applied"
                if not allow_drift:
                    raise SystemExit(msg + " (create a new migration file instead)")
                print("WARN", msg)
            continue
        print(f"  applying {rel}")
        if as_owner:
            conn.execute("SET ROLE ridwip_owner")
        conn.execute(_render(path, s))
        if as_owner:
            conn.execute("RESET ROLE")
        conn.execute("INSERT INTO public.schema_migration (file, sha256) VALUES (%s, %s)", (rel, digest))
        conn.commit()
        count += 1
    return count


def migrate(s: Settings | None = None, reset: bool = False, allow_drift: bool = False) -> None:
    s = s or get_settings()
    plan = json.loads(MANIFEST.read_text(encoding="utf-8"))

    _ensure_db(s, s.source_db, reset)
    _ensure_db(s, s.dw_db, reset)

    print(f"[source] {s.source_db}")
    with psycopg.connect(s.super_dsn(s.source_db)) as c:
        _apply(c, plan["source"], s, as_owner=False, allow_drift=allow_drift)

    print("[cluster] roles")
    with psycopg.connect(s.super_dsn(), autocommit=True) as c:
        for rel in plan["cluster"]:  # idempotent: always re-applied (refreshes passwords)
            c.execute(_render(REPO_ROOT / rel, s))

    print(f"[warehouse] {s.dw_db}")
    with psycopg.connect(s.super_dsn(s.dw_db)) as c:
        c.execute("CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public")
        c.execute("CREATE EXTENSION IF NOT EXISTS unaccent WITH SCHEMA public")
        c.execute("CREATE EXTENSION IF NOT EXISTS pg_stat_statements WITH SCHEMA public")
        db = sql.Identifier(s.dw_db)
        c.execute(sql.SQL("REVOKE ALL ON DATABASE {} FROM PUBLIC").format(db))
        c.execute(sql.SQL("GRANT CONNECT, TEMPORARY ON DATABASE {} TO ridwip_etl, ridwip_api").format(db))
        c.execute(sql.SQL("GRANT CREATE, TEMPORARY ON DATABASE {} TO ridwip_owner").format(db))
        c.execute("REVOKE CREATE ON SCHEMA public FROM PUBLIC")
        c.execute("GRANT pg_read_all_stats TO ridwip_api")
        c.commit()
        n = _apply(c, plan["warehouse"], s, as_owner=True, allow_drift=allow_drift)
        print(f"  {n} warehouse migration(s) applied")


def status(s: Settings | None = None) -> None:
    s = s or get_settings()
    with psycopg.connect(s.super_dsn(s.dw_db)) as c:
        for f, sha, at in c.execute("SELECT file, sha256, applied_at FROM public.schema_migration ORDER BY applied_at"):
            print(f"{at:%Y-%m-%d %H:%M}  {sha[:12]}  {f}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--reset", action="store_true", help="DEV ONLY: drop and recreate databases")
    ap.add_argument("--status", action="store_true")
    ap.add_argument("--allow-drift", action="store_true")
    args = ap.parse_args()
    if args.status:
        status()
    else:
        migrate(reset=args.reset, allow_drift=args.allow_drift)
