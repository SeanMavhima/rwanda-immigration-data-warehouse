# Technology Stack: Comparison and Selection

**Selection criteria**, weighted by the drivers in `01-architecture-options-and-adrs.md`:
1. Can run in-country and on-premises, with no mandatory foreign cloud (LR-01).
2. Open standards and portability (NFR-04).
3. Local skills and community.
4. Security features (RLS, auditing, encryption).
5. Licence cost.
6. Maturity.

"Used" means the component runs in the prototype. "Recommended" means production guidance, not deployed here.

## 1. Comparison by layer

| Layer | Options considered | Choice | Why | Status |
|---|---|---|---|---|
| Warehouse DBMS | PostgreSQL; SQL Server; Oracle; ClickHouse; Snowflake/BigQuery/Redshift; DuckDB | **PostgreSQL 17** | Open source, no licence. Native RLS, column grants, partitioning, parallel query, pgcrypto. Runs on-premises. Large community. Cloud DWs are excluded by default (foreign hosting not assumed authorised). ClickHouse is faster for wide scans but has weaker RLS and transactional semantics; it is kept as a future scale-out option for marts | **Used** (17.12) |
| Columnar acceleration | Citus columnar; TimescaleDB; ClickHouse marts | Defer | Not needed at the measured scale (see performance results) | Recommended only if the SLOs are missed |
| Orchestration | Apache Airflow; Dagster; Prefect; cron + scripts | Prototype: **dependency-ordered Python runner**; production: **Airflow** | The runner is a small, testable DAG with retries, a quality gate and run logging in `ops.*`. Airflow is the most widely known option and has an on-premises deployment pattern. Dagster is a close alternative with asset lineage | Runner **used**; Airflow DAG file provided but **not executed** |
| Transformation | dbt Core; SQL scripts; Spark | **Plain SQL files** (dbt-compatible layout) | Fewest dependencies. The SQL is set-based and idempotent. dbt adds docs, tests and lineage and is recommended once the team adopts it | SQL **used**; dbt **not used** |
| Ingestion | Custom connectors; Airbyte; Debezium (CDC); Kafka Connect; NiFi | **Custom Python connectors** (watermark pull, SFTP + manifest, event consumer) | Allow-list contracts and tokenisation hooks are easier to enforce in a small connector. Debezium + Kafka is recommended for border CDC at production volume | Connectors **used**; CDC **design** |
| Streaming | Kafka; RabbitMQ; NATS; Redis Streams | **Kafka** only if near-real-time is confirmed | ADR justification: border events at high frequency; replay; multiple consumers. The prototype uses a JSON-lines file with an idempotent consumer as a broker stand-in | **Design** |
| Data quality | Great Expectations; Soda; dbt tests; SQL rules | **SQL rules in `ops.dq_rule`** | No extra runtime; results kept per run; quality gate. They map one-to-one to dbt tests or Soda checks | **Used** |
| Backend API | FastAPI; Django REST; Spring Boot; .NET | **FastAPI** (Python 3.13) | Same language as the ETL and analytics; typed models; OpenAPI docs generated automatically | **Used** (0.139) |
| DB driver / pool | psycopg 3; SQLAlchemy; asyncpg | **psycopg 3 + psycopg-pool** | Server-side parameter binding, `SET LOCAL ROLE`, and a pool reset hook that clears role and scope | **Used** |
| Auth | Keycloak; government IdP (OIDC/SAML); local | Prototype: **local PBKDF2 + TOTP + JWT**; production: **government IdP** or **Keycloak** (self-hosted) | Self-contained for testing. Production must use the national IdP if one exists (U8) | Local **used** |
| Frontend | Next.js/React; Angular; Vue; Superset/Metabase only | **Next.js 16 + React 19 + Tailwind 4**, with charts written as SVG | One console for dashboards, catalogue, lineage, query explorer and admin. Custom SVG charts keep the bundle small, need no CDN, and follow the colour rules | **Used** |
| BI tool (self-service) | Apache Superset; Metabase; Power BI; Tableau | **Superset** (optional, recommended) | Open source, on-premises, connects to PostgreSQL with RLS by DB role. Power BI/Tableau need licences and often cloud services | **Not deployed** |
| Forecasting | statsmodels; Prophet; scikit-learn | **statsmodels Holt-Winters** + naive baselines | Transparent, small, explainable | **Used** (0.14.5) |
| Observability | Prometheus + Grafana; ELK/OpenSearch; Loki | **Prometheus + Grafana + Loki** | Open source, on-premises; postgres_exporter. Config files provided | Config **provided**, **not run** |
| Containers | Docker Compose; Kubernetes; VMs | **Docker Compose** for dev/test; **VMs or Kubernetes** for production according to the government data-centre standard | Docker was unavailable on the build machine, so the compose file is untested | **Provided, not executed** |
| Backups | pg_dump; pgBackRest; Barman | **pgBackRest** (production), **pg_dump** (prototype scripts) | WAL archiving, PITR, encryption, retention | pg_dump scripts **provided** |
| Secrets | HashiCorp Vault; government HSM/KMS; env files | **Vault** or the national HSM | Pepper custody | env files only (dev) |
| Testing | pytest; Playwright; k6/Locust | **pytest + httpx**; load via the Python benchmark harness | Already in the stack | **Used** |

## 2. Versions used in the prototype (measured 18 Dec 2026)
PostgreSQL 17.12, Python 3.13, FastAPI 0.139.0, Uvicorn 0.51.0, psycopg 3.3.10, psycopg-pool 3.3.4, PyJWT 2.10.1, statsmodels 0.14.5, pytest 8.4.2, httpx 0.28.1, Node 24.13, Next.js 16.5.3, React 19.3.1, Tailwind CSS 4.3.5, TypeScript 5.x.

## 3. What would change at national scale
1. CDC from operational replicas (Debezium) into Kafka, with Bronze written by a sink consumer.
2. Airflow (or Dagster) replacing the in-process runner, with the same task graph.
3. A PostgreSQL primary plus a streaming replica dedicated to BI reads, and pgBackRest.
4. If the fact tables exceed roughly 10⁹ rows or mart refreshes miss their window: incremental mart maintenance, a columnar extension, or a ClickHouse mart replica fed from Gold.
5. The government IdP, Vault/HSM, and centralised logging into the national SOC (if one exists, UNKNOWN).
