"""RIDWIP API: FastAPI application (OpenAPI contract at /api/openapi.json).

DEVELOPMENT PROTOTYPE. Synthetic data only. Not an officially approved DGIE system.
"""
from __future__ import annotations

import sys
import time
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
for p in (ROOT, ROOT / "backend"):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

from fastapi import FastAPI, Request  # noqa: E402
from fastapi.middleware.cors import CORSMiddleware  # noqa: E402
from fastapi.responses import PlainTextResponse  # noqa: E402

from contextlib import asynccontextmanager  # noqa: E402

from app.db import api_connect, close_pool  # noqa: E402
from app.routers import admin, analytics, auth, catalog, dq, insights, network, pipelines, query, system  # noqa: E402
from common.config import get_settings  # noqa: E402

get_settings().assert_production_safe()

@asynccontextmanager
async def lifespan(_app):
    yield
    close_pool()


app = FastAPI(title="RIDWIP API", lifespan=lifespan, version="0.1.0",
              description="Rwanda Immigration Data Warehouse and Intelligence Platform. Development prototype "
                          "(synthetic data only; not an approved DGIE system).",
              openapi_url="/api/openapi.json", docs_url="/api/docs", redoc_url=None)

app.add_middleware(CORSMiddleware, allow_origins=["http://localhost:3000", "http://127.0.0.1:3000"],
                   allow_methods=["GET", "POST", "PATCH"], allow_headers=["Authorization", "Content-Type"])

_requests: dict[tuple[str, int], int] = defaultdict(int)
_latency: dict[str, float] = defaultdict(float)


@app.middleware("http")
async def security_and_metrics(request: Request, call_next):
    t0 = time.perf_counter()
    response = await call_next(request)
    route = request.scope.get("route")
    path = getattr(route, "path", "unmatched")
    _requests[(path, response.status_code)] += 1
    _latency[path] += time.perf_counter() - t0
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["X-Frame-Options"] = "DENY"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["Cache-Control"] = "no-store"
    if not request.url.path.startswith("/api/docs"):
        response.headers["Content-Security-Policy"] = "default-src 'none'; frame-ancestors 'none'"
    return response


for r in (auth.router, analytics.router, network.router, insights.router, catalog.router, pipelines.router, dq.router,
          query.router, admin.router, system.router):
    app.include_router(r, prefix="/api")


@app.get("/api/health", tags=["system"])
def health():
    try:
        with api_connect(autocommit=True) as c:
            c.execute("SELECT 1")
        return {"status": "ok", "database": "reachable"}
    except Exception as exc:  # noqa: BLE001
        return {"status": "degraded", "database": type(exc).__name__}


@app.get("/metrics", include_in_schema=False)
def prometheus_metrics():
    lines = ["# HELP ridwip_http_requests_total HTTP requests by route and status",
             "# TYPE ridwip_http_requests_total counter"]
    for (path, code), n in sorted(_requests.items()):
        lines.append(f'ridwip_http_requests_total{{route="{path}",status="{code}"}} {n}')
    lines += ["# HELP ridwip_http_request_seconds_sum Total request latency by route",
              "# TYPE ridwip_http_request_seconds_sum counter"]
    for path, s in sorted(_latency.items()):
        lines.append(f'ridwip_http_request_seconds_sum{{route="{path}"}} {s:.6f}')
    return PlainTextResponse("\n".join(lines) + "\n")
