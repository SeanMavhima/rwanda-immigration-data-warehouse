# Phase Reports and Implementation Roadmap

Each phase report gives: the work completed, the files produced, the decisions made, the open questions, the risks, the acceptance criteria and their status, and what comes next. "Met" means it was verified on synthetic data in the prototype environment.

---

## Phase 1: Research and institutional requirements
- **Completed:** desk research of DGIE's public service catalogue, Rwandan immigration, nationality, refugee, API/PNR and data-protection laws, national data-sharing and governance frameworks, and ICAO/IATA standards. 26 sources (S1–S26), each with a URL, date, finding, implication and confidence. The facts (C1–C5), assumptions (A1–A6) and unknowns (U1–U10) are separated.
- **Files:** `docs/research/01-institutional-legal-research.md`
- **Decisions:** treat every DGIE system as UNKNOWN; design vendor-neutral connectors; keep API/PNR passenger data out of scope (aggregates only).
- **Questions:** U1–U10, expanded in `docs/requirements/03-stakeholder-questions.md`.
- **Risks:** article-level legal detail comes from secondary sources and needs legal verification.
- **Acceptance:** every institutional claim is cited or marked as an assumption (**Met**).
- **Next:** derive requirements.

## Phase 2: Business process analysis and requirements
- **Completed:**
  - requirement sets FR, NFR, TR, DR, RR, SR, LR, IR, PR and BC, each with ID, justification, stakeholder, MoSCoW priority, acceptance criteria, dependencies and risks;
  - stakeholder matrix, process catalogue and use cases UC-01...;
  - RTM, linked to design, code and tests;
  - stakeholder questions.
- **Files:** `docs/requirements/01-...`, `02-...`, `03-stakeholder-questions.md`
- **Decisions:** analysts need aggregates (A5); case-level work stays in operational systems.
- **Questions:** Q-ORG-01, Q-BI-01..03.
- **Risks:** requirements are inferred without stakeholder interviews.
- **Acceptance:** every Must requirement traces to a test or is marked design / blocked (**Met**; see `docs/security/control-mapping.md`).
- **Next:** architecture.

## Phase 3: Enterprise architecture
- **Completed:**
  - six options compared and scored (medallion recommended, 73/80; Data Vault deferred);
  - 12-layer mapping; 13 ADRs;
  - all 19 diagrams, validated with the Mermaid parser and exported to SVG;
  - technology stack comparison.
- **Files:** `docs/architecture/01-...`, `02-architecture-views.md`, `03-technology-stack.md`, `diagrams/**`
- **Decisions:**
  - ADR-002: operational and analytical systems are separated;
  - ADR-011: source allow-list;
  - ADR-012: deterministic entity resolution;
  - ADR-013: no autonomous decisions.
- **Questions:** Q-INF-01 (hosting), Q-SEC-02 (IdP).
- **Risks:** the target network and hosting are unknown.
- **Acceptance:** every mandatory diagram exists with an explanation (**Met**).
- **Next:** data model.

## Phase 4: Conceptual and logical modelling
- **Completed:**
  - domains A–M evaluated;
  - candidate dimensions and facts justified;
  - conceptual ERD;
  - Silver 3NF and Gold galaxy logical models;
  - key, SCD, relationship and normalisation concepts, with examples from the schema.
- **Files:** `docs/data-model/01-...`, `02-...`
- **Decisions:**
  - Inmon-lite Silver plus Kimball Gold;
  - SCD2 for person and service category, type 1 for reference descriptions;
  - person–nationality bridge (M:N).
- **Acceptance:** the model documentation matches the live database (**Met**; checked against the DB, and the table dictionary is generated from it).
- **Next:** physical design.

## Phase 5: Physical database design
- **Completed:** DDL for every layer, monthly partitioning of the movement fact, indexing strategy, constraints, RLS, column grants, and the generated table dictionary (116 relations).
- **Files:** `database/**`, `database/tools/generate_table_dictionary.py`, `docs/data-model/03-table-dictionary.md`
- **Decisions:** surrogate keys with an Unknown member (−1); BRIN index on date; materialised marts wrapped in views.
- **Risks:** foreign keys on the facts slow bulk loads (measured in Phase 11).
- **Acceptance:** migrations apply from scratch; tests pass (**Met**).
- **Next:** ingestion.

## Phase 6: Ingestion and transformation
- **Completed:**
  - watermark, file and event connectors;
  - a single idempotent Bronze write path;
  - Silver standardisation, quarantine, dedup, tokenisation and entity resolution;
  - SCD2 dimensions; facts with late-arriving data;
  - reconciliation; a runner with retries and a DQ gate.
