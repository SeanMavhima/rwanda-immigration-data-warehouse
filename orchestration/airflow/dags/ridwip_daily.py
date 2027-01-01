"""Airflow DAGs for RIDWIP. STATUS: NOT EXECUTED. Airflow is not installed in the prototype
environment, so this file has not been parsed by an Airflow scheduler.

Design choice: the prototype's own runner (``orchestration/runner.py``) already owns the task
graph, retries, the DQ quality gate and run logging in ``ops.etl_run`` / ``ops.etl_task_run``.
Airflow therefore schedules the runner as ONE task per run, and adds what the runner lacks:
calendars, SLAs, alerting, back-fills and the monthly retention job. Splitting each runner
task into its own Airflow task would need the runner to accept an existing run_id (a planned
change), so that all tasks of one run share their lineage id.

Assumed deployment: Airflow 2.9+ workers inside the integration/data zone, with this repository
on the worker image and the RIDWIP_* secrets in an Airflow secrets backend (Vault).
"""
from __future__ import annotations

from datetime import datetime, timedelta

from airflow import DAG
from airflow.operators.bash import BashOperator

REPO = "/opt/ridwip"
DEFAULT_ARGS = {
    "owner": "ridwip-data-engineering",
    "retries": 1,                      # the runner already retries transient task failures
    "retry_delay": timedelta(minutes=10),
    "email_on_failure": True,
    "sla": timedelta(hours=2),
}

with DAG(
    dag_id="ridwip_incremental",
    description="Hourly incremental load: sources -> Bronze -> Silver -> Gold -> marts",
    schedule="15 * * * *",
    start_date=datetime(2026, 1, 1),
    catchup=False,
    max_active_runs=1,                 # watermarks assume runs do not overlap
    default_args=DEFAULT_ARGS,
    tags=["ridwip"],
) as incremental:
    BashOperator(
        task_id="run_pipeline",
        bash_command=f"cd {REPO} && python -m orchestration.runner --mode incremental",
        execution_timeout=timedelta(hours=1),
    )

with DAG(
    dag_id="ridwip_full_refresh_weekly",
    description="Weekly rebuild of Silver/Gold from Bronze (proves BC-03 and corrects drift)",
    schedule="0 2 * * 0",
    start_date=datetime(2026, 1, 1),
    catchup=False,
    max_active_runs=1,
    default_args=DEFAULT_ARGS,
    tags=["ridwip"],
) as weekly:
    BashOperator(
        task_id="run_full_refresh",
        bash_command=f"cd {REPO} && python -m orchestration.runner --mode full",
        execution_timeout=timedelta(hours=4),
    )

with DAG(
    dag_id="ridwip_retention_monthly",
    description="Apply the Bronze retention policy (RAW-90D: superseded versions only)",
    schedule="0 3 1 * *",
    start_date=datetime(2026, 1, 1),
    catchup=False,
    default_args=DEFAULT_ARGS,
    tags=["ridwip", "governance"],
) as retention:
    BashOperator(
        task_id="apply_retention",
        bash_command=(f"cd {REPO} && python -c \"import psycopg; from common.config import get_settings; "
                      "c = psycopg.connect(get_settings().etl_dsn(), autocommit=True); "
                      "print(c.execute('SELECT * FROM ops.apply_retention()').fetchall())\""),
    )
