"""Demand forecasting for aggregate monthly indicators (DESCRIPTIVE -> PREDICTIVE, never decisional).

Model card (summary; full card in docs/analytics/advanced-analytics.md)
* Purpose: workforce and capacity planning from aggregate monthly volumes
  (applications per service, border movements, revenue).
* Inputs: ONE aggregate time series. No person-level data and no nationality-level
  features, so no individual profiling is possible.
* Method: Holt-Winters additive trend + 12-month seasonality when there are 24 or more
  observations, otherwise seasonal-naive / naive. Prediction interval from in-sample residuals.
* Evaluation: rolling-origin holdout of the last ``holdout`` months (MAPE, MAE).
* Reliability rule: a forecast is "indicative" only when its holdout MAPE is at most
  ``MAPE_INDICATIVE_MAX`` (20 %). Above that it is "low"; with too little history for a
  holdout it is "unvalidated". Every response carries the status and a warning text.
* Must NOT be used for any decision about an individual (visa, permit, nationality,
  asylum or enforcement).
"""
from __future__ import annotations

import math
import warnings
from dataclasses import dataclass
from datetime import date


MAPE_INDICATIVE_MAX = 20.0   # percent; model card §3 acceptance rule


@dataclass
class Forecast:
    method: str
    history: list[tuple[str, float]]
    forecast: list[dict]
    holdout_mape: float | None
    holdout_mae: float | None
    notes: str
    reliability: str = "unvalidated"          # indicative | low | unvalidated
    reliability_warning: str | None = None
    mape_threshold: float = MAPE_INDICATIVE_MAX


def reliability(mape: float | None, threshold: float = MAPE_INDICATIVE_MAX) -> tuple[str, str | None]:
    """Applies the acceptance rule. Returns (status, warning text or None)."""
    if mape is None:
        return "unvalidated", ("Not validated: the series is too short for a holdout test, so its accuracy "
                               "is unknown. Do not rely on it for planning.")
    if mape <= threshold:
        return "indicative", None
    return "low", (f"Low reliability: the holdout error (MAPE {mape:.1f}%) is above the {threshold:.0f}% "
                   "threshold. Treat the forecast as a rough guide only, not a planning figure.")


def _add_months(d: date, n: int) -> date:
    y, m = divmod(d.month - 1 + n, 12)
    return date(d.year + y, m + 1, 1)


def _fit_predict(values: list[float], horizon: int) -> tuple[list[float], list[float], str]:
    """Returns (fitted_in_sample, forecast, method)."""
    n = len(values)
    if n >= 24:
        try:
            from statsmodels.tsa.holtwinters import ExponentialSmoothing
            with warnings.catch_warnings():
                warnings.simplefilter("ignore")
                model = ExponentialSmoothing(values, trend="add", seasonal="add", seasonal_periods=12,
                                             initialization_method="estimated").fit(optimized=True)
            return list(model.fittedvalues), list(model.forecast(horizon)), "holt_winters_additive"
        except Exception:  # noqa: BLE001 - fall back to a transparent baseline
            pass
    if n >= 12:
        fitted = values[:12] + [values[i - 12] for i in range(12, n)]
        fc = [values[n - 12 + (h % 12)] for h in range(horizon)]
        return fitted, fc, "seasonal_naive"
    last = values[-1] if values else 0.0
    return [values[0]] + values[:-1] if values else [], [last] * horizon, "naive"


def forecast_series(series: list[tuple[date, float]], horizon: int = 6, holdout: int = 6) -> Forecast:
    series = sorted(series)
    # Drop a trailing partial month if it is less than half the average (incomplete data).
    if len(series) > 3:
        avg = sum(v for _, v in series[:-1]) / (len(series) - 1)
        if series[-1][1] < 0.5 * avg:
            series = series[:-1]
    values = [float(v) for _, v in series]

    mape = mae = None
    if len(values) > holdout + 12:
        train, test = values[:-holdout], values[-holdout:]
        _, pred, _ = _fit_predict(train, holdout)
        errs = [abs(a - p) for a, p in zip(test, pred)]
        mae = round(sum(errs) / len(errs), 2)
        nonzero = [(a, p) for a, p in zip(test, pred) if a]
        mape = round(100 * sum(abs(a - p) / abs(a) for a, p in nonzero) / len(nonzero), 2) if nonzero else None

    fitted, fc, method = _fit_predict(values, horizon)
    resid = [a - f for a, f in zip(values, fitted)]
    sd = math.sqrt(sum(r * r for r in resid) / max(1, len(resid) - 1)) if resid else 0.0
    z = 1.2816  # 80% interval
    last = series[-1][0] if series else date.today().replace(day=1)
    out = []
    for h, v in enumerate(fc, start=1):
        width = z * sd * math.sqrt(h)
        out.append({"period": _add_months(last, h).isoformat(), "value": round(max(0.0, v), 2),
                    "lower": round(max(0.0, v - width), 2), "upper": round(v + width, 2)})
    status, warning = reliability(mape)
    return Forecast(method, [(d.isoformat(), v) for d, v in series], out, mape, mae,
                    "Aggregate planning forecast only. Not for decisions about individuals.",
                    reliability=status, reliability_warning=warning)
