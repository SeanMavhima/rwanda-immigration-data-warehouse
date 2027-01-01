"""Forecasting unit tests (no database)."""
import math
import random
from datetime import date

from analytics.forecasting import MAPE_INDICATIVE_MAX, forecast_series, reliability


def monthly(n: int, base=100.0, trend=1.0, season=20.0, noise=3.0, seed=1):
    rng = random.Random(seed)
    out, y, m = [], 2020, 1
    for i in range(n):
        out.append((date(y, m, 1), base + trend * i + season * math.sin(2 * math.pi * (m - 1) / 12) + rng.gauss(0, noise)))
        m += 1
        if m == 13:
            y, m = y + 1, 1
    return out


def test_holt_winters_on_seasonal_series_is_accurate():
    fc = forecast_series(monthly(48), horizon=6)
    assert fc.method.startswith("holt_winters")
    assert fc.holdout_mape is not None and fc.holdout_mape < 10
    assert len(fc.forecast) == 6


def test_intervals_contain_point_and_widen():
    fc = forecast_series(monthly(48), horizon=12)
    widths = [p["upper"] - p["lower"] for p in fc.forecast]
    assert all(p["lower"] <= p["value"] <= p["upper"] for p in fc.forecast)
    assert widths[-1] > widths[0]


def test_short_series_falls_back():
    fc = forecast_series(monthly(10), horizon=3)
    assert not fc.method.startswith("holt_winters")
    assert fc.holdout_mape is None


def test_forecast_periods_follow_history():
    hist = monthly(30)
    fc = forecast_series(hist, horizon=2)
    assert fc.forecast[0]["period"] == "2022-07-01"
    assert fc.forecast[1]["period"] == "2022-08-01"


def test_partial_last_month_dropped():
    hist = monthly(30)
    hist[-1] = (hist[-1][0], 5.0)       # incomplete current month
    fc = forecast_series(hist, horizon=1)
    assert len(fc.history) == 29


def test_no_negative_forecasts():
    hist = [(d, max(0.0, 5 - i * 0.5)) for i, (d, _) in enumerate(monthly(14))]
    assert all(p["value"] >= 0 and p["lower"] >= 0 for p in forecast_series(hist, horizon=6).forecast)


def test_notes_state_aggregate_only_use():
    assert "not for decisions about individuals" in forecast_series(monthly(30)).notes.lower()


def test_reliability_rule_boundaries():
    assert MAPE_INDICATIVE_MAX == 20.0
    assert reliability(0.0) == ("indicative", None)
    assert reliability(20.0) == ("indicative", None)          # "at most 20 %" is indicative
    status, warning = reliability(20.01)
    assert status == "low" and "20.0%" in warning and "20%" in warning
    status, warning = reliability(None)
    assert status == "unvalidated" and "too short" in warning


def test_forecast_carries_reliability():
    good = forecast_series(monthly(48, noise=1.0))
    assert good.holdout_mape is not None and good.holdout_mape <= 20
    assert good.reliability == "indicative" and good.reliability_warning is None
    noisy = forecast_series(monthly(48, base=5, trend=0, season=1, noise=4, seed=3))
    assert noisy.holdout_mape > 20 and noisy.reliability == "low" and noisy.reliability_warning
    short = forecast_series(monthly(14))                     # no holdout below 19 months
    assert short.holdout_mape is None and short.reliability == "unvalidated"
