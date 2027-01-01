# Dashboards and KPIs

All dashboards read **aggregate marts** (`mart_*`) or the semantic layer through the API. No dashboard endpoint returns a person-level field (tested in `test_api_aggregates_contain_no_person_fields`). Values come from synthetic data; service-charter targets and FX rates are illustrative.

## 1. Indicator catalogue (requirement -> where it is shown)

| Indicator | Definition (semantic metric) | Source | Page |
|---|---|---|---|
| Total applications received | `applications_received` = sum(received) | `mart_ops.application_monthly` | Executive (KPI card, trend by service), Operations |
| Applications processed | `applications_decided` | same | Operations |
| Applications pending | `applications_pending` (no final decision at the last load) | same | Executive KPI, Operations |
| Approval / rejection rates | `approval_rate` = approved ÷ decided × 100; rejections in the sub-label | same | Executive KPI, Operations |
| Average processing time | `avg_processing_days` | same | Executive KPI |
| Processing time by service | P50 / P90 vs target per service | `mart_ops.processing_time_monthly` | Operations |
| Passport / visa / residence / work permit trends | APPLICATIONS_* and APPROVALS_* series | `mart_strategic.monthly_indicator` | Executive (national trends), Forecast |
| Entry and exit volumes | `movements` by direction | `mart_border.movement_daily` | Executive KPIs + chart |
| Movement trends by nationality | regional nationality groups monthly; top nationalities with suppression | `mart_border.movement_by_nationality` | Border |
| Movement by border post | totals per post (bar chart and schematic map) | `mart_border.movement_daily` | Border |
| Seasonal movement patterns | weekday × hour heatmap per post; monthly series | `mart_border.hourly_profile` | Border |
| Revenue trends | `revenue_usd`, `revenue_rwf` (net of reversals) | `mart_revenue.revenue_daily` | Executive |
| Service delivery performance | `pct_within_target` | `mart_ops.application_monthly` | Executive, Operations |
| Data quality scores | pass % per rule, per dimension, trend | `ops.dq_result` | Data quality |
| Pipeline health | run history, task durations, reconciliation, file receipts | `ops.etl_run`, `ops.etl_task_run`, `ops.reconciliation` | Pipelines |
| Warehouse performance | DB size, schema sizes, cache hit %, connections | `pg_stat_*` | System health |

## 2. Dashboard features

| Feature | Implementation |
|---|---|
| KPI cards | Executive dashboard: 8 cards. The change figure compares the last 12 months with the prior 12 months (`mart_strategic.kpi_summary`) |
| Time series | SVG line charts with a crosshair tooltip, a legend, point markers for short series, and a table toggle |
| Bar charts | Horizontal bars with hover detail and a table toggle |
| Geographic view | **Schematic** map of border posts on the *Border* page: approximate public coordinates, circle area ∝ movements, no boundaries drawn, labelled as not an official map |
| Drill-down | Clicking a post on the bar chart or the map sets the hourly profile to that post. Catalogue -> table -> columns. Pipeline run -> tasks and reconciliation |
| Filters | Date range on Border; dimension (`by`) and grain on the metric API; post selector |
| Comparison | Entries vs exits; P50/P90 vs target; nationality groups; last-12 vs prior-12-month change on the KPI cards |
| Exportable reports | CSV export of metrics (`/api/analytics/export`, needs `export:csv`, each export audited as `data.export`). Query-explorer CSV for analysts |
| Role-specific dashboards | Navigation and endpoints are filtered by permission (`frontend/components/shell.tsx`). Viewers get only the four business dashboards. Engineers see sources and pipelines. Auditors see only the audit trail and system health. Scoped users (e.g. `analyst_rubavu`) see only their posts, enforced by RLS in the database |

## 3. Protection of aggregates
- Small-cell suppression: cells with fewer than 10 movements (post × nationality × month) are hidden and counted as "suppressed cells".
- Nationalities are shown in regional groups by default. The top-nationalities table excludes suppressed cells and shows how many were suppressed.
- No case-level drill-through exists. Drill-down stops at aggregate grain (post, service, month, hour).
- The colour palette is validated for colour-vision deficiency. Status colours always come with a text label.

## 4. Not implemented
- Saved report subscriptions and scheduled PDF reports.
- A self-service BI tool (Superset is recommended in the stack document).
- Kinyarwanda and French labels (NFR-05; English only).
- An accurate geographic basemap, which would need approved boundary data. The schematic view deliberately avoids drawing borders.
