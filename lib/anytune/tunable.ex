defmodule Anytune.Tunable do
  @moduledoc """
  Behaviour that consumers implement to define their tuning domain.

  ## Callbacks

    * `metric_definitions/0` - Returns the list of metrics Anytune monitors.
    * `parameter_space/0` - Returns the optimizer's search space dimensions.
    * `score/1` - Evaluates a configuration and returns a score (0.0-1.0, higher is better).

  ## Example

      defmodule MyApp.PostgresTunable do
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
            %Anytune.Dimension{name: "shared_buffers_mb", type: :float, low: 512, high: 4096},
            %Anytune.Dimension{name: "work_mem_mb", type: :integer, low: 4, high: 512}
          ]
        end

        @impl true
        def score(config) do
          # Evaluate config against your system and return 0.0-1.0
          run_benchmark(config)
        end
      end
  """

  @doc """
  Returns the list of metric definitions that Anytune should monitor.
  """
  @callback metric_definitions() :: [Anytune.MetricDef.t()]

  @doc """
  Returns the parameter space dimensions for the optimizer.
  """
  @callback parameter_space() :: [Anytune.Dimension.t()]

  @doc """
  Evaluates a configuration map and returns a score from 0.0 to 1.0.
  Higher is better. Called by the optimizer for each suggested configuration.
  """
  @callback score(config :: map()) :: float()
end
