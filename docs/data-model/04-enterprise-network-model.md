# Enterprise extension: the DGIE service network

> Migrations: [V3__service_network_reference.sql](../../database/migrations/V3__service_network_reference.sql) (reference data, generated from [common/network.py](../../common/network.py) by `database/tools/generate_network_reference.py`) and [V4__enterprise_warehouse_expansion.sql](../../database/migrations/V4__enterprise_warehouse_expansion.sql) (sources, Silver, Gold, marts, semantic, governance, security).
> Transformations: `transformation/sql/silver/040_network_sources.sql`, `gold/030_network_facts.sql`, `gold/040_snapshots.sql`.
> Research basis and assumptions: [../research/02-service-network-research.md](../research/02-service-network-research.md).

The first release modelled 6 offices and 11 posts as flat codes. This extension models DGIE as an **enterprise**. It is a hierarchy of 112 service points in Rwanda, at its borders and in 50 missions abroad. Every business process is measured against conformed dimensions, using the full set of Kimball fact types, so that questions can be drilled down and across.

## 1. Organisation hierarchy (ragged, effective-dated)

```
HQ  DGIE Headquarters
├── NET-DOM  Domestic service network
│   ├── PRV-KGL Kigali City ── PO-KGL, SD-RDB, DO-KG-GAS, DO-KG-KIC, DO-KG-NYR
│   ├── PRV-NTH / PRV-STH / PRV-EST / PRV-WST ── regional office + one office per district (30 in all)
├── NET-BRD  Border management network
│   ├── BR-AIR  KGL, KME, BIA (planned)       ├── BR-LAKE  NKR, RGD
│   ├── BR-UGA  GTN, KGT, CYK, BHT, BZB, RWP   ├── BR-COD  RBG, RBP, PLD, KBH, RZ1, RZ2, BGR
│   ├── BR-BDI  NMB, AKH, AKB, BWY, NSH, RHW   └── BR-TZA  RSM
└── NET-OVS  Overseas (diaspora) network
    ├── CONT-AFR (20)  ├── CONT-EUR (13 + Brussels, closed 2025)  ├── CONT-AME (4)  └── CONT-ASI (13, incl. Gulf)
```

* `ref.org_unit` is the self-referencing source. It holds org type, coordinates, IANA time zone, local currency, mission type and opening / closing dates.
* `gold.dim_organisation` flattens it into fixed level columns: `level_num`, `network_code/name`, `region_code/name`, `region_type`. It also keeps `hierarchy_path` and `ancestor_codes text[]` (GIN-indexed) for scope checks.
* `gold.bridge_org_hierarchy` is the **closure table**: one row per (ancestor, descendant) pair with `distance` and `is_leaf`. It answers "everything under X" with a single equi-join, at any depth.
* `ref.mission_accreditation` and `gold.bridge_mission_country` link a mission to the countries it serves (M:N, effective-dated, with `is_resident` and `basis`: PUBLISHED / RESIDENT / RULE). Brussels is end-dated, not deleted, so its history still reports correctly.
* `ref.border_post` stays SCD2. Rusizi II has two versions: before and after it became a one-stop post on 2025-06-05.

## 2. Fact tables by Kimball type

| Type | Fact | Grain | Load |
|---|---|---|---|
| Transaction | `fact_border_movement`, `fact_revenue`, `fact_flight_movement`, **`fact_office_visit`** | one event | incremental upsert. `fact_office_visit` is range-partitioned by month |
| Accumulating snapshot | `fact_application`, **`fact_consular_service`**, **`fact_document_dispatch`** | one case, with milestones updated in place | incremental upsert |
| Periodic snapshot (semi-additive) | **`fact_application_backlog_monthly`**, **`fact_permit_stock_monthly`** | office × service × month end; permit category × nationality × month end | full rebuild per run (derived, idempotent) |
| Factless coverage | **`fact_service_coverage`** | office × service × validity period | full rebuild |
| Bridge | `bridge_person_nationality`, **`bridge_org_hierarchy`**, **`bridge_mission_country`** | M:N and closure | rebuild |
| Aggregate (cube) | **`mart_network.mv_network_cube`** | month × hierarchy level × service | materialised view |

New facts are in **bold**. The registry is `gov.fact_registry`. The **bus matrix** is `gov.v_bus_matrix`, derived from the foreign keys themselves, so it cannot drift from the schema. It is shown on the *Warehouse overview* page.

### 2.1 The consular process (missions abroad)
The diaspora applies on Irembo (`passport_sys`). The booklet is then followed through these steps:
1. Biometrics are captured at the mission (`consular_sys.mission_request`, `PASSPORT_BIOMETRICS`).
2. The booklet is personalised in Kigali.
3. It travels in the weekly **diplomatic bag** (`consular_sys.document_dispatch`: printed → dispatched → received → collected).
4. It is handed over at the mission (`PASSPORT_COLLECTION`).

