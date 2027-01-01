"""Relational source connector: incremental extraction by high-water mark.

* Reads from a READ-ONLY connection (a replica in production, never the primary).
* Incremental mode selects ``change_column >= watermark - lookback`` (default 24 h,
  ``RIDWIP_EXTRACT_LOOKBACK_HOURS``). The overlap with earlier runs is intentional:
  Bronze idempotency (source_pk + record hash) absorbs re-reads, and the window catches
  rows that a source commits late with an older timestamp (a long transaction, a clock
  skew, a back-dated entry). A row older than the window is still missed: reconciliation
  (source count vs distinct Bronze keys) reports it as a mismatch, and log-based CDC is
  the production answer. The stored watermark never moves backwards.
* Columns are an ALLOW-LIST: only columns declared in the source contract are read
  (minus ``excluded_columns``). A column that appears in the source but not in the
  contract is reported as schema drift and is NOT extracted until the contract is
  revised (with DPO review), so a new sensitive field (for example a biometric
  reference) can never reach the warehouse silently.
* A server-side cursor streams large tables in fixed-size batches.

Change Data Capture: in production, replace this connector with a log-based CDC
reader (for example logical replication or Debezium) emitting the same SourceRecord.
The rest of the pipeline is unchanged.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Iterator

import psycopg
from psycopg import sql
from psycopg.rows import dict_row

from .base import SourceRecord, as_aware


@dataclass
class DriftReport:
    added: list[str] = field(default_factory=list)
    missing: list[str] = field(default_factory=list)


class PostgresWatermarkConnector:
    def __init__(self, dsn: str, entity: str, source_system: str, schema: str, table: str,
                 primary_key: str, change_column: str | None, expected: list[str], excluded: list[str],
                 watermark: str | None, batch_size: int = 50_000, lookback_hours: float = 0.0):
        self.dsn, self.entity, self.source_system = dsn, entity, source_system
        self.schema, self.table, self.pk, self.change_column = schema, table, primary_key, change_column
        self.expected, self.excluded, self.watermark, self.batch_size = expected, excluded, watermark, batch_size
        self.lookback_hours = lookback_hours
        self.max_change_value: str | None = None
        self.drift = DriftReport()
        self.rows_read = 0

    def _columns(self, conn: psycopg.Connection) -> list[tuple[str, str]]:
        return conn.execute(
            """SELECT a.attname, format_type(a.atttypid, a.atttypmod)
               FROM pg_attribute a WHERE a.attrelid = %s::regclass AND a.attnum > 0 AND NOT a.attisdropped
               ORDER BY a.attnum""", (f"{self.schema}.{self.table}",)).fetchall()

    def count_source(self) -> int:
        with psycopg.connect(self.dsn) as conn:
            q = sql.SQL("SELECT count(*) FROM {}.{}").format(sql.Identifier(self.schema), sql.Identifier(self.table))
            return conn.execute(q).fetchone()[0]

    def batches(self) -> Iterator[list[SourceRecord]]:
        with psycopg.connect(self.dsn) as conn:
            conn.read_only = True
            cols = self._columns(conn)
            live = [c for c, _ in cols]
            types = dict(cols)
            self.drift.added = sorted(set(live) - set(self.expected) - set(self.excluded))
            self.drift.missing = sorted(set(self.expected) - set(live))
            names = [c for c in live if c in self.expected and c not in self.excluded]   # allow-list

            select = sql.SQL("SELECT {} FROM {}.{}").format(
                sql.SQL(", ").join(map(sql.Identifier, names)), sql.Identifier(self.schema), sql.Identifier(self.table))
            params: tuple = ()
            if self.change_column and self.watermark:
                select += sql.SQL(" WHERE {} >= CAST(%s AS {}) - make_interval(secs => %s)").format(
                    sql.Identifier(self.change_column), sql.SQL(types[self.change_column]))
                params = (self.watermark, self.lookback_hours * 3600.0)
            if self.change_column:
                select += sql.SQL(" ORDER BY {}").format(sql.Identifier(self.change_column))

            with conn.cursor(name=f"extract_{self.entity}", row_factory=dict_row) as cur:
                cur.itersize = self.batch_size
                cur.execute(select, params)
                while True:
                    rows = cur.fetchmany(self.batch_size)
                    if not rows:
                        break
                    out = []
                    for row in rows:
                        changed = row.get(self.change_column) if self.change_column else None
                        out.append(SourceRecord(str(row[self.pk]), as_aware(changed), row))
                    if self.change_column:
                        last = rows[-1][self.change_column]
                        if last is not None:
                            self.max_change_value = last.isoformat()
                    self.rows_read += len(rows)
                    yield out
