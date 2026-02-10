# Anytune

Generic adaptive tuning library for Elixir.

Combines fast, per-sample detection in pure Elixir with heavy ML workloads in Python (via erlexec). User-extensible Datalog decision rules via [Datalox](https://github.com/samrose/datalox).

## Architecture

- **Pure Elixir** — CUSUM change detection and seasonal baseline checking run on the BEAM with no external calls
- **Python via erlexec** — Long-lived Python workers handle Prophet forecasting, E-Divisive change points (Apache Otava), USL modeling, and Bayesian optimization (scikit-optimize)
- **Datalox** — Datalog engine stores detection results as facts and applies rules to derive recommendations

## Installation

Add to your `mix.exs`:

```elixir
def deps do
  [
    {:anytune, github: "samrose/anytune"}
  ]
end
```

### Python dependencies

Anytune requires Python 3.10+ with ML libraries. Install via pip in a virtualenv:

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r priv/python/requirements.txt
```

Or use the included Nix flake:

```bash
nix develop
```

## Usage

### 1. Define your Tunable

```elixir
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
      %Anytune.Dimension{name: "shared_buffers_mb", type: :integer, low: 512, high: 4096, prior: :log_uniform},
      %Anytune.Dimension{name: "work_mem_mb", type: :integer, low: 4, high: 512}
    ]
  end

  @impl true
  def score(config) do
    # Evaluate config against your system and return 0.0-1.0
    run_benchmark(config)
  end
end
```

### 2. Start Anytune

```elixir
{:ok, _pid} = Anytune.start_link(
  name: :my_tuner,
  tunable: MyApp.PostgresTunable,
  python_pool: [size: 2]
)
```

### 3. Push metrics

```elixir
Anytune.ingest(:my_tuner, %{"tps" => 1200.0, "latency_p99" => 12.5})
```

### 4. Query the decision engine

```elixir
# Check if degradation has been detected
Anytune.query(:my_tuner, {:cusum_degradation, [:_, :_]})

# Check if Datalog rules recommend optimization
Anytune.query(:my_tuner, {:should_optimize, [:_]})
```

### 5. Run optimization

```elixir
{:ok, config} = Anytune.optimize(:my_tuner, n_iterations: 50)
# config => %{"shared_buffers_mb" => 2048, "work_mem_mb" => 64}
```

### 6. Additional capabilities

```elixir
# E-Divisive change point detection via Apache Otava
{:ok, result} = Anytune.edivisive(:my_tuner, "tps", values)

# USL modeling
{:ok, result} = Anytune.usl(:my_tuner, :fit, %{
  "concurrency" => [1, 5, 10, 20, 50],
  "throughput" => [1000, 4500, 7000, 8000, 5000]
})

# Prophet forecasting
{:ok, result} = Anytune.forecast(:my_tuner, "tps",
  timestamps: timestamps,
  values: values,
  periods: 24,
  freq: "H"
)

# Load custom Datalog rules at runtime
Anytune.load_rules(:my_tuner, "priv/rules/custom.dl")
```

## Custom Datalog Rules

Anytune ships with default detection rules in `priv/rules/detection.dl`. You can add your own:

```prolog
% custom.dl
should_alert(Metric) :- metric_degraded(Metric), not seasonal_expected(Metric, true).
should_scale_up(pool) :- metric_value("tps", V), V > 5000.
```

Load at startup via the `:rules` option or at runtime via `Anytune.load_rules/2`.

## Development

```bash
nix develop
mix deps.get
mix test
```

## License

MIT
