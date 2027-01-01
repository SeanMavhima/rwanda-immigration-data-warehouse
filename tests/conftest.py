"""Shared fixtures.

The suite builds its OWN databases (``ridwip_source_test`` / ``ridwip_dw_test``) from the
migrations, loads the ``tiny`` synthetic dataset and runs a full pipeline once per session.
The development databases are never touched. Requires a reachable PostgreSQL (see README);
tests that need it are skipped with a clear message when it is not available.
"""
from __future__ import annotations

import importlib.util
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# Isolate BEFORE anything imports common.config (env wins over .env, which uses setdefault).
os.environ["RIDWIP_SOURCE_DB"] = os.environ.get("RIDWIP_TEST_SOURCE_DB", "ridwip_source_test")
os.environ["RIDWIP_DW_DB"] = os.environ.get("RIDWIP_TEST_DW_DB", "ridwip_dw_test")
os.environ["RIDWIP_LANDING_DIR"] = tempfile.mkdtemp(prefix="ridwip_landing_")
os.environ.setdefault("RIDWIP_ENV", "development")
for p in (ROOT, ROOT / "backend"):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

import psycopg  # noqa: E402
import pytest  # noqa: E402
from psycopg.rows import dict_row  # noqa: E402

from common.config import get_settings  # noqa: E402

SCALE = os.environ.get("RIDWIP_TEST_SCALE", "tiny")


def load_generator():
    spec = importlib.util.spec_from_file_location("ridwip_generate", ROOT / "synthetic-data" / "generate.py")
    if "ridwip_generate" in sys.modules:
        return sys.modules["ridwip_generate"]
    mod = importlib.util.module_from_spec(spec)
    sys.modules["ridwip_generate"] = mod      # dataclasses resolve their module through sys.modules
    spec.loader.exec_module(mod)
    return mod


def _pg_available() -> bool:
    try:
        psycopg.connect(get_settings().super_dsn(), connect_timeout=3).close()
        return True
    except psycopg.Error:
        return False


@pytest.fixture(scope="session")
def settings():
    return get_settings()


@pytest.fixture(scope="session")
def warehouse(settings):
    """Fresh warehouse: migrate (reset) -> generate synthetic data -> full pipeline -> demo users."""
    if not _pg_available():
        pytest.skip("PostgreSQL not reachable; set RIDWIP_PG_* (see README)")
    assert settings.dw_db.endswith("_test"), "refusing to run tests against a non-test database"
    from database.migrate import migrate
    from orchestration.runner import run_pipeline
    from app.seed_users import seed

    migrate(settings, reset=True)
    gen = load_generator()
    stats = gen.Generator(settings, SCALE, 42).full()
    result = run_pipeline("full", settings=settings, triggered_by="pytest")
    assert result["status"] == "succeeded", result
    seed()
    return {"generate": stats, "first_run": result}


@pytest.fixture()
def dw(settings, warehouse):
    """Superuser connection to the test warehouse (for assertions only)."""
    with psycopg.connect(settings.super_dsn(settings.dw_db), row_factory=dict_row, autocommit=True) as c:
        c.execute("SELECT set_config('ridwip.org_scope', 'ALL', false)")
        yield c


@pytest.fixture()
def src(settings, warehouse):
    with psycopg.connect(settings.source_dsn(), row_factory=dict_row, autocommit=True) as c:
        yield c


def counts(c) -> dict:
    q = {
        "apps": "SELECT count(*) FROM gold.fact_application",
        "movements": "SELECT count(*) FROM gold.fact_border_movement",
        "persons": "SELECT count(*) FROM gold.dim_person WHERE person_sk > 0",
        "expired": "SELECT count(*) FROM gold.dim_person WHERE NOT is_current",
        "revenue": "SELECT count(*) FROM gold.fact_revenue",
        "flights": "SELECT count(*) FROM gold.fact_flight_movement",
        "bronze_border": "SELECT count(*) FROM bronze.border_crossing",
        "silver_person": "SELECT count(*) FROM silver.person",
    }
    return {k: c.execute(v).fetchone()["count"] for k, v in q.items()}
