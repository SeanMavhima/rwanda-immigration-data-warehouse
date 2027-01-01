# Stakeholders, Business Processes, Use Cases and Traceability (PROPOSED)

> Stakeholder roles are **inferred from DGIE's public service catalogue**. They do not describe DGIE's actual organisational chart, which is UNKNOWN (question Q-ORG-01).

## 1. Stakeholder matrix

| ID | Stakeholder (proposed) | Interest | Influence | Data role | Primary needs | Engagement |
|---|---|---|---|---|---|---|
| SH-01 | DGIE senior management | High | High | Consumer, sponsor | Executive KPIs, trends, strategic reports | Steering committee, monthly |
| SH-02 | Immigration operations | High | Medium | Data owner (applications) | Workload, backlog, processing times | Working group |
| SH-03 | Border management | High | Medium | Data owner (movements) | Volumes by post, peak planning | Working group |
| SH-04 | Passport / travel documents | High | Medium | Data owner | Issuance trends, stock planning | Working group |
| SH-05 | Visa & permits | High | Medium | Data owner | Category trends, decisions | Working group |
| SH-06 | Nationality & citizenship | Medium | Medium | Data owner | Applications by route | Working group |
| SH-07 | Refugee administration (travel documents) | Medium | Medium | Data owner | Aggregate travel-document stats | Consult; strict minimisation |
| SH-08 | ICT department | High | High | System owner | Operability, security, integration | Design authority |
| SH-09 | Data engineering / DBA | High | Medium | Custodian | Maintainable pipelines | Core team |
| SH-10 | Cybersecurity | High | High | Control owner | Threat model, controls, audit | Design authority |
| SH-11 | Data Protection Officer | High | High | Privacy authority | DPIA, minimisation, rights | Approval gate |
| SH-12 | Policy & planning | Medium | Medium | Consumer | Forecasts, scenario analysis | Consult |
| SH-13 | Monitoring & evaluation | Medium | Low | Consumer | Indicator series | Consult |
| SH-14 | NISR / RISA / MINICT (interoperability) | Medium | High | External governance | Standards, data sharing platform | Formal liaison |
| SH-15 | NCSA (regulator) | Low (day-to-day) | High | Regulator | Registration, compliance | Formal |
| SH-16 | Authorised external data providers (for example, the revenue authority, carriers via NPIU) | Medium | Medium | Provider | DSA terms | DSA negotiation |

```mermaid
flowchart TB
  subgraph Govern["Governance and approval"]
    SM[SH-01 Senior management]:::hi
    DPO[SH-11 DPO]:::hi
    SEC[SH-10 Cybersecurity]:::hi
    ICT[SH-08 ICT design authority]:::hi
  end
  subgraph Owners["Data owners (business units)"]
    OPS[SH-02 Operations]
    BOR[SH-03 Border mgmt]
    PAS[SH-04 Passports]
    VIS[SH-05 Visa and permits]
    NAT[SH-06 Nationality]
    REF[SH-07 Refugee TD]
  end
  subgraph Platform["Platform team"]
    DE[SH-09 Data engineering / DBA]
  end
  subgraph Consumers
    PP[SH-12 Policy and planning]
    ME[SH-13 M&E]
  end
  subgraph External
    NISR[SH-14 NISR / RISA / MINICT]
    NCSA[SH-15 NCSA regulator]
    PROV[SH-16 Authorised providers]
  end
  Owners -->|source data and stewardship| DE
  PROV -->|feeds under DSA| DE
  DE -->|governed marts| SM & PP & ME
  DPO -->|DPIA approval| DE
  SEC -->|controls| DE
  ICT -->|hosting and integration| DE
  DE -->|approved aggregates| NISR
  DPO -->|registration and reporting| NCSA
  classDef hi fill:#fde68a,stroke:#92400e
```

*Explanation:* governance stakeholders (yellow) approve the platform. Business units own and steward their source data. The platform team acts as custodian. Consumers receive only governed marts. External bodies either set standards, regulate, or exchange data under agreements.

## 2. Business process catalogue (as inferred from public services)

| ID | Process | Trigger | Key events (data captured) | Output | Source domain |
|---|---|---|---|---|---|
| BP-01 | Visa application and decision | Online application (IREMBO) or arrival at a border | submitted -> paid -> reviewed -> approved/rejected -> issued | Visa | Visa |
| BP-02 | Passport application and issuance | Citizen application | submitted -> paid -> enrolled -> printed -> issued/collected | e-Passport | Passport |
| BP-03 | Residence / work permit | Application | submitted -> paid -> reviewed -> decision -> issued | Permit | Permit |
| BP-04 | Citizenship application | Application | submitted -> assessed -> decision | Certificate | Nationality |
| BP-05 | Border crossing | Traveller presents at a post | entry/exit recorded with document and post | Movement record | Border |
| BP-06 | Advance passenger information | Carrier transmission (check-in closure, off-blocks) | Manifest received -> assessed (NPIU) | Flight aggregate | API/PNR |
| BP-07 | Fee payment | Application | Payment initiated -> confirmed | Revenue | Payment |
| BP-08 | Refugee travel document | Recognised refugee application | submitted -> decision -> issued | Travel document | Refugee TD |

