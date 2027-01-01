"""Verify a restored warehouse against the original: row counts per table and a valid audit chain.

Usage: python deployment/backup/verify_restore.py <original_db> <restored_db>
Exit code 0 = restore verified, 1 = differences found.

Exact counts are compared for every table in the data-bearing schemas. For a backup
taken some time ago, compare against the counts recorded at backup time instead
(--counts-out / --counts-in).
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import psycopg
from psycopg import sql

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from common.config import get_settings  # noqa: E402

SCHEMAS = ("bronze", "silver", "ref", "gold", "mart_ops", "mart_border", "mart_revenue", "mart_strategic",
           "semantic", "gov", "ops", "audit", "app")


def table_counts(dsn: str) -> dict[str, int]:
    with psycopg.connect(dsn) as c:
        tables = c.execute("""SELECT n.nspname, c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                              WHERE c.relkind IN ('r', 'p', 'm') AND n.nspname = ANY(%s)
                                AND NOT c.relispartition ORDER BY 1, 2""", (list(SCHEMAS),)).fetchall()
        return {f"{s}.{t}": c.execute(sql.SQL("SELECT count(*) FROM {}").format(sql.Identifier(s, t))).fetchone()[0]
                for s, t in tables}


def audit_chain(dsn: str) -> tuple[bool, int]:
    with psycopg.connect(dsn) as c:
        row = c.execute("SELECT is_valid, events_checked FROM audit.verify_chain()").fetchone()
        return bool(row[0]), int(row[1])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("original", nargs="?")
    ap.add_argument("restored")
    ap.add_argument("--counts-in", help="JSON file of counts recorded at backup time (instead of the original DB)")
    ap.add_argument("--counts-out", help="write the restored DB's counts to this JSON file")
    a = ap.parse_args()
    s = get_settings()

    restored = table_counts(s.super_dsn(a.restored))
    if a.counts_in:
        expected = json.loads(Path(a.counts_in).read_text(encoding="utf-8"))
    else:
        expected = table_counts(s.super_dsn(a.original))
    if a.counts_out:
        Path(a.counts_out).write_text(json.dumps(restored, indent=1), encoding="utf-8")

    diffs = {t: (expected.get(t), restored.get(t)) for t in sorted(set(expected) | set(restored))
             if expected.get(t) != restored.get(t)}
    valid, events = audit_chain(s.super_dsn(a.restored))
    print(f"tables compared: {len(expected)}  rows: {sum(expected.values()):,}  differences: {len(diffs)}")
    for t, (e, r) in diffs.items():
        print(f"  {t}: expected {e} restored {r}")
    print(f"audit chain on restored DB: {'valid' if valid else 'BROKEN'} ({events} events)")
    return 0 if not diffs and valid else 1


if __name__ == "__main__":
    sys.exit(main())
