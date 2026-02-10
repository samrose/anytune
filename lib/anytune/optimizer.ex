defmodule Anytune.Optimizer do
  @moduledoc """
  Drives Bayesian optimization via the Python worker pool.

  Translates the Tunable's `parameter_space/0` into scikit-optimize
  dimensions, sends them to a Python worker, and scores the returned
  suggestions using the Tunable's `score/1` callback.
  """

  require Logger

  alias Anytune.Python.Pool

  @doc """
  Runs an optimization cycle and returns the best configuration found.

  ## Options

    * `:n_iterations` - Number of suggestions to generate. Default `50`.
    * `:prior_observations` - List of `%{"vector" => [...], "score" => float}`
      maps from previous runs. Default `[]`.

  Returns `{:ok, config_map}` or `{:error, reason}`.
  """
  def optimize(pool, tunable_module, opts \\ []) do
    n_iterations = Keyword.get(opts, :n_iterations, 50)
    prior_observations = Keyword.get(opts, :prior_observations, [])

    dimensions =
      tunable_module.parameter_space()
      |> Enum.map(fn dim ->
        base = %{"name" => dim.name, "type" => to_string(dim.type)}

        base =
          if dim.low, do: Map.put(base, "low", dim.low), else: base

        base =
          if dim.high, do: Map.put(base, "high", dim.high), else: base

        base =
          if dim.prior, do: Map.put(base, "prior", to_string(dim.prior)), else: base

        base =
          if dim.choices, do: Map.put(base, "choices", dim.choices), else: base

        base
      end)

    payload = %{
      "dimensions" => dimensions,
      "n_iterations" => n_iterations,
      "n_initial_points" => min(10, n_iterations),
      "prior_observations" => prior_observations
    }

    case Pool.call(pool, "optimize", payload, 60_000) do
      {:ok, %{"suggestions" => suggestions}} when is_list(suggestions) ->
        scored =
          suggestions
          |> Enum.map(fn %{"config" => config} = s ->
            score = tunable_module.score(config)
            Map.put(s, "score", score)
          end)
          |> Enum.sort_by(& &1["score"], :desc)

        case scored do
          [best | _] -> {:ok, best["config"]}
          [] -> {:error, :no_suggestions}
        end

      {:ok, %{"error" => error}} ->
        {:error, error}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
