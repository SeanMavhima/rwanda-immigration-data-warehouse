# RIDWIP: Rwanda Immigration Data Warehouse and Intelligence Platform (prototype)

> **Read this first.**
> - This is an **academic / design prototype**. It is **not** an official or approved DGIE system, and it was built **without access to any DGIE system or data**.
> - Every record in it is **synthetic**: the people, documents, passport and ID numbers are generated, and the border-post codes, volumes and fees are fictional.
> - Institutional facts are cited in `docs/research/`. Anything not confirmed there is marked **UNKNOWN** or stated as an assumption.

RIDWIP is a medallion data warehouse with these layers:
1. mock source systems;
2. **Bronze** (raw, append-only);
3. **Silver** (cleansed, integrated 3NF, tokenised identities);
4. **Gold** (Kimball star schemas);
5. **marts** (aggregate, suppressed);
6. a **semantic** metric layer.

It also has a governed FastAPI backend and a Next.js management console. Personal data is pseudonymised in the warehouse. Dashboards show aggregates only. No analytics make decisions about individuals.

## What works (implemented and tested)
| Area | Evidence |
|---|---|
| Synthetic source systems (visa, passport, permits, citizenship, border, **consular case management at 50 missions, diplomatic-bag dispatch, queue management at every service point**, payments file, flight-aggregate events), scales up to 1M border events | `synthetic-data/generate.py` |
| **DGIE service network**: 112 service points in a ragged hierarchy (HQ → 3 networks → 15 provinces / border sectors / continents → 5 regional and 30 district offices, the RDB desk, 25 airports, lake ports and land posts, 50 missions abroad accredited to about 130 countries). Time zones, local currencies, holidays and Umuganda are included | `common/network.py`, `docs/research/02-service-network-research.md` |
| Ingestion with allow-list contracts, schema-drift detection, SFTP-style manifest checks, idempotent event consumption | `ingestion/`, `tests/pipeline/` |
| Silver standardisation, quarantine, double-scan de-duplication, HMAC tokenisation, deterministic entity resolution (precision 1.000, recall 0.76–0.91 on synthetic truth) | `transformation/sql/silver/` |
| Gold: 18 dimensions (SCD2 person and post), **every Kimball fact type**: 4 transaction, 3 accumulating snapshot, 2 periodic snapshot (semi-additive), 1 factless coverage, 3 bridges (including a closure-table hierarchy). Monthly partitions, and an enterprise **bus matrix** derived from the foreign keys | `transformation/sql/gold/`, `docs/data-model/04-enterprise-network-model.md` |
| 5 marts (13 materialised views), including a **GROUPING SETS OLAP cube** that drills across 5 business processes (national › network › region › office × service × month), plus a semantic layer of 23 metrics with enforced additivity, and small-cell suppression | `database/marts/`, `V4__enterprise_warehouse_expansion.sql` |
| 23 data-quality rules with a quality gate, reconciliation of 11 entities, catalogue, lineage, glossary, fact registry | `ops.*`, `gov.*`, `tests/dq/` |
| Security: MFA (TOTP), RBAC (8 roles), **hierarchy-aware RLS** (scope any node: a post, a province, a continent, a network), column security, guarded query explorer, hash-chained audit, retention purge | `backend/`, `database/warehouse/095_security.sql`, `tests/security/` |
| **Real world map of Rwanda's presence abroad** (Natural Earth geometry bundled locally, d3-geo): 50 missions, 13 honorary consulates (11 open) and the mission serving each of 146 countries, every fact citing its public source, replayable **as at any date** (Brussels closure 2025, Luxembourg 2025, Madrid 2026) | `V5__world_presence.sql`, `common/network.py`, `frontend/components/world-map.tsx`, `docs/research/02-service-network-research.md` §5 |
| **Command Centre** (dark, full-screen national operations view) and **Pitch mode** (8 live slides). An **insight engine** of explainable statistics on scoped aggregates, with no AI service: anomalies, year-on-year trends, queue, no-show, backlog and diplomatic-bag outliers, each with its evidence | `frontend/app/command`, `frontend/app/pitch`, `backend/app/services/insights.py`, `docs/pitch-demo-script.md` |
| Console: 17 pages (executive, **service network** with Rwanda and world maps and office or mission scorecards, **cube explorer**, border with schematic map and drill-down, operations, forecast, warehouse, sources, pipelines, DQ, query explorer, catalogue, lineage, glossary, users, audit, system) | `frontend/` |
| Aggregate demand forecast with a holdout evaluation and a model card | `analytics/forecasting.py`, `docs/analytics/` |
| **145 automated tests passing** (unit, pipeline, DB, DQ, API, security, retention, service network); performance, load and stress harness | `tests/`, `docs/testing/` |