```mermaid
flowchart LR
  A([Applicant]) --> B[Submit application<br/>IREMBO or counter]
  B --> C[Pay fee]
  C --> D{Review}
  D -->|More info| B
  D -->|Approve| E[Issue document]
  D -->|Reject| F[Notify rejection]
  E --> G([Document collected])
  B -. event .-> W[(RIDWIP Bronze)]
  C -. event .-> W
  D -. event .-> W
  E -. event .-> W
```

*Explanation:* the generic application lifecycle shared by BP-01–BP-04 and BP-08. Each state change is an event that the warehouse captures, which allows processing-time measurement between any two states (FactProcessingTimes).

## 3. Use-case catalogue

| UC | Actor | Goal | Data used | Mart | Req |
|---|---|---|---|---|---|
| UC-01 | Director General | See this month's applications, approvals and backlog against last year | Application facts | Strategic | RR-01 |
| UC-02 | Head of Border Mgmt | Identify peak days per border post for staffing | Movement facts | Border | RR-03 |
| UC-03 | Service manager | Track P90 processing time against the service charter target | Processing facts | Operations | RR-02 |
| UC-04 | Finance officer | Reconcile daily revenue per service | Revenue facts | Revenue | RR-04, FR-06 |
| UC-05 | Data steward | Investigate failing DQ rules | DQ results | Governance | FR-12 |
| UC-06 | Data engineer | Re-run a failed pipeline safely | Run log | - | FR-11, TR-05 |
| UC-07 | Analyst | Ad-hoc query on aggregates | Gold marts | Any | FR-15 |
| UC-08 | Security auditor | Verify that no audit tampering occurred | Audit chain | - | SR-06 |
| UC-09 | DPO | Locate a data subject's pseudonymous records for a rights request | Re-id vault | - | FR-20 |
| UC-10 | Planner | Forecast next 6 months of visa demand | Monthly series | Strategic | FR-19 |

## 4. Requirements traceability matrix

| Req | Use case | Design artefact | Implementation | Test |
|---|---|---|---|---|
| FR-01..04, FR-06 | UC-01..04 | [data flow](../architecture/02-architecture-views.md#d8-source-to-target-data-flow-diagram) | `ingestion/batch/extract_sources.py` | `tests/pipeline/test_pipeline_end_to_end.py` |
| FR-05, LR-04 | UC-02 | [ADR-004](../architecture/01-architecture-options-and-adrs.md) | `ingestion/streaming/api_event_consumer.py` | `test_api_aggregates_contain_no_person_fields` |
| FR-08 | UC-01 | [entity resolution](../etl-elt/pipeline-design.md#4-required-behaviours-and-where-they-are-proven) | `transformation/sql/silver/030_entity_resolution.sql` | `test_entity_resolution_links_same_person` |
| FR-09, DR-06 | - | [SCD](../data-model/01-modelling-approach-and-conceptual-model.md#7-relationship-and-key-concepts-with-examples-from-this-schema) | `transformation/sql/gold/010_dimensions.sql` | `test_increment_scd2_and_late_arrivals` |
| FR-10, RR-01..06 | UC-01..04 | [dashboards](../analytics/dashboards-and-kpis.md) | `backend/app/routers/analytics.py`, `frontend/` | `tests/api/test_analytics.py` |
| FR-11 | UC-06 | - | `orchestration/runner.py` | `test_pipeline_idempotent` |
| FR-12, RR-05 | UC-05 | [DQ](../governance/data-governance-framework.md) | `ingestion/validation/` | `tests/dq/test_rules.py` |
| FR-13, FR-14 | UC-05 | [catalogue](../governance/data-governance-framework.md) | `database/warehouse/080_governance_audit_app.sql` | `test_catalogue_covers_gold` |
| FR-15, SR-08 | UC-07 | [query explorer](../security/security-architecture.md#8-api-security) | `backend/app/services/query_guard.py` | `tests/security/test_query_guard.py` |
| SR-01..04 | All | [security architecture](../security/security-architecture.md) | `backend/app/security/`, `database/warehouse/095_security.sql` | `tests/security/` |
| SR-06 | UC-08 | - | `database/warehouse/080_governance_audit_app.sql` (`audit.event`) | `test_audit_chain_detects_tampering` |
| DR-03 | - | [DPIA](../security/dpia.md) | Gold DDL | `test_no_pii_columns_in_gold_or_marts` |
| FR-19 | UC-10 | [AI governance](../analytics/advanced-analytics.md) | `analytics/forecasting.py` | `tests/analytics/test_forecast.py` |
