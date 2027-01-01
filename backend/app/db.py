"""Database access for the API.

The API logs in as ``ridwip_api``, which has NO business-data privileges of its own.
Each request that reads warehouse data opens a transaction that

1. ``SET LOCAL ROLE`` to the database role mapped from the user's application role
2. sets ``ridwip.org_scope`` (the ABAC attribute used by row-level security and the mart views)
3. sets a per-request ``statement_timeout``

so PostgreSQL itself enforces authorisation even if application code has a bug.
``SET LOCAL`` settings vanish at transaction end, so a connection never leaks a scope.

Connections come from a pool (opening a SCRAM-authenticated connection costs tens of
milliseconds). Pooling is safe here because every per-request setting is transaction-
local; the pool's reset hook additionally runs RESET ALL / RESET ROLE when a connection
is returned. Production: PgBouncer in transaction mode is equally compatible.
"""
from __future__ import annotations

from contextlib import contextmanager
from typing import Iterator

import os
import threading

import psycopg
from psycopg import sql
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

from common.config import get_settings

ALLOWED_DB_ROLES = {"ridwip_analyst", "ridwip_viewer", "ridwip_steward", "ridwip_auditor", "ridwip_query_ro"}


_pool: ConnectionPool | None = None
_pool_lock = threading.Lock()


def _reset(conn: psycopg.Connection) -> None:
    # Defence in depth: nothing set by a request may survive into the next one.
    # Run in autocommit: on a non-autocommit connection RESET would open a transaction,
    # and the pool discards any connection returned INTRANS (no reuse at all).
    conn.autocommit = True
    try:
        conn.execute("RESET ALL")
        conn.execute("RESET ROLE")
    finally:
        conn.autocommit = False


def pool() -> ConnectionPool:
    global _pool
    with _pool_lock:
        if _pool is None:
            _pool = ConnectionPool(get_settings().api_dsn(), min_size=2,
                                   max_size=int(os.environ.get("RIDWIP_API_POOL_SIZE", "10")),
                                   kwargs={"row_factory": dict_row}, reset=_reset, open=True, name="ridwip_api",
                                   check=ConnectionPool.check_connection)   # survives DB restarts
        return _pool


def close_pool() -> None:
    global _pool
    with _pool_lock:
        if _pool is not None:
            _pool.close()
            _pool = None


def api_connect(autocommit: bool = False) -> psycopg.Connection:
    """A dedicated (non-pooled) connection, for callers that manage it themselves."""
    s = get_settings()
    return psycopg.connect(s.api_dsn(), autocommit=autocommit, row_factory=dict_row)


@contextmanager
def _pooled() -> Iterator[psycopg.Connection]:
    with pool().connection() as conn:     # commits on success, rolls back on error
        yield conn


@contextmanager
def service_conn() -> Iterator[psycopg.Connection]:
    """Connection with ridwip_api's own privileges (application tables and audit only)."""
    with _pooled() as conn:
        yield conn


@contextmanager
def scoped_conn(db_role: str, org_scope: list[str], timeout_ms: int = 30_000,
                read_only: bool = True) -> Iterator[psycopg.Connection]:
    if db_role not in ALLOWED_DB_ROLES:
        raise PermissionError(f"role {db_role} cannot be assumed")
    with _pooled() as conn:
        if read_only:
            conn.execute("SET TRANSACTION READ ONLY")
        conn.execute(sql.SQL("SET LOCAL ROLE {}").format(sql.Identifier(db_role)))
        conn.execute("SELECT set_config('ridwip.org_scope', %s, true), set_config('statement_timeout', %s, true)",
                     (",".join(org_scope), str(int(timeout_ms))))
        yield conn


def audit(actor: str, role: str | None, action: str, obj: str | None, outcome: str = "success",
          detail: dict | None = None, client: str | None = None) -> None:
    import json
    with service_conn() as c:
        c.execute("SELECT audit.log_event(%s,%s,%s,%s,%s,%s,%s)",
                  (actor, role, action, obj, outcome, json.dumps(detail or {}, default=str), client))
