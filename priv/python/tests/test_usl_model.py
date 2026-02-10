"""Tests for USL model fitting, prediction, and deviation."""

import sys
import os
import numpy as np
import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from usl_model import usl_function, run_usl, fit, predict, deviation


class TestUslFunction:
    def test_single_concurrency_returns_1(self):
        # At N=1, USL always returns 1 regardless of params
        assert usl_function(1, 0.1, 0.01) == pytest.approx(1.0)

    def test_linear_scaling_when_no_contention(self):
        # alpha=0, beta=0 => perfect linear scaling
        assert usl_function(10, 0, 0) == pytest.approx(10.0)
        assert usl_function(100, 0, 0) == pytest.approx(100.0)

    def test_contention_reduces_throughput(self):
        # With alpha > 0, throughput should be less than linear
        result = usl_function(10, 0.1, 0)
        assert result < 10.0
        assert result > 0.0

    def test_coherency_causes_retrograde(self):
        # With significant beta, throughput eventually decreases
        low = usl_function(10, 0.1, 0.01)
        high = usl_function(100, 0.1, 0.01)
        # At high concurrency with beta, throughput should decline
        assert high < low

    def test_vectorized_input(self):
        n = np.array([1, 5, 10, 20])
        result = usl_function(n, 0.1, 0.01)
        assert len(result) == 4
        assert result[0] == pytest.approx(1.0)


class TestFit:
    def test_fit_with_valid_data(self):
        alpha, beta = 0.3, 0.02
        concurrency = list(range(1, 21))
        throughput = [
            1000.0 * n / (1 + alpha * (n - 1) + beta * n * (n - 1))
            for n in concurrency
        ]
        result = fit({"concurrency": concurrency, "throughput": throughput})

        assert "alpha" in result
        assert "beta" in result
        assert "r_squared" in result
        assert "max_throughput" in result
        assert result["samples_used"] == 20

    def test_fit_insufficient_data(self):
        result = fit({"concurrency": [1, 2, 3], "throughput": [100, 200, 250]})
        assert result == {"error": "insufficient data (need at least 5 points)"}

    def test_fit_mismatched_lengths(self):
        result = fit({"concurrency": [1, 2, 3, 4, 5], "throughput": [100, 200]})
        assert "error" in result
        assert "same length" in result["error"]

    def test_fit_zero_throughput(self):
        result = fit({
            "concurrency": [1, 2, 3, 4, 5],
            "throughput": [0, 0, 0, 0, 0],
        })
        assert "error" in result

    def test_fit_negative_throughput(self):
        result = fit({
            "concurrency": [1, 2, 3, 4, 5],
            "throughput": [-10, -20, -30, -40, -50],
        })
        assert "error" in result

    def test_fit_empty_data(self):
        result = fit({"concurrency": [], "throughput": []})
        assert "error" in result


class TestPredict:
    def test_predict_basic(self):
        result = predict({
            "alpha": 0.1,
            "beta": 0.01,
            "max_throughput": 1000.0,
            "predict_concurrency": 10,
        })
        assert "predicted_throughput" in result
        assert result["concurrency"] == 10
        assert result["predicted_throughput"] > 0

    def test_predict_at_concurrency_1(self):
        result = predict({
            "alpha": 0.1,
            "beta": 0.01,
            "max_throughput": 1000.0,
            "predict_concurrency": 1,
        })
        # At N=1, USL = 1, so predicted = max_throughput
        assert result["predicted_throughput"] == pytest.approx(1000.0)


class TestDeviation:
    def test_deviation_when_actual_matches_expected(self):
        result = deviation({
            "alpha": 0.1,
            "beta": 0.01,
            "max_throughput": 1000.0,
            "predict_concurrency": 1,
            "actual_throughput": 1000.0,
        })
        assert result["deviation"] == pytest.approx(0.0)
        assert result["actual"] == 1000.0

    def test_deviation_when_actual_below_expected(self):
        result = deviation({
            "alpha": 0.1,
            "beta": 0.01,
            "max_throughput": 1000.0,
            "predict_concurrency": 1,
            "actual_throughput": 500.0,
        })
        assert result["deviation"] < 0

    def test_deviation_when_actual_above_expected(self):
        result = deviation({
            "alpha": 0.1,
            "beta": 0.01,
            "max_throughput": 1000.0,
            "predict_concurrency": 1,
            "actual_throughput": 1500.0,
        })
        assert result["deviation"] > 0


class TestRunUsl:
    def test_unknown_action(self):
        result = run_usl({"action": "bogus"})
        assert result == {"error": "unknown USL action: bogus"}

    def test_default_action_is_fit(self):
        # With no action and insufficient data, should try fit and fail
        result = run_usl({"concurrency": [1], "throughput": [100]})
        assert "error" in result
