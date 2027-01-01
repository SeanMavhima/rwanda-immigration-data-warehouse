"""Central configuration for every RIDWIP component.

Values come from environment variables, optionally loaded from a ``.env`` file in the
repository root. Defaults exist ONLY for local development with synthetic data. A
production deployment must supply every secret through a secrets manager and must
never use these defaults (``Settings.assert_production_safe`` enforces this).
"""
from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]

_DEV_SECRETS = {
    "RIDWIP_PG_SUPERPASS": "devpass",
    "RIDWIP_ETL_PASSWORD": "dev-etl-password",
    "RIDWIP_API_PASSWORD": "dev-api-password",
    "RIDWIP_PEPPER": "dev-only-pepper-change-me",
    "RIDWIP_JWT_SECRET": "dev-only-jwt-secret-change-me-0123456789",
}


def _load_dotenv(path: Path) -> None:
    if not path.exists():
        return
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        os.environ.setdefault(key.strip(), value.strip().strip('"').strip("'"))


_load_dotenv(REPO_ROOT / ".env")


def _env(name: str, default: str | None = None) -> str:
    value = os.environ.get(name)
    if value is None:
        if default is None:
            default = _DEV_SECRETS.get(name, "")
        return default
    return value


@dataclass(frozen=True)
class Settings:
    environment: str = field(default_factory=lambda: _env("RIDWIP_ENV", "development"))
    pg_host: str = field(default_factory=lambda: _env("RIDWIP_PG_HOST", "localhost"))
    pg_port: int = field(default_factory=lambda: int(_env("RIDWIP_PG_PORT", "5432")))
    pg_superuser: str = field(default_factory=lambda: _env("RIDWIP_PG_SUPERUSER", "postgres"))
    pg_superpass: str = field(default_factory=lambda: _env("RIDWIP_PG_SUPERPASS"))
    source_db: str = field(default_factory=lambda: _env("RIDWIP_SOURCE_DB", "ridwip_source"))
    dw_db: str = field(default_factory=lambda: _env("RIDWIP_DW_DB", "ridwip_dw"))
    etl_password: str = field(default_factory=lambda: _env("RIDWIP_ETL_PASSWORD"))
    api_password: str = field(default_factory=lambda: _env("RIDWIP_API_PASSWORD"))
    pepper: str = field(default_factory=lambda: _env("RIDWIP_PEPPER"))
    jwt_secret: str = field(default_factory=lambda: _env("RIDWIP_JWT_SECRET"))
    jwt_ttl_minutes: int = field(default_factory=lambda: int(_env("RIDWIP_JWT_TTL_MINUTES", "30")))
    landing_dir: Path = field(default_factory=lambda: Path(_env("RIDWIP_LANDING_DIR", str(REPO_ROOT / "synthetic-data" / "output" / "landing"))))
    query_timeout_ms: int = field(default_factory=lambda: int(_env("RIDWIP_QUERY_TIMEOUT_MS", "10000")))
    query_max_rows: int = field(default_factory=lambda: int(_env("RIDWIP_QUERY_MAX_ROWS", "1000")))
    # Incremental extraction re-reads rows whose change column is within this window before the
    # stored watermark, to catch rows committed late with an older timestamp (Bronze absorbs re-reads).
    extract_lookback_hours: float = field(default_factory=lambda: float(_env("RIDWIP_EXTRACT_LOOKBACK_HOURS", "24")))

    # -- connection strings -------------------------------------------------
    def _dsn(self, db: str, user: str, password: str) -> str:
        return (f"host={self.pg_host} port={self.pg_port} dbname={db} user={user} "
                f"password={password} application_name=ridwip")

    def super_dsn(self, db: str = "postgres") -> str:
        return self._dsn(db, self.pg_superuser, self.pg_superpass)

    def source_dsn(self) -> str:
        # Extraction from operational systems uses a read-only account in production.
        # The mock source DB is read with the superuser for simplicity (development only).
        return self._dsn(self.source_db, self.pg_superuser, self.pg_superpass)

    def etl_dsn(self) -> str:
        return self._dsn(self.dw_db, "ridwip_etl", self.etl_password)

    def api_dsn(self) -> str:
        return self._dsn(self.dw_db, "ridwip_api", self.api_password)

    def assert_production_safe(self) -> None:
        if self.environment != "production":
            return
        for name, dev_value in _DEV_SECRETS.items():
            if os.environ.get(name, dev_value) == dev_value:
                raise RuntimeError(f"{name} uses a development default in production")


def get_settings() -> Settings:
    return Settings()
