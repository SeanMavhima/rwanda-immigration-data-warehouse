# Advanced Analytics: Scope, Model Card and Responsible-Use Controls

## 1. Three kinds of system: what RIDWIP is and is not

| Kind | Question answered | In RIDWIP | Example |
|---|---|---|---|
| **Descriptive** | What happened? | **Implemented**: all dashboards and marts | Visa applications per month; P90 processing time; movements by post |
| **Diagnostic** | Why did it happen? | Partly, through drill-down and comparisons | Processing time by service and channel |
| **Predictive** | What is likely to happen in aggregate? | **Implemented, one module**: aggregate demand forecast | Next 6 months of visa applications, with an interval |
| **Prescriptive / decision** | What should be done about *this case or person*? | **Not implemented, and out of scope by design (ADR-013)** | Approving or refusing a visa, risk-scoring a traveller, watchlists |

The platform only **informs planning**. No output is linked to an individual, no output feeds an operational system, and no output triggers an action automatically.

## 2. Model card: aggregate demand forecast (`analytics/forecasting.py`)

| Item | Content |
|---|---|
| Purpose | Staffing and capacity planning: expected monthly volumes of applications per service, border movements and revenue |
| Intended users | Management, planning units (role `dashboard:view`) |
| Out-of-scope uses | Any decision about an individual (visa, permit, nationality, asylum, enforcement); targeting by nationality |
| Input | One aggregate monthly series from `mart_strategic.monthly_indicator` (13 indicators). **No person-level data, no nationality features** |
| Method | ≥ 24 months: Holt-Winters additive trend + 12-month seasonality (statsmodels). 12–23 months: seasonal-naive. Fewer: naive. A trailing partial month (below half the mean) is dropped. Point forecasts are clipped at zero |
| Uncertainty | ~80 % prediction interval from the in-sample residual standard deviation (± 1.2816 σ·√h). It is approximate: it assumes stable, normal residuals. The lower bound is clipped at zero |
| Evaluation | Holdout of the last 6 months (when there are more than 18 months), fitted on the earlier months; reports MAPE (over non-zero actuals) and MAE. Returned with every forecast |
| Explainability | The model has three components (level, trend, seasonal profile), and the method name is returned. The seasonal-naive baseline is directly interpretable ("same month last year") |
| Tests | `tests/analytics/test_forecast.py`: on a synthetic trend+seasonal series MAPE < 10 %; intervals contain the point forecast; fallback methods; partial-month handling; non-negativity; notes present |
| Measured on prototype data | See §3. **Accuracy is poor on low-volume series**. The UI shows the holdout MAPE, and it warns whenever the MAPE is above 20 % or cannot be measured (§3) |
| Bias evaluation | §4 |
| Privacy review | Inputs are suppressed or aggregate marts and outputs are aggregate. No re-identification path. Legal review still required (DPIA §4) |
| Owner / review | Analytics lead (proposed); review every 6 months or after a policy change (e.g. a visa regime change) |

## 3. Measured performance (prototype, synthetic data)

Measured on the dev warehouse (`small` synthetic scale), rebuilt on 18 Dec 2026 with the README steps (`migrate --reset`, `generate --scale small`, full pipeline):

| Indicator | Months | Method | Holdout MAPE | Holdout MAE |
|---|---|---|---|---|
| APPLICATIONS_VISA | 46 | Holt-Winters | 77.1 % | 1.7 |
| APPLICATIONS_PASSPORT | 33 | Holt-Winters | 61.0 % | 1.1 |
| MOVEMENTS_IN | 47 | Holt-Winters | 30.1 % | 3.6 |
| REVENUE_USD | 46 | Holt-Winters | 88.6 % | 229 |
| APPLICATIONS_WORK_PERMIT | 17 | seasonal-naive |: (too short for a holdout: needs > 18 months) | - |

An earlier measurement on an older build of the dev warehouse gave the same figures for visa and passport, but MOVEMENTS_IN 33.3 %, REVENUE_USD 45.4 %, and WORK_PERMIT 50.0 % over 20 months. The generator is seeded and uses fixed dates. The difference therefore comes from pipeline changes between the two builds, possibly including the database timezone now being set to Africa/Kigali, which moves timestamp-based monthly totals. The exact cause was not isolated. The swing itself shows how unstable these low-volume series are: REVENUE_USD has only about 5 payments a month.

**Interpretation:** at this scale the monthly counts are tiny (single digits), so random noise dominates and percentage errors are large even though absolute errors are small. On the controlled synthetic series in the unit test (clear trend and seasonality, meaningful volume) MAPE is below 10 %. Neither result says anything about DGIE's real data. **Acceptance rule (proposed threshold, enforced):** a forecast is "indicative" only when its holdout MAPE is ≤ 20 %.

| Status | Condition | What the user sees |
|---|---|---|
| `indicative` | MAPE ≤ 20 % | Reliability "Indicative"; no warning |
| `low` | MAPE > 20 % | Reliability "Low reliability", an amber warning stating the MAPE and the threshold, and the legend entry "Forecast (low reliability)" |
| `unvalidated` | Too little history for a holdout (≤ 18 months) | Reliability "Not validated", an amber warning that accuracy is unknown, and the legend entry "Forecast (not validated)" |

The rule is applied **server-side** (`analytics/forecasting.py`: `MAPE_INDICATIVE_MAX`, `reliability()`). Every `/api/analytics/forecast` response carries `reliability`, `reliability_warning` and `mape_threshold`, so API and export consumers get the same verdict as the UI. Tests: `tests/analytics/test_forecast.py` (rule boundaries, including exactly 20 %) and `tests/api/test_analytics.py::test_forecast_reports_reliability_per_mape_rule` (every indicator). On the dev data, no indicator passes: 7 are `low` and 6 are `unvalidated`. That is the intended outcome for single-digit monthly counts. The 20 % threshold itself is a proposal for the governance council to confirm.

## 4. Bias and fairness evaluation

- **Individual-level bias:** not applicable, because the model sees no individuals and produces no individual scores.
- **Group-level risk:** forecasts *by nationality* could be misused to plan differential treatment. Mitigation: the forecast endpoint accepts only the 13 service, movement and revenue indicators (no nationality indicators), and nationality statistics are descriptive and suppressed.
- **Data bias:** source coverage gaps (posts uploading late, channels missing) bias the series downward. The late-arrival rule (DQ06) and the partial-month drop reduce this. Gaps are flagged by DQ rules.
- **Structural breaks:** policy changes such as a new visa regime invalidate history. Reviewers must log break dates, and the model is refitted on post-break data or replaced by a baseline.
- **Feedback loops:** none, since forecasts do not change operations automatically.

## 5. Future options (not implemented), with their guardrails

| Idea | Allowed form | Guardrail |
|---|---|---|
| Processing-time prediction | Aggregate per service and month (queue planning) | No per-applicant prediction shown to case officers (it could bias decisions) |
| Workload forecasting | Per post/service from aggregate series | As above |
| Anomaly detection for DQ | Statistical control limits on DQ scores and record counts per source/day | Flags go to stewards, not to enforcement |
| Revenue forecasting | Aggregate | Finance review |
| Seasonal movement analysis | STL decomposition per post | Aggregate only |
| Any ML on person-level data | **Not allowed** without a specific legal basis, DPIA update, bias audit and human-in-the-loop design | Explicitly excluded: nationality risk profiling, watchlists, automated adverse decisions |

No external AI service is used. Any future model must run in the approved in-country environment.
