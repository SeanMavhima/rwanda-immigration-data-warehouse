# Data modelling approach and conceptual model

> Synthetic prototype. The domains below are **proposed integration domains**, not confirmed DGIE systems (U1).

## 1. Store types and where each fits

| Store | Purpose | Shape | In RIDWIP |
|---|---|---|---|
| **OLTP** database | Run the business: capture applications, decisions and crossings with full integrity, many small concurrent writes | Normalised (3NF+), row-oriented, short transactions | The operational systems (mocked as `visa_sys`, `border_sys`, ...). RIDWIP **never** writes to them |
| **Operational data store (ODS)** | Near-real-time, integrated, current-state copy for operational reporting | 3NF, frequently refreshed, little history | Not built. `silver` plays a similar integrated role but is batch-refreshed and keeps history. An ODS would be justified only if near-real-time operational dashboards become a confirmed requirement (ADR-006) |
| **Data lake** | Cheap storage of raw data in any format, schema-on-read | Files or objects | Not built. `bronze` (append-only JSONB) gives the reprocessing benefit of a lake without a separate platform |
| **OLAP / data warehouse** | Integrated, historical, subject-oriented, non-volatile data for analysis | Dimensional (stars), read-optimised | `gold` (conformed dimensions + 4 fact tables) |
| **Data mart** | Subject- or audience-specific subset, often pre-aggregated | Stars or aggregate tables | `mart_ops`, `mart_border`, `mart_revenue`, `mart_strategic` (materialised views + scope-filtered views) |
| **Semantic model** | Business definitions of metrics and dimensions, independent of physical tables | Metadata | `semantic.metric` (14 governed metrics) used by the API, the dashboards and the exports |

Why keep them separate? OLTP must stay fast and authoritative for case work. Analytical queries scan millions of rows and would compete for the same resources. Analytical copies are also minimised and pseudonymised, which an OLTP system cannot be (engineering rule 9).

## 2. Schema patterns compared

| Pattern | Strengths | Weaknesses | When to use | Used here? |
|---|---|---|---|---|
| **Star schema** | Few joins, intuitive for BI, good for the cost-based optimiser (fact plus small dimensions) | Dimension attributes are repeated (denormalised) | Most analytical subject areas | **Yes**: every Gold fact |
| **Snowflake schema** | Less redundancy and clearer hierarchies (country -> region) | More joins, harder for self-service users | Very large or shared hierarchies, strict reference-data control | **Partly**: `dim_border_post -> dim_geography` and `-> dim_country` (neighbour country) are snowflaked, because geography is a shared reference hierarchy |
| **Galaxy / fact constellation** | Several facts share conformed dimensions, so you can drill across (for example applications vs. revenue by service and month) | Requires dimension conformance discipline | An enterprise warehouse with several business processes | **Yes**: four facts share `dim_date`, `dim_service`, `dim_country`, `dim_organisation`, `dim_person` |
| **Data Vault 2.0** | Auditable, insert-only, absorbs source change without remodelling, parallel loading | Many tables, needs a presentation layer, steeper learning curve | Many volatile sources, strong audit or regulatory history needs | **Evaluated, deferred** (ADR-002, diagram D12) |

## 3. Domain evaluation (brief section 6, A–M)

| Domain | Decision | Rationale | Implementation |
|---|---|---|---|
| A. Person and identity | **In, pseudonymised** | Needed to count unique people and link services. Raw identifiers would be disproportionate | `silver.person`, `person_xref`, `identity_token` (HMAC). `gold.dim_person` has no names or document numbers, only a birth year |
| B. Immigration application (generic) | **In** | A common lifecycle for all services (submitted -> decided -> issued) enables cross-service KPIs | `gold.fact_application` (accumulating snapshot) |
| C. Visa | **In** | Highest-volume service | `silver.visa_*`, `gold.v_fact_visa_application`, `v_fact_visa_decision` |
| D. Passport and travel document | **In** | Issuance trends and processing times | `silver.passport_*`, `v_fact_passport_issuance`. The passport number is tokenised |
| E. Residence permit | **In** | Permits and stays | `silver.permit_*` (classes RES_*) |
| F. Work permit | **In** | Same source system as permits in the mock, different service | `dim_service` WORK_PERMIT, `v_fact_permit_issuance` |
| G. Citizenship and nationality | **In, aggregate** | Very sensitive. Only counts and durations are needed | `silver.citizenship_case`, `fact_application` (service CITIZENSHIP), `bridge_person_nationality` |
| H. Border movement | **In** | Core volume analytics | `silver.border_crossing`, `gold.fact_border_movement` (partitioned) |
| I. API/PNR | **Flight-level aggregates only** | Law 006/2024 purpose limitation. Passenger-level data stays with the NPIU | `silver.api_flight`, `gold.fact_flight_movement`. No passenger rows |
| J. Refugee administration | **Out** (aggregates only, by future agreement) | Law 042/2024; highest sensitivity; there is no analytical need for case data | Not modelled. `dim_document_type` includes the refugee travel document type so that *counts* of crossings with it are possible |
| K. Revenue and payment | **In** | Revenue KPIs, fee accuracy checks (DQ04) | `silver.payment`, `gold.fact_revenue` with FX conversion |
| L. Organisational and operational | **In** | Scope for row-level security, office performance | `ref.org_unit`, `gold.dim_organisation`, `ops.*` (pipeline operations) |
| M. Audit and governance | **In** | Accountability, lineage, DQ | `audit.event` (hash chain), `gov.*`, `ops.dq_*` |