ETDs (fees in about 40 local currencies) and diaspora NID enrolment are separate request types. The consular source stores **naive mission-local time**. Silver converts it with the mission's IANA zone from `ref.org_unit`. Gold date keys are office-local dates, and fees are converted to USD at the month's `ref.fx_rate`. The national ID is excluded by the ingestion contract, so it never reaches Bronze.

### 2.2 Periodic snapshots and semi-additivity
`fact_application_backlog_monthly` stores the work in progress at each Kigali month end:
- received and decided in the month;
- open applications;
- open beyond the charter target;
- the age sum and maximum.

It is built without a months × applications cross join: each application expands only to the months it was open. DQ22 checks that the latest month-end snapshot equals the open applications in the accumulating snapshot. Snapshots end at the **data horizon**, the month of the latest submission.

Stocks add up across offices and services, **but not across time**. The `semantic.metric.additivity` column (`ADDITIVE` / `SEMI_ADDITIVE` / `NON_ADDITIVE`) is enforced by the metric query builder:
- A semi-additive metric at quarter or year grain returns the **last month-end position**, never the sum of the months.
- At day or week grain it is rejected.

### 2.3 Calendar
`dim_date` gains these columns:
- public holidays (`ref.public_holiday`, including Easter- and Eid-dependent dates);
- Umuganda (the last Saturday of the month);
- `is_working_day`, fiscal quarter (July–June), ISO week and month end.

Queue data occurs only on working days. This is checked by a test.

## 3. The network cube and drill-across

`mart_network.mv_network_base` stacks five business processes on the conformed keys month, organisation and service:
- applications;
- office visits;
- consular requests;
- diplomatic-bag dispatch;
- border movements.

Border movements use the service `'-'`. `mv_network_cube` aggregates the stack with **GROUPING SETS** at 4 levels (NATIONAL, NETWORK, REGION, OFFICE), each with and without service, giving 8 grouping sets. Rolled-up columns carry `'*'`, and `org_level` / `grouping_id` identify the level.

Ratios such as average wait, approval rate and pouch transit are stored as sums and counts. They are recomputed at the requested level (`/api/network/cube`), never averaged across children.

Integrity is tested: every level adds up to the same national total, the national total equals the base facts, and the service slices add up to the all-services row (`tests/network/`).

## 4. Hierarchy-aware row-level security

`ridwip.org_scope` may name **any node**: `RBG`, `PRV-WST`, `CONT-EUR`, `NET-OVS` or `ALL`.
- `gold.org_scope_allows(code)` is true when one of the scope codes is in the unit's `ancestor_codes`.
- `gold.allowed_org_codes()` (SECURITY DEFINER, evaluated once per query as an InitPlan) expands the scope to the list of codes.
- Scoped views and RLS policies use `org_code = ANY ((SELECT gold.allowed_org_codes())::text[])`.

The scoped cube view never returns a NATIONAL row, or a NETWORK / REGION row above the user's node, because those totals include offices outside their scope.

Demo users: `analyst_west` (PRV-WST), `consul_europe` (CONT-EUR) and `director_overseas` (NET-OVS).

## 5. Governance additions
- Sources SRC-08 (consular case management) and SRC-09 (queue management). They have allow-list contracts, lineage edges and glossary terms.
- DQ15–DQ22:
  - consular mission known;
  - fee converted;
  - ticket sequence;
  - office known;
  - dispatch milestones in order;
  - dispatch linked to an application;
  - visits within opening hours;
  - backlog reconciles.
- DQ23 (V5): every country is served by a mission today.
- Reconciliation: source = bronze = silver + quarantine = gold, for all 11 entities.

## 6. World presence (V5)

- **`ref.reference_source`** is the provenance register (OFFICIAL or SECONDARY evidence). Overseas `ref.org_unit` rows and `ref.mission_accreditation` rows cite it through `source_code`, which flows into `gold.dim_organisation` (`source_code`, `evidence`) and `gold.bridge_mission_country`.
- **`HONORARY_CONSULATE`** is a new org type at level 4 under each continent. It has a `supervising_org` mission. These are reference data with no facts: no queue, consular or dispatch rows, and no service capability.
- **Effective dating:** `opened_on` and `closed_on` on org units, and `effective_from` / `effective_to` on jurisdiction, make the overseas network replayable as at any date. `GET /api/network/world-map?on=YYYY-MM-DD` returns the missions open that day and the mission serving each country. The Command Centre, Pitch slide 3 and the Service network page draw it on a real map, using Natural Earth geometry joined on `iso_numeric`.
- **`ref.mission_plan`** holds announced missions, exposed as `mart_network.mission_plan`. Sources are exposed as `mart_network.reference_source`.
- **`dim_organisation.is_active`** now also requires `opened_on <= current_date`.
