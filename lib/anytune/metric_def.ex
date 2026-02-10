defmodule Anytune.MetricDef do
  @moduledoc """
  Defines a metric that Anytune monitors.

  ## Fields

    * `:name` - Metric identifier string (e.g. `"tps"`, `"latency_p99"`).
    * `:degradation_direction` - `:increase` if higher values are worse
      (e.g. latency), `:decrease` if lower values are worse (e.g. throughput).
    * `:cusum_threshold` - CUSUM detection threshold. Lower = more sensitive.
    * `:cusum_drift` - CUSUM drift parameter to suppress noise.

  ## Example

      %Anytune.MetricDef{
        name: "tps",
        degradation_direction: :decrease,
        cusum_threshold: 4.0,
        cusum_drift: 0.5
      }
  """

  @enforce_keys [:name, :degradation_direction, :cusum_threshold, :cusum_drift]
  defstruct [:name, :degradation_direction, :cusum_threshold, :cusum_drift]

  @type t :: %__MODULE__{
          name: String.t(),
          degradation_direction: :increase | :decrease,
          cusum_threshold: float(),
          cusum_drift: float()
        }
end
