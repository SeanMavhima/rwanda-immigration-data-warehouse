"""Pipeline monitoring and (permission-gated) triggering.

Prototype shortcut: the API starts the reference orchestrator in a background thread
using the ETL credentials. In production the API calls the scheduler's REST API
(for example Airflow), so the API service never holds ETL credentials.
"""
import threading

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel

from app.db import audit, scoped_conn
from app.security.auth import Principal, require

router = APIRouter(prefix="/pipelines", tags=["pipelines"])
_lock = threading.Lock()


class RunRequest(BaseModel):
    mode: str = "incremental"


@router.get("/runs")
def runs(limit: int = 30, user: Principal = Depends(require("pipelines:view"))):
    with scoped_conn(user.db_role, list(user.org_scope)) as c:
        return c.execute("""
            SELECT r.run_id, r.pipeline, r.mode, r.status, r.triggered_by, r.started_at, r.finished_at,
                   extract(epoch FROM coalesce(r.finished_at, now()) - r.started_at)::numeric(10,1) AS seconds,
                   r.error_message,
                   (SELECT count(*) FROM ops.etl_task_run t WHERE t.run_id = r.run_id AND t.status = 'failed') AS failed_attempts
            FROM ops.etl_run r ORDER BY r.run_id DESC LIMIT %s""", (min(limit, 200),)).fetchall()


@router.get("/runs/{run_id}")
def run_detail(run_id: int, user: Principal = Depends(require("pipelines:view"))):
    with scoped_conn(user.db_role, list(user.org_scope)) as c:
        run = c.execute("SELECT * FROM ops.etl_run WHERE run_id = %s", (run_id,)).fetchone()
        if not run:
            raise HTTPException(404, "run not found")
        tasks = c.execute("""SELECT task_name, attempt, status, started_at, finished_at, rows_in, rows_out, message,
                                    extract(epoch FROM finished_at - started_at)::numeric(10,2) AS seconds
                             FROM ops.etl_task_run WHERE run_id = %s ORDER BY task_run_id""", (run_id,)).fetchall()
        recon = c.execute("SELECT * FROM ops.reconciliation WHERE run_id = %s ORDER BY entity", (run_id,)).fetchall()
        files = c.execute("SELECT file_name, status, reason, row_count FROM ops.file_receipt WHERE run_id = %s", (run_id,)).fetchall()
    return {"run": run, "tasks": tasks, "reconciliation": recon, "files": files}


@router.post("/run", status_code=202)
def trigger(body: RunRequest, user: Principal = Depends(require("pipelines:run"))):
    if body.mode not in ("incremental", "full"):
        raise HTTPException(400, "mode must be incremental or full")
    with scoped_conn(user.db_role, list(user.org_scope)) as c:
        active = c.execute("SELECT run_id FROM ops.etl_run WHERE status = 'running' AND started_at > now() - interval '2 hours'").fetchone()
    if active or not _lock.acquire(blocking=False):
        raise HTTPException(409, "a pipeline run is already in progress")

    def _work():
        try:
            from orchestration.runner import run_pipeline
            run_pipeline(body.mode, triggered_by=user.username)
        finally:
            _lock.release()

    threading.Thread(target=_work, daemon=True).start()
    audit(user.username, ",".join(user.roles), "pipeline.trigger", "ridwip_daily", detail={"mode": body.mode})
    return {"accepted": True, "mode": body.mode}