- **Files:** `ingestion/**`, `transformation/sql/**`, `orchestration/runner.py`, `docs/etl-elt/**`
- **Decisions:** HMAC with a pepper (fails closed); full and incremental modes; Kafka only when near-real-time is confirmed.
- **Acceptance:** reconciliation balances, idempotent re-run, deterministic full refresh, schema drift detected, tampered file rejected (**Met**, `tests/pipeline`).
- **Next:** warehouse.

## Phase 7: Warehouse implementation
- **Completed:** Gold dimensions and facts loaded end to end, catalogue sync, statistics task, lineage edges.
- **Acceptance:** ER precision ≥ 0.99 and recall ≥ 0.70 (**Met**: 1.000 / 0.763 at small scale). One current SCD2 version per person, with no overlaps (**Met**).
- **Risks:** recall is limited for travellers with no shared identifier. Probabilistic matching would need human review.
- **Next:** marts.

## Phase 8: Data marts and semantic layer
- **Completed:** operations, border, revenue and strategic marts; 14 semantic metrics; suppression function.
- **Acceptance:** no person columns in the marts or semantic layer, and small cells are suppressed (**Met**, tested).
- **Next:** dashboards.

## Phase 9: Analytics and dashboards
- **Completed:** 15-page console with role-based navigation, KPI cards, time series, bars, heatmap, schematic map, drill-down, CSV export (audited), and an aggregate forecast with a model card.
- **Files:** `frontend/**`, `backend/app/routers/analytics.py`, `analytics/forecasting.py`, `docs/analytics/**`
- **Decisions:** custom SVG charts with a validated palette; a schematic map instead of unapproved boundary data.
- **Risks:** forecast accuracy is poor on low-volume series (MAPE shown to the user).
- **Acceptance:** every requirement-12 indicator is visible to the right roles, and no case data is shown (**Met**). Bilingual UI (**Not met**, NFR-05 is a Could).
- **Next:** security.

## Phase 10: Security and governance
- **Completed:** MFA, RBAC, RLS, CLS, query guard, hash-chained audit, retention purge, catalogue and classification, DQ framework, DPIA draft, processing register, threat model, control mapping, secrets policy.
- **Files:** `backend/app/security/**`, `database/warehouse/095_security.sql`, `docs/security/**`, `docs/governance/**`, `security/**`
- **Open:** TLS, encryption at rest, vault, IdP, external audit sink (design); DPO sign-off (blocked).
- **Acceptance:** the security and access tests pass (**Met**). Production controls (**Not met**; listed as go-live gates).
- **Next:** testing and performance.

## Phase 11: Testing and performance optimisation
- **Completed:** 106 automated tests; benchmark harness (query latency, pipeline, API load, 10M-row stress); large-scale testing found and fixed five defects that the small-scale tests could not show: a quadratic DQ rule, RLS and ETL functions that blocked parallel plans (2.3–3.2× on 10M rows), a connection-pool reset bug (API p95 1,024 -> 458 ms), a costly no-change incremental run (idle short-circuit), and **incremental extraction that missed back-dated rows** (lookback window plus regression test; reconciliation caught it). It also measured the FK-check cost on fact loads.
- **Files:** `tests/**`, `docs/testing/test-strategy.md`, `docs/testing/performance-results.md`, `docs/database/query-execution.md`
- **Acceptance:** PR-01 and PR-02 **Met**. The proposed API, drill-down and full-history SLOs are **Met after the fixes**. Extraction completeness is guaranteed only within the lookback window, so CDC is needed. The pipeline was not tested at 10M rows. See the SLO table in `performance-results.md` §6.
- **Next:** deployment.

## Phase 12: Deployment and documentation
- **Completed:** native deployment (tested); Docker Compose, Dockerfiles, nginx TLS, PostgreSQL configs, pg_hba, monitoring stack and Airflow DAGs (written, not executed); backup and restore scripts with a tested verifier; deployment and operations guide; README.
- **Acceptance:** a new developer can reproduce the system from the README (native path verified on the build machine).

---

## Roadmap after the prototype (proposed)

| Stage | Duration (indicative) | Scope | Exit criteria |
|---|---|---|---|
| 0. Confirmation | 1–2 months | Answer the stakeholder questions; name owners and stewards; agree the legal basis and retention; choose hosting and the IdP | Signed scope, DPIA started |
| 1. Pilot (one domain) | 3–4 months | Visa applications from a read replica, in the approved environment; TLS, vault, IdP; Airflow; management dashboard for one unit | DPIA approved; restore drill passed; UAT-01..09 passed |
| 2. Border domain | 3 months | CDC from the border system; post-level RLS; capacity tests at real volumes; FK bulk-load optimisation; set-based tokenisation | Freshness SLO met; reconciliation at 100 % |
| 3. Remaining domains | 4–6 months | Permits, passports, citizenship, revenue; data-sharing agreements; Superset for analysts | All Must requirements met |
| 4. Advanced analytics | ongoing | Workload forecasting per post and service; DQ anomaly detection; bias review per model | Model cards approved by the governance council |
