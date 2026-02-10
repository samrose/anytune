defmodule Anytune.TestTunable do
  @behaviour Anytune.Tunable

  @impl true
  def metric_definitions do
    [
      %Anytune.MetricDef{
        name: "tps",
        degradation_direction: :decrease,
        cusum_threshold: 4.0,
        cusum_drift: 0.5
      }
    ]
  end

  @impl true
  def parameter_space do
    [
      %Anytune.Dimension{name: "knob_a", type: :float, low: 0.0, high: 100.0}
    ]
  end

  @impl true
  def score(config) do
    value = Map.get(config, "knob_a", 50.0)
    1.0 - abs(value - 50.0) / 50.0
  end
end
