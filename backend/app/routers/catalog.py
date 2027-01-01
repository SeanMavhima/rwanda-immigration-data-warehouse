"""Metadata catalogue, glossary, lineage, schema explorer and data sources."""
from fastapi import APIRouter, Depends, HTTPException, Query

from app.db import scoped_conn
from app.security.auth import Principal, require

router = APIRouter(prefix="/catalog", tags=["catalog"])


def _conn(user: Principal):
    return scoped_conn(user.db_role, list(user.org_scope))


@router.get("/datasets")
def datasets(layer: str | None = None, user: Principal = Depends(require("catalog:view"))):
    with _conn(user) as c:
        return c.execute("""SELECT dataset_name, layer, object_type, description, classification, retention_code,
                                   row_estimate, last_synced_at FROM gov.dataset
                            WHERE (%s::text IS NULL OR layer = %s) ORDER BY layer, dataset_name""", (layer, layer)).fetchall()


@router.get("/datasets/{name}")
def dataset(name: str, user: Principal = Depends(require("catalog:view"))):
    with _conn(user) as c:
        d = c.execute("SELECT * FROM gov.dataset WHERE dataset_name = %s", (name,)).fetchone()
        if not d:
            raise HTTPException(404, "dataset not found")
        cols = c.execute("""SELECT column_name, ordinal, data_type, is_nullable, description, classification
                            FROM gov.column_catalog WHERE dataset_name = %s ORDER BY ordinal""", (name,)).fetchall()
        up = c.execute("SELECT from_dataset, transform_job FROM gov.lineage_edge WHERE to_dataset = %s", (name,)).fetchall()
        down = c.execute("SELECT to_dataset, transform_job FROM gov.lineage_edge WHERE from_dataset = %s", (name,)).fetchall()
    return {**d, "columns": cols, "upstream": up, "downstream": down}


@router.get("/schemas")
def schemas(user: Principal = Depends(require("catalog:view"))):
    with _conn(user) as c:
        return c.execute("""SELECT layer, count(*) AS objects, sum(row_estimate) AS rows,
                                   array_agg(DISTINCT classification) AS classifications
                            FROM gov.dataset GROUP BY layer ORDER BY layer""").fetchall()


@router.get("/glossary")
def glossary(user: Principal = Depends(require("catalog:view"))):
    with _conn(user) as c:
        return c.execute("SELECT * FROM gov.glossary_term ORDER BY term").fetchall()


@router.get("/lineage")
def lineage(dataset: str | None = Query(None, description="focus node; omit for the full graph"), depth: int = Query(3, le=8),
            user: Principal = Depends(require("catalog:view"))):
    with _conn(user) as c:
        edges = c.execute("SELECT from_dataset, to_dataset, transform_job FROM gov.lineage_edge").fetchall()
    if dataset:
        keep, frontier = {dataset}, {dataset}
        for _ in range(depth):          # walk both directions
            nxt = {e["to_dataset"] for e in edges if e["from_dataset"] in frontier} | \
                  {e["from_dataset"] for e in edges if e["to_dataset"] in frontier}
            frontier = nxt - keep
            keep |= nxt
        edges = [e for e in edges if e["from_dataset"] in keep and e["to_dataset"] in keep]
    nodes = sorted({e["from_dataset"] for e in edges} | {e["to_dataset"] for e in edges})

    def layer(n: str) -> str:
        if n.startswith(("file:", "events:")) or n.split(".")[0].endswith("_sys"):
            return "source"
        if n.startswith("metric:"):
            return "semantic"
        if n.startswith("dashboard:"):
            return "dashboard"
        p = n.split(".")[0]
        return "mart" if p.startswith("mart_") else p
    return {"nodes": [{"id": n, "layer": layer(n)} for n in nodes], "edges": edges}


@router.get("/sources")
def sources(user: Principal = Depends(require("sources:view"))):
    with _conn(user) as c:
        rows = c.execute("""SELECT s.*, d.title AS dsa_title, d.status AS dsa_status
                            FROM gov.data_source s LEFT JOIN gov.data_sharing_agreement d USING (dsa_id)
                            ORDER BY source_id""").fetchall()
        freshness = {r["source_entity"]: r for r in c.execute(
            "SELECT source_entity, watermark_value, updated_at FROM ops.watermark WHERE source_entity LIKE 'extract:%'").fetchall()}
        drift = c.execute("""SELECT source_entity, added_columns, missing_columns, detected_at, acknowledged
                             FROM ops.schema_drift_event ORDER BY detected_at DESC LIMIT 50""").fetchall()
    return {"sources": rows, "watermarks": list(freshness.values()), "schema_drift": drift}
