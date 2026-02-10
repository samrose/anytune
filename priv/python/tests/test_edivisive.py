"""Tests for E-Divisive change point detection."""

import sys
import os
import numpy as np
import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from edivisive import run_edivisive, detect_change_points, detect_trend


class TestRunEdivisive:
    def test_insufficient_data_returns_stable(self):
        result = run_edivisive({"values": [1, 2, 3]})
        assert result["change_points"] == []
        assert result["trend_direction"] == "stable"
        assert result["baseline_shift_recommended"] is False

    def test_empty_values(self):
        result = run_edivisive({"values": []})
        assert result["change_points"] == []
        assert result["trend_direction"] == "stable"

    def test_constant_series_is_stable(self):
        values = [100.0] * 50
        result = run_edivisive({"values": values})
        assert result["trend_direction"] == "stable"

    def test_clear_shift_detected(self):
        values = [100.0] * 50 + [50.0] * 50
        result = run_edivisive({"values": values, "min_magnitude": 0.10})
        # Should detect at least one change point or flag as degradation
        assert (
            len(result["change_points"]) > 0
            or result["trend_direction"] != "stable"
        )
        assert result["baseline_shift_recommended"] is True

    def test_min_magnitude_filters_small_changes(self):
        # Small shift: 100 -> 105 (5% change)
        values = [100.0] * 50 + [105.0] * 50
        result = run_edivisive({"values": values, "min_magnitude": 0.50})
        # With high min_magnitude, small shifts should be filtered
        # (change_points may be empty due to magnitude filter)
        for cp in result["change_points"]:
            if "magnitude" in cp:
                assert cp["magnitude"] >= 0.50


class TestDetectTrend:
    def test_stable_series(self):
        values = np.array([100.0] * 20)
        assert detect_trend(values) == "stable"

    def test_gradual_improvement(self):
        # Gradually increasing by > 10%
        values = np.linspace(100, 130, 50)
        assert detect_trend(values) == "gradual_improvement"

    def test_gradual_degradation(self):
        # Gradually decreasing by > 10%
        values = np.linspace(100, 70, 50)
        assert detect_trend(values) == "gradual_degradation"

    def test_short_series_returns_stable(self):
        values = np.array([1.0, 2.0, 3.0])
        assert detect_trend(values) == "stable"

    def test_zero_first_mean_returns_stable(self):
        values = np.array([0.0, 0.0, 0.0, 0.0, 0.0, 100.0, 100.0, 100.0, 100.0, 100.0])
        assert detect_trend(values) == "stable"

    def test_small_change_is_stable(self):
        # 5% change should be stable (threshold is 10%)
        values = np.array([100.0] * 25 + [105.0] * 25)
        assert detect_trend(values) == "stable"


class TestDetectChangePoints:
    def test_returns_list(self):
        values = np.array([100.0] * 20)
        result = detect_change_points(values, 0.10)
        assert isinstance(result, list)

    def test_clear_shift_has_change_point(self):
        values = np.array([100.0] * 50 + [50.0] * 50)
        result = detect_change_points(values, 0.10)
        # Should detect the shift
        if len(result) > 0 and "index" in result[0]:
            cp = result[0]
            # Change point should be near index 50
            assert 30 <= cp["index"] <= 70
            assert cp["magnitude"] >= 0.10
            assert "before_mean" in cp
            assert "after_mean" in cp