## What is design only (not implemented or not executed here)
- TLS, encryption at rest, vault/HSM secrets, a production identity provider.
- Docker Compose and the Dockerfiles: written but never run, because Docker was not available.
- Airflow DAGs: written but not executed.
- Prometheus and Grafana: the configs are written; only their SQL was validated.
- `pg_dump` backup and restore: the scripts are written, but no client tools were available. The restore verifier was tested on a clone.
- CDC/Kafka, dbt, a self-service BI tool, a Data Vault layer.

See `docs/security/control-mapping.md` for the full status of every requirement.

## Quick start (native, as tested: Windows 11, PostgreSQL 17.12, Python 3.13, Node 24)
```bash
pip install -r requirements-dev.txt
cp .env.example .env                       # set the PostgreSQL connection and replace every "change-me"
python database/migrate.py --reset         # dev only
python synthetic-data/generate.py --scale small
python -m orchestration.runner --mode full
python backend/app/seed_users.py           # demo users, demo databases only
cd backend && python -m uvicorn app.main:app --port 8000      # API + /api/docs
cd frontend && npm ci && npm run build && npx next start -p 3000
python -m pytest                           # builds its own *_test databases
```
Log in at http://localhost:3000 as, for example, `director` or `analyst`, with password `Ridwip-Demo-2026!` and the code from `python backend/app/seed_users.py --otp director`. All demo accounts are listed in `docs/deployment/deployment-guide.md`.

## Documentation map
**Start here:** [docs/00-core-deliverables.md](docs/00-core-deliverables.md) covers the five core deliverables in one document: requirements, design and data sources, tables and relationship diagrams, the data movement process, and how a query works.

| Topic | Document |
|---|---|
| Research, legal context, facts / assumptions / unknowns | `docs/research/01-institutional-legal-research.md`, `docs/research/02-service-network-research.md` (offices, posts, missions) |
| Requirements, stakeholders, use cases, RTM, open questions | `docs/requirements/` |
| Architecture options, ADRs, the 19 diagrams, technology stack | `docs/architecture/`, `diagrams/` |
| Data sources and integration patterns | `docs/etl-elt/source-catalogue.md` |
| Conceptual, logical and physical model; generated table dictionary; enterprise network model (hierarchy, fact types, cube, bus matrix) | `docs/data-model/` |
| ETL/ELT design | `docs/etl-elt/pipeline-design.md` |
| How queries execute (EXPLAIN, optimisation) | `docs/database/query-execution.md` |
| Governance, DQ, processing register | `docs/governance/` |
| Security architecture, DPIA, threat model, control mapping | `docs/security/`, `security/` |
| Dashboards, KPIs, advanced analytics and model card | `docs/analytics/` |
| Test strategy and performance results | `docs/testing/` |
| Deployment, operations, backup/DR | `docs/deployment/`, `deployment/`, `infrastructure/`, `monitoring/` |
| Implementation roadmap and phase reports | `docs/roadmap-and-phase-reports.md` |

## Repository layout
`database/` (migrations by layer), `ingestion/` (connectors, batch, streaming, validation), `transformation/` (SQL; dbt migration notes), `orchestration/` (runner; Airflow DAGs), `backend/`, `frontend/`, `analytics/`, `synthetic-data/`, `security/`, `monitoring/`, `infrastructure/`, `deployment/`, `tests/`, `docs/`, `diagrams/`.

## Ethics and safety constraints applied
- No real data and no connection to government systems.
- No biometrics in the warehouse; no raw identifiers beyond Bronze.
- No nationality risk profiling, watchlists or automated decisions.
- No external AI or cloud services.
- Hosting is not assumed to be authorised anywhere; in-country is assumed (assumption A2).
