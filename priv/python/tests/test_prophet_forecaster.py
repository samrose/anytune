"""Tests for Prophet forecaster."""

import sys
import os
import pytest
from datetime import datetime, timedelta

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from prophet_forecaster import run_forecast


class TestRunForecast:
    def test_insufficient_data(self):
        result = run_forecast({
            "timestamps": ["2024-01-01T00:00:00", "2024-01-01T01:00:00"],
            "values": [100.0, 110.0],
        })
        assert result == {"error": "insufficient data (need at least 24 data points)"}

    def test_empty_data(self):
        result = run_forecast({"timestamps": [], "values": []})
        assert result == {"error": "insufficient data (need at least 24 data points)"}

    def test_mismatched_lengths(self):
        base = datetime(2024, 1, 1)
        timestamps = [(base + timedelta(hours=i)).isoformat() for i in range(30)]
        result = run_forecast({
            "timestamps": timestamps,
            "values": [100.0] * 10,  # wrong length
        })
        assert result == {"error": "timestamps and values must have same length"}

    def test_successful_forecast(self):
        base = datetime(2024, 1, 1)
        timestamps = [(base + timedelta(hours=i)).isoformat() for i in range(48)]
        values = [1000.0 + (i % 24) * 10 for i in range(48)]

        result = run_forecast({
            "timestamps": timestamps,
            "values": values,
            "periods": 6,
            "freq": "h",
        })

        if "error" in result and result["error"] == "prophet not installed":
            pytest.skip("prophet not installed")

        assert "forecast" in result
        assert len(result["forecast"]) == 6
        for row in result["forecast"]:
            assert "ds" in row
            assert "yhat" in row
            assert "yhat_lower" in row
            assert "yhat_upper" in row
            assert isinstance(row["yhat"], float)
            # Upper bound should be >= lower bound
            assert row["yhat_upper"] >= row["yhat_lower"]

    def test_default_periods(self):
        base = datetime(2024, 1, 1)
        timestamps = [(base + timedelta(hours=i)).isoformat() for i in range(48)]
        values = [1000.0] * 48

        result = run_forecast({
            "timestamps": timestamps,
            "values": values,
            "freq": "h",
        })

        if "error" in result and result["error"] == "prophet not installed":
            pytest.skip("prophet not installed")

        assert "forecast" in result
        assert len(result["forecast"]) == 24  # default periods

    def test_daily_frequency(self):
        base = datetime(2024, 1, 1)
        timestamps = [(base + timedelta(days=i)).isoformat() for i in range(60)]
        values = [1000.0 + (i % 7) * 50 for i in range(60)]

        result = run_forecast({
            "timestamps": timestamps,
            "values": values,
            "periods": 7,
            "freq": "D",
        })

        if "error" in result and result["error"] == "prophet not installed":
            pytest.skip("prophet not installed")

        assert "forecast" in result
        assert len(result["forecast"]) == 7