## 4. Candidate dimensions (brief section 6) and what was built

| Candidate | Built as | SCD | Justification |
|---|---|---|---|
| DimPerson | `gold.dim_person` | Mixed: 0 (birth year), 1 (sex correction, source count), 2 (nationality), 3 (`previous_nationality_sk`) | Pseudonymous key `person_pid` (HMAC-derived) and surrogate `person_sk`. Counts unique travellers without identifying them |
| DimNationality | `gold.dim_nationality` (role-playing **view** over `dim_country`) | 1 | Nationality and country are the same ISO 3166 domain. One table avoids divergence |
| DimCountry | `gold.dim_country` | 1 | ISO 3166-1 plus ICAO special codes (XXA/XXB/XXC/XXX); `nationality_group` for analysis |
| DimDate | `gold.dim_date` | 0 (static) | 2015–2030; fiscal year July–June (Rwanda's fiscal year); `-1` unknown member |
| DimTime | `gold.dim_time` | 0 | Minute grain (1,440 rows); hour and period-of-day for hourly profiles |
| DimBorderPost | `gold.dim_border_post` | **2** | Posts can change type or become one-stop posts; history must remain correct |
| DimVisaType | `gold.dim_visa_type` (view over `dim_service_category`) | **2** | Fees change over time (demo: one category's fee changes on 2024-01-01) |
| DimPermitType | `gold.dim_permit_type` (view) | 2 | Same mechanism as visa type |
| DimApplicationStatus | `gold.dim_application_status` | 1 | Conformed status codes across services (each source uses its own codes, mapped via `ref.code_map`) |
| DimDocumentType | `gold.dim_document_type` | 1 | Passport, national ID card, laissez-passer, refugee travel document, ... |
| DimService | `gold.dim_service` | 1 | Five services with **illustrative** charter target days |
| DimOrganisation | `gold.dim_organisation` | 1 | HQ, (fictional) provincial offices, border posts: the RLS scope unit |
| DimGeography | `gold.dim_geography` | 1 | All 30 districts in 5 provinces (public administrative structure) |
| *(added)* DimChannel | `gold.dim_channel` | 0 | Online, office, mobile money, ... (static ids) |
| *(added)* DimAgeBand | `gold.dim_age_band` | 0 | Ages are banded, never shown as exact ages, which limits re-identification |
| *(added)* DimMovementProfile | `gold.dim_movement_profile` | 0 | **Junk dimension**: direction × transport mode (8 combinations plus an Unknown member) instead of two low-cardinality columns |

## 5. Candidate facts (brief section 6) and what was built

| Candidate | Decision | Implementation and justification |
|---|---|---|
| FactImmigrationApplications | **Built** | `gold.fact_application`: one **accumulating-snapshot** row per application across all services. Milestone dates are role-playing `dim_date` keys. Additive measures plus `processing_days` |
| FactVisaApplications | **View** | `gold.v_fact_visa_application`: a filter on the conformed fact avoids a second copy that could diverge |
| FactVisaDecisions | **View** | `gold.v_fact_visa_decision` (decided rows) |
| FactPassportIssuance | **View** | `gold.v_fact_passport_issuance` (`issued_date_key > 0`) |
| FactPermitIssuance | **View** | `gold.v_fact_permit_issuance` |
| FactProcessingTimes | **View + mart** | `gold.v_fact_processing_time`, and `mart_ops.mv_processing_time_monthly` (P50/P90 need the row-level distribution, so they are pre-computed) |
| FactBorderMovements | **Built** | `gold.fact_border_movement`: **transaction** fact, partitioned monthly, degenerate `event_id`, BRIN on date |
| FactRevenueTransactions | **Built** | `gold.fact_revenue`: transaction grain (one payment), `is_reversal` for refunds; USD and RWF at the day's illustrative FX rate |
| FactServiceDelivery | **Mart** | Derived as `mart_ops.mv_application_monthly` (received, decided, backlog, within-target). A separate fact would duplicate `fact_application` |
| FactOperationalEvents | **Not built** | No source of operational events (queue tickets, staff rosters) has been confirmed. Pipeline operations are already in `ops.etl_run` and `ops.etl_task_run`. Add a fact when a source is confirmed |
| *(added)* FactFlightMovement | **Built** | `gold.fact_flight_movement`: per-flight aggregate counts from the NPIU domain. No passengers |

## 6. Conceptual model

```mermaid
erDiagram
  PERSON ||--o{ APPLICATION : "applies for"
  PERSON ||--o{ BORDER_CROSSING : makes
  PERSON }o--o{ NATIONALITY : holds
  APPLICATION }o--|| SERVICE : "is for"
  APPLICATION ||--o{ PAYMENT : "is paid by"
  APPLICATION }o--|| ORGANISATION_UNIT : "is handled by"
  APPLICATION ||--o| TRAVEL_DOCUMENT : "may result in"
  BORDER_CROSSING }o--|| BORDER_POST : "happens at"
  BORDER_CROSSING }o--|| TRAVEL_DOCUMENT : "uses"
  BORDER_POST }o--|| GEOGRAPHY : "is located in"
  FLIGHT ||--o{ BORDER_CROSSING : "aggregates (counts only)"
  ORGANISATION_UNIT ||--o{ BORDER_POST : operates
```

Entities and their meaning:

- A **person** is a real individual, known only through pseudonymous tokens.
- An **application** is a request for a service (visa, passport, permit, citizenship).
- A **border crossing** is one entry or exit event.
- A **travel document** is the document presented. Its number is never stored in clear text after Bronze.
- A **flight** contributes aggregate counts only.
- The **nationality** relationship is many-to-many: a person may hold several nationalities over time, resolved by the bridge table.

## 7. Relationship and key concepts, with examples from this schema

| Concept | Meaning | Example in RIDWIP |
|---|---|---|
| One-to-one | Each A has at most one B | `silver.person` ↔ the current `gold.dim_person` version (one current row per `person_pid`, enforced by the partial unique index `dim_person_current_uq`) |
| One-to-many | One A, many B | `dim_service` -> `fact_application`; `silver.visa_applicant` -> `silver.visa_application` |
| Many-to-many | Many A to many B, resolved by a bridge | person ↔ nationality via `gold.bridge_person_nationality` (with `allocation_weight` so weighted counts sum to one per person) |
| Bridge table | An associative table carrying the M:N relationship and its attributes | `bridge_person_nationality`; `silver.person_xref` (source record -> person) |
| Composite key | A key of several columns | `fact_border_movement` PK `(movement_date, movement_sk)` (the partition key must be in the PK); `person_xref` PK `(source_system, source_person_id)` |
| Surrogate key | A meaningless integer assigned by the warehouse | `*_sk` columns (identity columns). They insulate facts from source key changes and make SCD2 possible |
| Natural (business) key | The source's identifier | `application_nk`, `event_id`, `payment_nk`, ISO `iso3`. Kept for reconciliation; unique per source |
| SCD Type 0 | Never changes | `dim_date`; `dim_person.birth_year` (the original value is kept) |
| SCD Type 1 | Overwrite, no history | `dim_country.country_name`; `dim_person.sex_code` (data correction) |
| SCD Type 2 | New row per change, with `valid_from`, `valid_to`, `is_current` | `dim_border_post`, `dim_service_category` (fee history), `dim_person` (nationality). Facts join **point-in-time**: `event_ts` is between `valid_from` and `valid_to` |
| SCD Type 3 | Keep the previous value in a column | `dim_person.previous_nationality_sk` |
| Referential integrity | FKs guarantee that every fact key resolves | All Gold FKs are declared (including on the partitioned fact). Unknown members (`-1`) absorb late-arriving or invalid references instead of dropping facts |
| Normalisation | Remove redundancy so each fact is stored once (3NF) | Silver: entities and their relationships, codes conformed through `ref.*` |
| Denormalisation | Deliberate redundancy for read speed and simplicity | Gold dimensions carry descriptive attributes (post name, province); marts pre-aggregate |

The physical design (types, constraints, indexes, partitions, classification, retention, lineage for every table) is in [02-logical-physical-model.md](02-logical-physical-model.md) and the generated [03-table-dictionary.md](03-table-dictionary.md).
