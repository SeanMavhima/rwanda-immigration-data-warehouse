"""Extraction tasks: relational sources, secure file drops and event feeds -> Bronze.

Each function is one orchestrated task. It returns (rows_in, rows_out) and records
watermarks, schema drift, file receipts and processed message ids in ``ops``.
"""
from __future__ import annotations

from dataclasses import dataclass

import psycopg

from common.config import Settings
from ingestion.batch.bronze_loader import load_batch
from ingestion.connectors.csv_file import CsvManifestConnector
from ingestion.connectors.postgres_watermark import PostgresWatermarkConnector
from ingestion.streaming.api_event_consumer import ApiEventConsumer, JsonLinesTopic


@dataclass(frozen=True)
class RelationalSource:
    entity: str
    schema: str
    table: str


RELATIONAL_SOURCES = [
    RelationalSource("visa_applicant", "visa_sys", "applicant"),
    RelationalSource("visa_application", "visa_sys", "visa_application"),
    RelationalSource("passport_citizen", "passport_sys", "citizen"),
    RelationalSource("passport_application", "passport_sys", "passport_application"),
    RelationalSource("permit_resident", "permit_sys", "foreign_resident"),
    RelationalSource("permit_application", "permit_sys", "permit_application"),
    RelationalSource("border_crossing", "border_sys", "crossing_event"),
    RelationalSource("citizenship_case", "nationality_sys", "citizenship_case"),
    # Service network (V4): consular case management at missions and queue management at service points
    RelationalSource("consular_request", "consular_sys", "mission_request"),
    RelationalSource("document_dispatch", "consular_sys", "document_dispatch"),
    RelationalSource("service_ticket", "queue_sys", "service_ticket"),
]
SOURCE_BY_ENTITY = {s.entity: s for s in RELATIONAL_SOURCES}


def extract_relational(conn: psycopg.Connection, settings: Settings, run_id: int, entity: str,
                       mode: str) -> tuple[int, int]:
    src = SOURCE_BY_ENTITY[entity]
    contract = conn.execute(
        """SELECT source_system, expected_columns, excluded_columns, primary_key, change_column
           FROM ops.source_contract WHERE source_entity = %s""", (entity,)).fetchone()
    if contract is None:
        raise RuntimeError(f"no source contract for {entity}")
    system, expected, excluded, pk, change_col = contract
    wm_key = f"extract:{entity}"
    wm = None
    if mode == "incremental":
        row = conn.execute("SELECT watermark_value FROM ops.watermark WHERE source_entity = %s", (wm_key,)).fetchone()
        wm = row[0] if row else None

    connector = PostgresWatermarkConnector(settings.source_dsn(), entity, system, src.schema, src.table,
                                           pk, change_col, list(expected), list(excluded), wm,
                                           lookback_hours=settings.extract_lookback_hours)
    received = inserted = 0
    for batch in connector.batches():
        r, i = load_batch(conn, entity, system, run_id, batch)
        received += r
        inserted += i

    if connector.drift.added or connector.drift.missing:
        conn.execute("""INSERT INTO ops.schema_drift_event (run_id, source_entity, added_columns, missing_columns)
                        VALUES (%s, %s, %s, %s)""", (run_id, entity, connector.drift.added, connector.drift.missing))
    if connector.max_change_value:
        # GREATEST keeps the watermark monotonic: a run that only re-reads the lookback window
        # must not move it backwards. Both sides are ISO-8601 text cast to timestamptz.
        conn.execute("""INSERT INTO ops.watermark (source_entity, watermark_value, run_id) VALUES (%s, %s, %s)
                        ON CONFLICT (source_entity) DO UPDATE SET watermark_value = CASE
                            WHEN ops.watermark.watermark_value IS NULL
                              OR EXCLUDED.watermark_value::timestamptz > ops.watermark.watermark_value::timestamptz
                            THEN EXCLUDED.watermark_value ELSE ops.watermark.watermark_value END,
                        updated_at = now(), run_id = EXCLUDED.run_id""", (wm_key, connector.max_change_value, run_id))
    return received, inserted


def ingest_payment_files(conn: psycopg.Connection, settings: Settings, run_id: int, mode: str) -> tuple[int, int]:
    accepted = set()
    if mode == "incremental":
        accepted = {r[0] for r in conn.execute(
            "SELECT sha256 FROM ops.file_receipt WHERE feed = 'payments' AND status = 'accepted'")}
    connector = CsvManifestConnector(settings.landing_dir / "payments", already_accepted=accepted)
    received = inserted = 0
    for batch in connector.batches():
        r, i = load_batch(conn, connector.entity, connector.source_system, run_id, batch)
        received += r
        inserted += i
    for o in connector.outcomes:
        conn.execute("""INSERT INTO ops.file_receipt (run_id, feed, file_name, sha256, expected_sha256, row_count, status, reason)
                        VALUES (%s, 'payments', %s, %s, %s, %s, %s, %s)
                        ON CONFLICT (feed, sha256, status) DO NOTHING""",
                     (run_id, o.name, o.sha256, o.expected, o.rows, o.status, o.reason))
    return received, inserted


def consume_api_events(conn: psycopg.Connection, settings: Settings, run_id: int, mode: str) -> tuple[int, int]:
    processed: set[str] = set()
    if mode == "incremental":
        processed = {r[0] for r in conn.execute("SELECT message_id FROM ops.processed_message WHERE feed = 'api_flight'")}
    consumer = ApiEventConsumer(JsonLinesTopic(settings.landing_dir / "api_flight"), processed)
    received = inserted = 0
    for batch in consumer.batches():
        r, i = load_batch(conn, consumer.entity, consumer.source_system, run_id, batch)
        received += r
        inserted += i
    with conn.cursor() as cur:
        cur.execute("CREATE TEMP TABLE _mids (message_id text) ON COMMIT DROP")
        with cur.copy("COPY _mids FROM STDIN") as cp:
            for mid in consumer.accepted_ids:
                cp.write_row((mid,))
        cur.execute("""INSERT INTO ops.processed_message (message_id, feed, run_id)
                       SELECT message_id, 'api_flight', %s FROM _mids ON CONFLICT DO NOTHING""", (run_id,))
    if consumer.rejected:
        conn.execute("""INSERT INTO ops.schema_drift_event (run_id, source_entity, added_columns)
                        VALUES (%s, 'api_flight_msg', %s)""",
                     (run_id, sorted({reason for _, reason in consumer.rejected})))
    return received + consumer.duplicates, inserted
