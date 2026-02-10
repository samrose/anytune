defmodule Anytune do
  @moduledoc """
  Generic adaptive tuning library.

  Provides detection, forecasting, and optimization with
  user-extensible Datalog decision rules via Datalox.

  ## Quick Start

      # Start Anytune with your Tunable implementation
      {:ok, _pid} = Anytune.start_link(
        name: :my_tuner,
        tunable: MyApp.PostgresTunable,
        python_pool: [size: 2]
      )

      # Push metrics on each sample
      Anytune.ingest(:my_tuner, %{"tps" => 1200, "latency_p99" => 12.5})

      # Query the decision engine
      Anytune.query(:my_tuner, {:should_optimize, [:_]})

      # Run optimization
      {:ok, config} = Anytune.optimize(:my_tuner)

  ## Architecture

  Anytune uses a split runtime:

  - **Pure Elixir** for fast, per-sample detection (CUSUM, seasonal baseline)
  - **Python via erlexec** for heavy ML (Prophet forecasting, E-Divisive
    change points via Apache Otava, Random Forest/Bayesian optimization,
    USL modeling)
  - **Datalox** for user-extensible Datalog decision rules

  The fast detection path never leaves the BEAM. Python workers are
  long-lived processes managed by erlexec, communicating via JSON over
  stdin/stdout.
  """

  @doc """
  Starts an Anytune supervision tree.

  ## Options

    * `:name` - Required. Atom used to identify this tuner instance.
    * `:tunable` - Required. Module implementing `Anytune.Tunable`.
    * `:rules` - List of paths to additional `.dl` rule files. Default `[]`.
    * `:python_pool` - Keyword list of pool options. Default `[size: 2]`.

  ## Examples

      {:ok, _pid} = Anytune.start_link(
        name: :my_tuner,
        tunable: MyApp.Tunable,
        rules: ["priv/rules/custom.dl"],
        python_pool: [size: 2]
      )
  """
  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    tunable = Keyword.fetch!(opts, :tunable)

    :persistent_term.put({__MODULE__, name}, %{
      tunable: tunable,
      store: :"#{name}_store",
      detection: :"#{name}_detection",
      pool: :"#{name}_pool"
    })

    Anytune.Supervisor.start_link(opts)
  end

  @doc false
  def child_spec(opts) do
    name = Keyword.fetch!(opts, :name)

    %{
      id: {__MODULE__, name},
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor
    }
  end

  @doc """
  Pushes a metrics sample into the detection pipeline.

  Runs CUSUM and seasonal baseline checks, then asserts results
  as Datalox facts. This is the primary ingestion point.

  ## Examples

      Anytune.ingest(:my_tuner, %{"tps" => 1200.0, "latency_p99" => 12.5})
  """
  def ingest(name, metrics) when is_map(metrics) do
    config = :persistent_term.get({__MODULE__, name})
    Anytune.Detection.Server.ingest(config.detection, metrics)
  end

  @doc """
  Queries the Datalox fact store for facts matching a pattern.

  Use `:_` as a wildcard in the pattern values.

  ## Examples

      Anytune.query(:my_tuner, {:cusum_degradation, [:_, :_]})
      #=> [{:cusum_degradation, ["tps", 4.2]}]

      Anytune.query(:my_tuner, {:should_optimize, [:_]})
      #=> [{:should_optimize, ["knobs"]}]
  """
  def query(name, pattern) do
    config = :persistent_term.get({__MODULE__, name})
    Anytune.FactStore.query(config.store, pattern)
  end

  @doc """
  Runs Bayesian optimization using the Tunable's parameter space and score function.

  Sends the parameter space to a Python worker running scikit-optimize
  with a Random Forest surrogate and Expected Improvement acquisition.
  The Tunable's `score/1` callback evaluates each suggestion.

  ## Options

    * `:n_iterations` - Number of optimization iterations. Default `50`.
    * `:prior_observations` - List of `%{"vector" => [...], "score" => float}` maps
      from previous optimization runs. Default `[]`.

  ## Examples

      {:ok, config} = Anytune.optimize(:my_tuner, n_iterations: 20)
      # config => %{"shared_buffers_mb" => 2048.0, "work_mem_mb" => 64}
  """
  def optimize(name, opts \\ []) do
    config = :persistent_term.get({__MODULE__, name})
    Anytune.Optimizer.optimize(config.pool, config.tunable, opts)
  end

  @doc """
  Runs Prophet time-series forecasting on historical data.

  The consumer provides historical timestamps and values. Anytune runs
  Prophet in a Python worker and returns forecast data.

  ## Options

    * `:timestamps` - Required. List of ISO 8601 timestamp strings.
    * `:values` - Required. List of numeric values (same length as timestamps).
    * `:periods` - Number of future periods to forecast. Default `24`.
    * `:freq` - Frequency string (`"H"` for hourly, `"D"` for daily). Default `"H"`.

  ## Examples

      {:ok, result} = Anytune.forecast(:my_tuner, "tps",
        timestamps: timestamps,
        values: values,
        periods: 24,
        freq: "H"
      )
      # result["forecast"] => [%{"ds" => "...", "yhat" => 1250.0, ...}, ...]
  """
  def forecast(name, metric, opts \\ []) do
    config = :persistent_term.get({__MODULE__, name})
    timestamps = Keyword.fetch!(opts, :timestamps)
    values = Keyword.fetch!(opts, :values)
    periods = Keyword.get(opts, :periods, 24)
    freq = Keyword.get(opts, :freq, "H")

    payload = %{
      "timestamps" => timestamps,
      "values" => values,
      "periods" => periods,
      "freq" => freq,
      "metric" => metric
    }

    Anytune.Python.Pool.call(config.pool, "forecast", payload, 60_000)
  end

  @doc """
  Runs E-Divisive change point detection via Apache Otava.

  Detects structural breaks in a time series that may indicate
  gradual drift missed by fast detectors like CUSUM.

  ## Options

    * `:min_magnitude` - Minimum magnitude for significant change points.
      Default `0.10` (10%).

  ## Examples

      {:ok, result} = Anytune.edivisive(:my_tuner, "tps", values)
      # result["change_points"] => [%{"index" => 50, "magnitude" => 0.35, ...}]
      # result["trend_direction"] => "gradual_degradation"
  """
  def edivisive(name, metric, values, opts \\ []) do
    config = :persistent_term.get({__MODULE__, name})
    min_magnitude = Keyword.get(opts, :min_magnitude, 0.10)

    payload = %{
      "values" => values,
      "min_magnitude" => min_magnitude,
      "metric" => metric
    }

    Anytune.Python.Pool.call(config.pool, "edivisive", payload, 60_000)
  end

  @doc """
  Runs USL (Universal Scalability Law) model operations.

  Fits or queries a USL throughput model: `T(N) = N / (1 + α(N-1) + β·N·(N-1))`.

  ## Actions

    * `:fit` - Fit USL parameters from `(concurrency, throughput)` observations.
      Requires `"concurrency"` and `"throughput"` lists in params.
    * `:predict` - Predict throughput for a concurrency level.
      Requires `"alpha"`, `"beta"`, `"max_throughput"`, `"predict_concurrency"`.
    * `:deviation` - Calculate deviation of actual from expected throughput.
      Requires `"alpha"`, `"beta"`, `"max_throughput"`, `"predict_concurrency"`,
      `"actual_throughput"`.

  ## Examples

      {:ok, result} = Anytune.usl(:my_tuner, :fit, %{
        "concurrency" => [1, 5, 10, 20, 50],
        "throughput" => [1000, 4500, 7000, 8000, 5000]
      })
      # result => %{"alpha" => 0.05, "beta" => 0.003, "r_squared" => 0.98, ...}
  """
  def usl(name, action, params \\ %{}) do
    config = :persistent_term.get({__MODULE__, name})
    payload = Map.put(params, "action", to_string(action))
    Anytune.Python.Pool.call(config.pool, "usl", payload, 60_000)
  end

  @doc """
  Loads additional Datalog rules from a `.dl` file at runtime.

  Rules are additive — they extend the shipped defaults and any
  rules loaded at startup.

  ## Examples

      Anytune.load_rules(:my_tuner, "priv/rules/custom.dl")
  """
  def load_rules(name, path) do
    config = :persistent_term.get({__MODULE__, name})
    Anytune.FactStore.load_rules_file(config.store, path)
  end
end
