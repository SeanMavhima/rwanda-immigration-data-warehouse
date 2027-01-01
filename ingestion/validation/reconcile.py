"""Source-to-target reconciliation.

For every relational entity it checks, record by record count:

* source rows            == distinct Bronze keys              (extraction completeness)
* distinct Bronze keys   == Silver rows + quarantine-only keys (nothing silently dropped)
* Silver rows            == Gold rows for the entity           (border: excluding double scans)

Results are written to ``ops.reconciliation``. ``match`` means all three equalities hold.
"""
from __future__ import annotations

import psycopg
from psycopg import sql

from ingestion.batch.extract_sources import RELATIONAL_SOURCES

# entity -> (silver table, key, gold check). Gold checks:
#   ("app", source_system)        rows of gold.fact_application for that source system
#   ("border", condition)         gold.fact_border_movement vs Silver rows meeting the condition
#   ("table", gold_table)         a one-row-per-Silver-row fact (accumulating snapshots, visits)
SILVER = {
    "visa_applicant": ("silver.visa_applicant", "applicant_id", None),
    "visa_application": ("silver.visa_application", "app_id", ("app", "visa_sys")),
    "passport_citizen": ("silver.passport_citizen", "citizen_id", None),
    "passport_application": ("silver.passport_application", "app_ref", ("app", "passport_sys")),
    "permit_resident": ("silver.permit_resident", "resident_id", None),
    "permit_application": ("silver.permit_application", "permit_app_id", ("app", "permit_sys")),
    "citizenship_case": ("silver.citizenship_case", "case_id", ("app", "nationality_sys")),
    "border_crossing": ("silver.border_crossing", "event_id", ("border", "duplicate_of IS NULL")),
    "consular_request": ("silver.consular_request", "request_id", ("table", "gold.fact_consular_service")),
    "document_dispatch": ("silver.document_dispatch", "dispatch_id", ("table", "gold.fact_document_dispatch")),
    "service_ticket": ("silver.service_ticket", "ticket_id", ("table", "gold.fact_office_visit")),
}


def reconcile(conn: psycopg.Connection, source_dsn: str, run_id: int) -> list[dict]:
    results = []
    with psycopg.connect(source_dsn) as src:
        for s in RELATIONAL_SOURCES:
            source_count = src.execute(sql.SQL("SELECT count(*) FROM {}.{}").format(
                sql.Identifier(s.schema), sql.Identifier(s.table))).fetchone()[0]
            table, key, gold = SILVER[s.entity]
            schema_name, table_name = table.split(".")
            tbl = sql.Identifier(schema_name, table_name)
            bronze = conn.execute(sql.SQL("SELECT count(DISTINCT source_pk) FROM {}").format(
                sql.Identifier("bronze", s.entity))).fetchone()[0]
            silver = conn.execute(sql.SQL("SELECT count(*) FROM {}").format(tbl)).fetchone()[0]
            q_only = conn.execute(sql.SQL(
                """SELECT count(DISTINCT q.source_pk) FROM silver.quarantine q
                   WHERE q.entity = %s AND NOT q.resolved
                     AND NOT EXISTS (SELECT 1 FROM {} t WHERE t.{}::text = q.source_pk)""").format(
                tbl, sql.Identifier(key)), (s.entity,)).fetchone()[0]
            gold_count, expected_gold = None, None
            if gold:
                kind, arg = gold
                if kind == "border":
                    gold_count = conn.execute("SELECT count(*) FROM gold.fact_border_movement").fetchone()[0]
                    expected_gold = conn.execute(f"SELECT count(*) FROM {table} WHERE {arg}").fetchone()[0]
                elif kind == "table":
                    gold_count = conn.execute(sql.SQL("SELECT count(*) FROM {}").format(
                        sql.Identifier(*arg.split(".")))).fetchone()[0]
                    expected_gold = silver
                else:
                    gold_count = conn.execute("SELECT count(*) FROM gold.fact_application WHERE source_system = %s",
                                              (arg,)).fetchone()[0]
                    expected_gold = silver
            ok = source_count == bronze and bronze == silver + q_only and (gold_count is None or gold_count == expected_gold)
            note = f"quarantine_only={q_only}" + (f", expected_gold={expected_gold}" if gold else "")
            conn.execute("""INSERT INTO ops.reconciliation (run_id, entity, source_count, bronze_count, silver_count,
                            quarantined_count, gold_count, status, note) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
                         (run_id, s.entity, source_count, bronze, silver, q_only, gold_count,
                          "match" if ok else "mismatch", note))
            results.append({"entity": s.entity, "source": source_count, "bronze": bronze, "silver": silver,
                            "quarantine_only": q_only, "gold": gold_count, "status": "match" if ok else "mismatch"})
    return results
