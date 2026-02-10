"""Tests for Bayesian optimizer."""

import sys
import os
import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from optimizer import run_optimization


class TestRunOptimization:
    def test_no_dimensions_returns_error(self):
        result = run_optimization({"dimensions": []})
        assert result == {"error": "no dimensions provided"}

    def test_single_float_dimension(self):
        result = run_optimization({
            "dimensions": [
                {"name": "x", "type": "float", "low": 0.0, "high": 10.0}
            ],
            "n_iterations": 5,
            "n_initial_points": 5,
        })
        assert "suggestions" in result
        assert len(result["suggestions"]) > 0
        for s in result["suggestions"]:
            assert "config" in s
            assert "x" in s["config"]
            assert 0.0 <= s["config"]["x"] <= 10.0

    def test_integer_dimension(self):
        result = run_optimization({
            "dimensions": [
                {"name": "n", "type": "integer", "low": 1, "high": 100}
            ],
            "n_iterations": 3,
            "n_initial_points": 3,
        })
        assert "suggestions" in result
        for s in result["suggestions"]:
            assert isinstance(s["config"]["n"], int)
            assert 1 <= s["config"]["n"] <= 100

    def test_categorical_dimension(self):
        result = run_optimization({
            "dimensions": [
                {"name": "mode", "type": "categorical", "choices": ["a", "b", "c"]}
            ],
            "n_iterations": 3,
            "n_initial_points": 3,
        })
        assert "suggestions" in result
        for s in result["suggestions"]:
            assert s["config"]["mode"] in ["a", "b", "c"]

    def test_multiple_dimensions(self):
        result = run_optimization({
            "dimensions": [
                {"name": "x", "type": "float", "low": 0.0, "high": 1.0},
                {"name": "n", "type": "integer", "low": 1, "high": 10},
                {"name": "mode", "type": "categorical", "choices": ["fast", "slow"]},
            ],
            "n_iterations": 3,
            "n_initial_points": 3,
        })
        assert "suggestions" in result
        for s in result["suggestions"]:
            assert "x" in s["config"]
            assert "n" in s["config"]
            assert "mode" in s["config"]

    def test_log_uniform_prior(self):
        result = run_optimization({
            "dimensions": [
                {"name": "lr", "type": "float", "low": 0.001, "high": 1.0, "prior": "log-uniform"}
            ],
            "n_iterations": 3,
            "n_initial_points": 3,
        })
        assert "suggestions" in result
        for s in result["suggestions"]:
            assert 0.001 <= s["config"]["lr"] <= 1.0

    def test_prior_observations_are_used(self):
        result = run_optimization({
            "dimensions": [
                {"name": "x", "type": "float", "low": 0.0, "high": 10.0}
            ],
            "n_iterations": 3,
            "n_initial_points": 2,
            "prior_observations": [
                {"vector": [5.0], "score": 0.9},
                {"vector": [1.0], "score": 0.1},
            ],
        })
        assert "suggestions" in result
        assert len(result["suggestions"]) > 0

    def test_suggestions_have_vector_field(self):
        result = run_optimization({
            "dimensions": [
                {"name": "x", "type": "float", "low": 0.0, "high": 10.0}
            ],
            "n_iterations": 3,
            "n_initial_points": 3,
        })
        for s in result["suggestions"]:
            assert "vector" in s
            assert isinstance(s["vector"], list)

    def test_n_iterations_caps_at_5(self):
        result = run_optimization({
            "dimensions": [
                {"name": "x", "type": "float", "low": 0.0, "high": 10.0}
            ],
            "n_iterations": 100,
            "n_initial_points": 5,
        })
        # Code does min(n_iterations, 5) suggestions per batch
        assert len(result["suggestions"]) <= 5
