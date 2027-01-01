"""Bronze loader: the single write path into the raw layer.

staging.<entity> (UNLOGGED, truncated per batch) is the bulk COPY target. Rows are
then appended to bronze.<entity> with ON CONFLICT DO NOTHING on (source_pk, record_hash),
which makes every load idempotent: re-delivering the same version is a no-op.
"""
from __future__ import annotations

from typing import Iterable

import psycopg
from psycopg import sql

from ingestion.connectors.base import SourceRecord, canonical_json, record_hash


def load_batch(conn: psycopg.Connection, entity: str, source_system: str, run_id: int,
               records: Iterable[SourceRecord]) -> tuple[int, int]:
    """Returns (rows_received, rows_inserted_into_bronze)."""
    stg = sql.Identifier("staging", entity)
    brz = sql.Identifier("bronze", entity)
    received = 0
    with conn.cursor() as cur:
        cur.execute(sql.SQL("TRUNCATE {}").format(stg))
        with cur.copy(sql.SQL("COPY {} (source_pk, source_updated_at, record_hash, payload) FROM STDIN").format(stg)) as cp:
            for rec in records:
                body = canonical_json(rec.payload)
                cp.write_row((rec.source_pk, rec.source_updated_at, record_hash(body), body))
                received += 1
        cur.execute(sql.SQL(
            """INSERT INTO {} (etl_run_id, source_system, source_pk, source_updated_at, record_hash, payload)
               SELECT DISTINCT ON (source_pk, record_hash) %s, %s, source_pk, source_updated_at, record_hash, payload
               FROM {} ORDER BY source_pk, record_hash
               ON CONFLICT (source_pk, record_hash) DO NOTHING""").format(brz, stg), (run_id, source_system))
        inserted = cur.rowcount
        cur.execute(sql.SQL("TRUNCATE {}").format(stg))
    return received, inserted
