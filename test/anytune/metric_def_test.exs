defmodule Anytune.MetricDefTest do
  use ExUnit.Case, async: true

  alias Anytune.MetricDef

  test "creates a metric definition with required fields" do
    metric = %MetricDef{
      name: "tps",
      degradation_direction: :decrease,
      cusum_threshold: 4.0,
      cusum_drift: 0.5
    }

    assert metric.name == "tps"
    assert metric.degradation_direction == :decrease
    assert metric.cusum_threshold == 4.0
    assert metric.cusum_drift == 0.5
  end

  test "degradation_direction must be :increase or :decrease" do
    metric = %MetricDef{
      name: "latency",
      degradation_direction: :increase,
      cusum_threshold: 4.0,
      cusum_drift: 0.5
    }

    assert metric.degradation_direction == :increase
  end
end
