# Anytune Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build Anytune, a generic adaptive tuning Elixir library that provides CUSUM detection, seasonal baselines, Prophet forecasting, E-Divisive change point detection, and Random Forest/Bayesian optimization — with Datalox-based user-extensible decision rules.

**Architecture:** Elixir supervision tree with pure-Elixir fast detectors (CUSUM, seasonal baseline), a Datalox-backed fact/rule store, and erlexec-managed Python worker pools for heavy ML (Prophet, E-Divisive, Bayesian optimization). Push-based metric ingestion, flat Datalog facts for detection signals, Tunable behaviour for domain abstraction.

**Tech Stack:** Elixir 1.18 / OTP 27, Datalox (Datalog engine), erlexec (OS process management), Jason (JSON), Telemetry. Python 3.12 with numpy, scikit-optimize, prophet.

---

### Task 1: Mix Project Scaffolding

**Files:**
- Create: `mix.exs`
- Create: `lib/anytune.ex`
- Create: `lib/anytune/application.ex`
- Create: `config/config.exs`
- Create: `test/test_helper.exs`

**Step 1: Create mix.exs**

```elixir
defmodule Anytune.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :anytune,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      name: "Anytune",
      description: "Generic adaptive tuning library"
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Anytune.Application, []}
    ]
  end

  defp deps do
    [
      {:datalox, github: "samrose/datalox"},
      {:erlexec, "~> 2.0"},
      {:jason, "~> 1.4"},
      {:telemetry, "~> 1.2"}
    ]
  end
end
```

**Step 2: Create minimal lib/anytune.ex**

```elixir
defmodule Anytune do
  @moduledoc """
  Generic adaptive tuning library.
  """
end
```

**Step 3: Create lib/anytune/application.ex**

```elixir
defmodule Anytune.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = []
    opts = [strategy: :one_for_one, name: Anytune.AppSupervisor]
    Supervisor.start_link(children, opts)
  end
end
```

**Step 4: Create config/config.exs**

```elixir
import Config
```

**Step 5: Create test/test_helper.exs**

```elixir
ExUnit.start()
```

**Step 6: Fetch deps and verify compilation**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix local.hex --force --if-missing && mix local.rebar --force --if-missing && mix deps.get && mix compile"`
Expected: Compilation succeeds with 0 warnings

**Step 7: Run tests to verify scaffold**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test"`
Expected: 0 tests, 0 failures

---

### Task 2: Structs — MetricDef and Dimension

**Files:**
- Create: `lib/anytune/metric_def.ex`
- Create: `lib/anytune/dimension.ex`
- Create: `test/anytune/metric_def_test.exs`
- Create: `test/anytune/dimension_test.exs`

**Step 1: Write MetricDef test**

```elixir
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
```

**Step 2: Run test to verify it fails**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/metric_def_test.exs"`
Expected: FAIL — MetricDef not defined

**Step 3: Implement MetricDef**

```elixir
defmodule Anytune.MetricDef do
  @moduledoc """
  Defines a metric that Anytune monitors.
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
```

**Step 4: Run test to verify it passes**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/metric_def_test.exs"`
Expected: 2 tests, 0 failures

**Step 5: Write Dimension test**

```elixir
defmodule Anytune.DimensionTest do
  use ExUnit.Case, async: true

  alias Anytune.Dimension

  test "creates a float dimension" do
    dim = %Dimension{name: "shared_buffers_mb", type: :float, low: 512.0, high: 4096.0}
    assert dim.name == "shared_buffers_mb"
    assert dim.type == :float
  end

  test "creates an integer dimension with log-uniform prior" do
    dim = %Dimension{name: "work_mem_mb", type: :integer, low: 4, high: 512, prior: :log_uniform}
    assert dim.prior == :log_uniform
  end

  test "creates a categorical dimension" do
    dim = %Dimension{name: "enable_idx", type: :categorical, choices: [0, 1]}
    assert dim.choices == [0, 1]
  end
end
```

**Step 6: Implement Dimension**

```elixir
defmodule Anytune.Dimension do
  @moduledoc """
  Defines a dimension in the optimizer's search space.
  """

  @enforce_keys [:name, :type]
  defstruct [:name, :type, :low, :high, :prior, :choices]

  @type t :: %__MODULE__{
          name: String.t(),
          type: :float | :integer | :categorical,
          low: number() | nil,
          high: number() | nil,
          prior: :uniform | :log_uniform | nil,
          choices: list() | nil
        }
end
```

**Step 7: Run all tests**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test"`
Expected: 5 tests, 0 failures

---

### Task 3: Tunable Behaviour

**Files:**
- Create: `lib/anytune/tunable.ex`
- Create: `test/support/test_tunable.ex`
- Create: `test/anytune/tunable_test.exs`

**Step 1: Write test for behaviour compliance**

```elixir
# test/support/test_tunable.ex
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
    # Simple scoring: closer to 50.0 is better
    value = Map.get(config, "knob_a", 50.0)
    1.0 - abs(value - 50.0) / 50.0
  end
end
```

```elixir
# test/anytune/tunable_test.exs
defmodule Anytune.TunableTest do
  use ExUnit.Case, async: true

  test "TestTunable implements all callbacks" do
    metrics = Anytune.TestTunable.metric_definitions()
    assert length(metrics) == 1
    assert hd(metrics).name == "tps"

    space = Anytune.TestTunable.parameter_space()
    assert length(space) == 1
    assert hd(space).name == "knob_a"

    score = Anytune.TestTunable.score(%{"knob_a" => 50.0})
    assert score == 1.0

    score = Anytune.TestTunable.score(%{"knob_a" => 0.0})
    assert score == 0.0
  end
end
```

**Step 2: Run test to verify it fails**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/tunable_test.exs"`
Expected: FAIL — Tunable behaviour not defined

**Step 3: Implement Tunable behaviour**

```elixir
defmodule Anytune.Tunable do
  @moduledoc """
  Behaviour that consumers implement to define their tuning domain.
  """

  @callback metric_definitions() :: [Anytune.MetricDef.t()]
  @callback parameter_space() :: [Anytune.Dimension.t()]
  @callback score(config :: map()) :: float()
end
```

**Step 4: Add test/support to elixirc_paths in mix.exs**

Add to `mix.exs`:
```elixir
defp elixirc_paths(:test), do: ["lib", "test/support"]
defp elixirc_paths(_), do: ["lib"]
```
And reference in `project/0`: `elixirc_paths: elixirc_paths(Mix.env()),`

**Step 5: Run tests**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test"`
Expected: All tests pass

---

### Task 4: CUSUM Detector (Pure Elixir)

**Files:**
- Create: `lib/anytune/detection/cusum.ex`
- Create: `test/anytune/detection/cusum_test.exs`

**Step 1: Write CUSUM tests**

```elixir
defmodule Anytune.Detection.CUSUMTest do
  use ExUnit.Case, async: true

  alias Anytune.Detection.CUSUM

  test "new/2 creates a detector with threshold and drift" do
    detector = CUSUM.new(4.0, 0.5)
    assert detector.threshold == 4.0
    assert detector.drift == 0.5
    assert detector.mean == 0.0
    assert detector.std == 1.0
  end

  test "initialize/2 sets baseline from values" do
    detector = CUSUM.new(4.0, 0.5)
    detector = CUSUM.initialize(detector, [100.0, 102.0, 98.0, 101.0, 99.0])
    assert_in_delta detector.mean, 100.0, 0.1
    assert detector.std > 0
  end

  test "update/2 returns no detection for normal values" do
    detector =
      CUSUM.new(4.0, 0.5)
      |> CUSUM.initialize([100.0, 102.0, 98.0, 101.0, 99.0])

    {detector, result} = CUSUM.update(detector, 100.5)
    assert result.detected == false
    assert result.direction == nil
  end

  test "update/2 detects upward shift" do
    detector =
      CUSUM.new(4.0, 0.5)
      |> CUSUM.initialize([100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0])

    # Feed values that are 5 standard deviations above mean
    {detector, _} = Enum.reduce(1..20, {detector, nil}, fn _, {det, _} ->
      CUSUM.update(det, 110.0)
    end)

    # After enough high values, should detect
    {_detector, result} = CUSUM.update(detector, 110.0)
    assert result.detected == true
    assert result.direction == :increase
  end

  test "update/2 detects downward shift" do
    detector =
      CUSUM.new(4.0, 0.5)
      |> CUSUM.initialize([100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0])

    {detector, _} = Enum.reduce(1..20, {detector, nil}, fn _, {det, _} ->
      CUSUM.update(det, 90.0)
    end)

    {_detector, result} = CUSUM.update(detector, 90.0)
    assert result.detected == true
    assert result.direction == :decrease
  end

  test "reset/1 clears accumulators" do
    detector =
      CUSUM.new(4.0, 0.5)
      |> CUSUM.initialize([100.0, 100.0, 100.0, 100.0, 100.0])

    {detector, _} = CUSUM.update(detector, 200.0)
    detector = CUSUM.reset(detector)
    assert detector.cusum_pos == 0.0
    assert detector.cusum_neg == 0.0
  end
end
```

**Step 2: Run test to verify it fails**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/detection/cusum_test.exs"`
Expected: FAIL — CUSUM not defined

**Step 3: Implement CUSUM**

```elixir
defmodule Anytune.Detection.CUSUM do
  @moduledoc """
  CUSUM (Cumulative Sum) detector for detecting mean shifts in a metric.

  Port of pgtune's cusum_monitor.py CUSUMDetector to pure Elixir.
  """

  defstruct [:threshold, :drift, :mean, :std, :cusum_pos, :cusum_neg]

  @type t :: %__MODULE__{
          threshold: float(),
          drift: float(),
          mean: float(),
          std: float(),
          cusum_pos: float(),
          cusum_neg: float()
        }

  defmodule Result do
    @moduledoc false
    defstruct [:detected, :direction, :cusum_value]

    @type t :: %__MODULE__{
            detected: boolean(),
            direction: :increase | :decrease | nil,
            cusum_value: float()
          }
  end

  @spec new(float(), float()) :: t()
  def new(threshold, drift) do
    %__MODULE__{
      threshold: threshold,
      drift: drift,
      mean: 0.0,
      std: 1.0,
      cusum_pos: 0.0,
      cusum_neg: 0.0
    }
  end

  @spec initialize(t(), [number()]) :: t()
  def initialize(%__MODULE__{} = detector, values) when is_list(values) and length(values) > 0 do
    n = length(values)
    mean = Enum.sum(values) / n

    variance =
      values
      |> Enum.map(fn v -> (v - mean) * (v - mean) end)
      |> Enum.sum()
      |> Kernel./(n)

    std = if variance == 0, do: 1.0e-10, else: :math.sqrt(variance)

    %{detector | mean: mean, std: std, cusum_pos: 0.0, cusum_neg: 0.0}
  end

  @spec update(t(), number()) :: {t(), Result.t()}
  def update(%__MODULE__{} = detector, value) do
    z = (value - detector.mean) / detector.std

    cusum_pos = max(0.0, detector.cusum_pos + z - detector.drift)
    cusum_neg = min(0.0, detector.cusum_neg + z + detector.drift)

    detector = %{detector | cusum_pos: cusum_pos, cusum_neg: cusum_neg}

    cond do
      cusum_pos > detector.threshold ->
        {detector, %Result{detected: true, direction: :increase, cusum_value: cusum_pos}}

      cusum_neg < -detector.threshold ->
        {detector, %Result{detected: true, direction: :decrease, cusum_value: cusum_neg}}

      true ->
        cusum_value = max(cusum_pos, abs(cusum_neg))
        {detector, %Result{detected: false, direction: nil, cusum_value: cusum_value}}
    end
  end

  @spec reset(t()) :: t()
  def reset(%__MODULE__{} = detector) do
    %{detector | cusum_pos: 0.0, cusum_neg: 0.0}
  end
end
```

**Step 4: Run tests**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/detection/cusum_test.exs"`
Expected: All CUSUM tests pass

---

### Task 5: Seasonal Baseline (Pure Elixir)

**Files:**
- Create: `lib/anytune/detection/seasonal_baseline.ex`
- Create: `test/anytune/detection/seasonal_baseline_test.exs`

**Step 1: Write tests**

```elixir
defmodule Anytune.Detection.SeasonalBaselineTest do
  use ExUnit.Case, async: true

  alias Anytune.Detection.SeasonalBaseline

  test "new/0 creates empty baseline" do
    baseline = SeasonalBaseline.new()
    assert baseline.baselines == %{}
  end

  test "record/4 stores values by day-of-week and hour" do
    baseline = SeasonalBaseline.new()
    # Monday at 10am
    dt = ~N[2026-02-09 10:00:00]
    baseline = SeasonalBaseline.record(baseline, dt, "tps", 1000.0)
    baseline = SeasonalBaseline.record(baseline, dt, "tps", 1020.0)
    baseline = SeasonalBaseline.record(baseline, dt, "tps", 980.0)

    assert SeasonalBaseline.has_baseline?(baseline, dt, "tps")
  end

  test "is_expected?/5 returns true for values within range" do
    baseline = SeasonalBaseline.new()
    dt = ~N[2026-02-09 10:00:00]

    baseline =
      Enum.reduce(1..20, baseline, fn _, bl ->
        SeasonalBaseline.record(bl, dt, "tps", 1000.0 + :rand.uniform() * 20 - 10)
      end)

    assert SeasonalBaseline.is_expected?(baseline, dt, "tps", 1005.0)
  end

  test "is_expected?/5 returns false for values outside range" do
    baseline = SeasonalBaseline.new()
    dt = ~N[2026-02-09 10:00:00]

    baseline =
      Enum.reduce(1..20, baseline, fn _, bl ->
        SeasonalBaseline.record(bl, dt, "tps", 1000.0)
      end)

    refute SeasonalBaseline.is_expected?(baseline, dt, "tps", 500.0)
  end

  test "is_expected?/5 returns nil when no baseline exists" do
    baseline = SeasonalBaseline.new()
    dt = ~N[2026-02-09 10:00:00]
    assert SeasonalBaseline.is_expected?(baseline, dt, "tps", 1000.0) == nil
  end
end
```

**Step 2: Run test to verify it fails**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/detection/seasonal_baseline_test.exs"`
Expected: FAIL

**Step 3: Implement SeasonalBaseline**

```elixir
defmodule Anytune.Detection.SeasonalBaseline do
  @moduledoc """
  Day-of-week + hour-of-day seasonal baseline.

  Port of pgtune's seasonal_baseline.py to pure Elixir.
  Maintains in-memory baselines without requiring a database.
  """

  defstruct baselines: %{}

  @type key :: {non_neg_integer(), non_neg_integer(), String.t()}
  @type stats :: {float(), float(), non_neg_integer()}
  @type t :: %__MODULE__{baselines: %{key() => stats()}}

  @default_sigma 2.5
  @min_samples 5

  @spec new() :: t()
  def new, do: %__MODULE__{}

  @spec record(t(), NaiveDateTime.t(), String.t(), number()) :: t()
  def record(%__MODULE__{} = bl, %NaiveDateTime{} = dt, metric, value) do
    key = {Date.day_of_week(NaiveDateTime.to_date(dt)), dt.hour, metric}

    {old_mean, old_m2, old_n} = Map.get(bl.baselines, key, {0.0, 0.0, 0})
    n = old_n + 1

    # Welford's online algorithm
    delta = value - old_mean
    mean = old_mean + delta / n
    delta2 = value - mean
    m2 = old_m2 + delta * delta2

    %{bl | baselines: Map.put(bl.baselines, key, {mean, m2, n})}
  end

  @spec has_baseline?(t(), NaiveDateTime.t(), String.t()) :: boolean()
  def has_baseline?(%__MODULE__{} = bl, %NaiveDateTime{} = dt, metric) do
    key = {Date.day_of_week(NaiveDateTime.to_date(dt)), dt.hour, metric}

    case Map.get(bl.baselines, key) do
      {_, _, n} when n >= @min_samples -> true
      _ -> false
    end
  end

  @spec is_expected?(t(), NaiveDateTime.t(), String.t(), number(), float()) :: boolean() | nil
  def is_expected?(%__MODULE__{} = bl, %NaiveDateTime{} = dt, metric, value, sigma \\ @default_sigma) do
    key = {Date.day_of_week(NaiveDateTime.to_date(dt)), dt.hour, metric}

    case Map.get(bl.baselines, key) do
      {mean, m2, n} when n >= @min_samples ->
        std = if m2 == 0, do: 0.0, else: :math.sqrt(m2 / n)

        if std == 0 do
          value == mean
        else
          lower = mean - sigma * std
          upper = mean + sigma * std
          value >= lower and value <= upper
        end

      _ ->
        nil
    end
  end
end
```

**Step 4: Run tests**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/detection/seasonal_baseline_test.exs"`
Expected: All pass

---

### Task 6: Confidence Calculator

**Files:**
- Create: `lib/anytune/detection/confidence.ex`
- Create: `test/anytune/detection/confidence_test.exs`

**Step 1: Write tests**

```elixir
defmodule Anytune.Detection.ConfidenceTest do
  use ExUnit.Case, async: true

  alias Anytune.Detection.Confidence

  test "no signals yields 0.0" do
    assert Confidence.calculate(%{}) == 0.0
  end

  test "cusum degradation contributes to confidence" do
    assert Confidence.calculate(%{cusum_degradation_count: 2}) > 0.0
  end

  test "multiple signals combine" do
    score = Confidence.calculate(%{
      cusum_degradation_count: 1,
      otava_confirms: true,
      seasonal_unexpected: true
    })
    assert score > 0.3
  end

  test "confidence is capped at 1.0" do
    score = Confidence.calculate(%{
      cusum_degradation_count: 10,
      otava_confirms: true,
      usl_deviation: -0.5,
      seasonal_unexpected: true
    })
    assert score <= 1.0
  end
end
```

**Step 2: Implement Confidence**

```elixir
defmodule Anytune.Detection.Confidence do
  @moduledoc """
  Calculates confidence score from combined detection signals.

  Port of pgtune's _calculate_confidence logic.
  """

  @spec calculate(map()) :: float()
  def calculate(signals) when is_map(signals) do
    confidence = 0.0

    cusum_count = Map.get(signals, :cusum_degradation_count, 0)
    confidence = confidence + min(cusum_count * 0.15, 0.3)

    confidence =
      if Map.get(signals, :usl_deviation, 0.0) < -0.15,
        do: confidence + 0.15,
        else: confidence

    confidence =
      if Map.get(signals, :otava_confirms, false),
        do: confidence + 0.15,
        else: confidence

    confidence =
      if Map.get(signals, :seasonal_unexpected, false),
        do: confidence + 0.1,
        else: confidence

    min(confidence, 1.0)
  end
end
```

**Step 3: Run tests**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/detection/confidence_test.exs"`
Expected: All pass

---

### Task 7: FactStore (Datalox Integration)

**Files:**
- Create: `lib/anytune/fact_store.ex`
- Create: `priv/rules/detection.dl`
- Create: `test/anytune/fact_store_test.exs`

**Step 1: Write tests**

```elixir
defmodule Anytune.FactStoreTest do
  use ExUnit.Case

  alias Anytune.FactStore

  setup do
    {:ok, pid} = FactStore.start_link(name: :"fact_store_#{:erlang.unique_integer([:positive])}")
    %{store: pid}
  end

  test "assert and query facts", %{store: store} do
    FactStore.assert_fact(store, {:cusum_degradation, ["tps", 4.2]})
    results = FactStore.query(store, {:cusum_degradation, ["tps", :_]})
    assert length(results) == 1
  end

  test "retract facts", %{store: store} do
    FactStore.assert_fact(store, {:cusum_degradation, ["tps", 4.2]})
    FactStore.retract_fact(store, {:cusum_degradation, ["tps", 4.2]})
    results = FactStore.query(store, {:cusum_degradation, [:_, :_]})
    assert results == []
  end

  test "replace_facts retracts old and asserts new for a predicate", %{store: store} do
    FactStore.assert_fact(store, {:metric_value, ["tps", 1000]})
    FactStore.assert_fact(store, {:metric_value, ["latency", 50]})

    FactStore.replace_facts(store, :metric_value, 2, [
      {:metric_value, ["tps", 1200]},
      {:metric_value, ["latency", 45]}
    ])

    results = FactStore.query(store, {:metric_value, [:_, :_]})
    values = Enum.map(results, fn {_, [name, val]} -> {name, val} end)
    assert {"tps", 1200} in values
    assert {"latency", 45} in values
    refute {"tps", 1000} in values
  end
end
```

**Step 2: Run test to verify it fails**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/fact_store_test.exs"`
Expected: FAIL

**Step 3: Create shipped rules file**

Create `priv/rules/detection.dl`:

```prolog
% Default detection rules for Anytune

% A metric is degraded when CUSUM fires and it's not seasonal
metric_degraded(Metric) :-
    cusum_degradation(Metric, _),
    not seasonal_expected(Metric, true).

% Should optimize when any metric is degraded
should_optimize(knobs) :-
    metric_degraded(_).
```

**Step 4: Implement FactStore**

```elixir
defmodule Anytune.FactStore do
  @moduledoc """
  Manages the Datalox database instance for Anytune.

  Handles fact assertion/retraction, rule loading, and query API.
  """

  use GenServer
  require Logger

  # Client API

  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def assert_fact(store, fact) do
    GenServer.call(store, {:assert, fact})
  end

  def retract_fact(store, fact) do
    GenServer.call(store, {:retract, fact})
  end

  def query(store, pattern) do
    GenServer.call(store, {:query, pattern})
  end

  def replace_facts(store, predicate, arity, new_facts) do
    GenServer.call(store, {:replace, predicate, arity, new_facts})
  end

  def load_rules_file(store, path) do
    GenServer.call(store, {:load_rules_file, path})
  end

  # Server

  @impl true
  def init(opts) do
    db_name = :"anytune_db_#{:erlang.unique_integer([:positive])}"
    {:ok, db} = Datalox.new(name: db_name)

    # Load shipped rules
    rule_paths = Keyword.get(opts, :rules, [])
    shipped_rules = load_shipped_rules()
    user_rules = load_rules_from_paths(rule_paths)
    all_rules = shipped_rules ++ user_rules

    if all_rules != [] do
      Datalox.Database.load_rules(db, all_rules)
    end

    {:ok, %{db: db, rules: all_rules}}
  end

  @impl true
  def handle_call({:assert, fact}, _from, state) do
    Datalox.assert(state.db, fact)
    {:reply, :ok, state}
  end

  @impl true
  def handle_call({:retract, fact}, _from, state) do
    Datalox.retract(state.db, fact)
    {:reply, :ok, state}
  end

  @impl true
  def handle_call({:query, pattern}, _from, state) do
    results = Datalox.query(state.db, pattern) |> Enum.uniq()
    {:reply, results, state}
  end

  @impl true
  def handle_call({:replace, predicate, arity, new_facts}, _from, state) do
    wildcard = List.duplicate(:_, arity)
    old_facts = Datalox.query(state.db, {predicate, wildcard})
    Enum.each(old_facts, fn fact -> Datalox.retract(state.db, fact) end)
    Enum.each(new_facts, fn fact -> Datalox.assert(state.db, fact) end)

    # Re-evaluate rules
    if state.rules != [] do
      Datalox.Database.load_rules(state.db, state.rules)
    end

    {:reply, :ok, state}
  end

  @impl true
  def handle_call({:load_rules_file, path}, _from, state) do
    new_rules = load_rules_from_paths([path])
    all_rules = state.rules ++ new_rules
    Datalox.Database.load_rules(state.db, all_rules)
    {:reply, :ok, %{state | rules: all_rules}}
  end

  defp load_shipped_rules do
    shipped_path = Path.join(:code.priv_dir(:anytune), "rules/detection.dl")

    if File.exists?(shipped_path) do
      parse_rules_file(shipped_path)
    else
      []
    end
  end

  defp load_rules_from_paths(paths) do
    Enum.flat_map(paths, fn path ->
      if File.exists?(path) do
        parse_rules_file(path)
      else
        Logger.warning("Rules file not found: #{path}")
        []
      end
    end)
  end

  defp parse_rules_file(path) do
    case Datalox.Parser.Parser.parse_file(path) do
      {:ok, statements} ->
        statements
        |> Enum.filter(fn {:rule, _} -> true; _ -> false end)
        |> Enum.map(fn {:rule, r} -> r end)

      {:error, reason} ->
        Logger.warning("Failed to parse #{path}: #{inspect(reason)}")
        []
    end
  end
end
```

**Step 5: Run tests**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/fact_store_test.exs"`
Expected: All pass

---

### Task 8: DetectionServer

**Files:**
- Create: `lib/anytune/detection/server.ex`
- Create: `test/anytune/detection/server_test.exs`

**Step 1: Write tests**

```elixir
defmodule Anytune.Detection.ServerTest do
  use ExUnit.Case

  alias Anytune.Detection.Server
  alias Anytune.FactStore

  setup do
    store_name = :"store_#{:erlang.unique_integer([:positive])}"
    {:ok, store} = FactStore.start_link(name: store_name)

    metrics = [
      %Anytune.MetricDef{
        name: "tps",
        degradation_direction: :decrease,
        cusum_threshold: 4.0,
        cusum_drift: 0.5
      }
    ]

    server_name = :"server_#{:erlang.unique_integer([:positive])}"
    {:ok, server} = Server.start_link(
      name: server_name,
      fact_store: store_name,
      metric_definitions: metrics
    )

    %{server: server_name, store: store_name}
  end

  test "ingest records metric values as facts", %{server: server, store: store} do
    Server.ingest(server, %{"tps" => 1200.0})
    results = FactStore.query(store, {:metric_value, [:_, :_]})
    assert length(results) == 1
    assert {:metric_value, ["tps", 1200.0]} in results
  end

  test "ingest initializes CUSUM from first N samples without triggering", %{server: server, store: store} do
    # Feed 10 baseline values
    for _ <- 1..10 do
      Server.ingest(server, %{"tps" => 1000.0})
    end

    # No degradation expected during baseline
    results = FactStore.query(store, {:cusum_degradation, [:_, :_]})
    assert results == []
  end

  test "ingest detects degradation after baseline", %{server: server, store: store} do
    # Feed baseline
    for _ <- 1..20 do
      Server.ingest(server, %{"tps" => 1000.0})
    end

    # Feed degraded values
    for _ <- 1..30 do
      Server.ingest(server, %{"tps" => 800.0})
    end

    results = FactStore.query(store, {:cusum_degradation, [:_, :_]})
    assert length(results) > 0
  end
end
```

**Step 2: Run test to verify it fails**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/detection/server_test.exs"`
Expected: FAIL

**Step 3: Implement DetectionServer**

```elixir
defmodule Anytune.Detection.Server do
  @moduledoc """
  GenServer that runs CUSUM and seasonal baseline detection on each ingest.
  Asserts detection results as facts into the FactStore.
  """

  use GenServer
  require Logger

  alias Anytune.Detection.{CUSUM, SeasonalBaseline, Confidence}
  alias Anytune.FactStore

  @baseline_samples 10

  # Client API

  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def ingest(server, metrics) when is_map(metrics) do
    GenServer.call(server, {:ingest, metrics})
  end

  # Server

  @impl true
  def init(opts) do
    fact_store = Keyword.fetch!(opts, :fact_store)
    metric_defs = Keyword.fetch!(opts, :metric_definitions)

    detectors =
      Map.new(metric_defs, fn md ->
        {md.name, %{
          cusum: CUSUM.new(md.cusum_threshold, md.cusum_drift),
          definition: md,
          sample_buffer: [],
          initialized: false
        }}
      end)

    {:ok, %{
      fact_store: fact_store,
      detectors: detectors,
      seasonal: SeasonalBaseline.new()
    }}
  end

  @impl true
  def handle_call({:ingest, metrics}, _from, state) do
    now = NaiveDateTime.utc_now()
    {state, cusum_results} = run_cusum(state, metrics)
    state = record_seasonal(state, now, metrics)
    seasonal_results = check_seasonal(state, now, metrics)

    # Assert facts
    assert_metric_values(state.fact_store, metrics)
    assert_cusum_results(state.fact_store, cusum_results)
    assert_seasonal_results(state.fact_store, seasonal_results)
    assert_now(state.fact_store)

    {:reply, :ok, state}
  end

  defp run_cusum(state, metrics) do
    {detectors, results} =
      Enum.reduce(metrics, {state.detectors, []}, fn {name, value}, {dets, acc} ->
        case Map.get(dets, name) do
          nil ->
            {dets, acc}

          det_state ->
            {det_state, result} = update_detector(det_state, value)
            results = if result, do: [{name, result} | acc], else: acc
            {Map.put(dets, name, det_state), results}
        end
      end)

    {%{state | detectors: detectors}, results}
  end

  defp update_detector(%{initialized: false, sample_buffer: buf} = det_state, value) do
    buf = [value | buf]

    if length(buf) >= @baseline_samples do
      cusum = CUSUM.initialize(det_state.cusum, Enum.reverse(buf))
      {%{det_state | cusum: cusum, initialized: true, sample_buffer: []}, nil}
    else
      {%{det_state | sample_buffer: buf}, nil}
    end
  end

  defp update_detector(%{initialized: true} = det_state, value) do
    {cusum, result} = CUSUM.update(det_state.cusum, value)
    det_state = %{det_state | cusum: cusum}

    if result.detected do
      {det_state, result}
    else
      {det_state, nil}
    end
  end

  defp record_seasonal(state, now, metrics) do
    seasonal =
      Enum.reduce(metrics, state.seasonal, fn {name, value}, bl ->
        if Map.has_key?(state.detectors, name) do
          SeasonalBaseline.record(bl, now, name, value)
        else
          bl
        end
      end)

    %{state | seasonal: seasonal}
  end

  defp check_seasonal(state, now, metrics) do
    Enum.flat_map(metrics, fn {name, value} ->
      case SeasonalBaseline.is_expected?(state.seasonal, now, name, value) do
        nil -> []
        expected -> [{name, expected}]
      end
    end)
  end

  defp assert_metric_values(store, metrics) do
    facts = Enum.map(metrics, fn {name, value} -> {:metric_value, [name, value]} end)
    arity = 2
    FactStore.replace_facts(store, :metric_value, arity, facts)
  end

  defp assert_cusum_results(store, results) do
    facts =
      results
      |> Enum.filter(fn {_name, result} ->
        result.detected and result.direction != nil
      end)
      |> Enum.map(fn {name, result} ->
        {:cusum_degradation, [name, result.cusum_value]}
      end)

    FactStore.replace_facts(store, :cusum_degradation, 2, facts)
  end

  defp assert_seasonal_results(store, results) do
    facts = Enum.map(results, fn {name, expected} ->
      {:seasonal_expected, [name, expected]}
    end)

    FactStore.replace_facts(store, :seasonal_expected, 2, facts)
  end

  defp assert_now(store) do
    now = System.os_time(:second)
    FactStore.replace_facts(store, :now, 1, [{:now, [now]}])
  end
end
```

**Step 4: Run tests**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/detection/server_test.exs"`
Expected: All pass

---

### Task 9: Python Worker and Pool (erlexec)

**Files:**
- Create: `priv/python/worker.py`
- Create: `priv/python/optimizer.py`
- Create: `priv/python/requirements.txt`
- Create: `lib/anytune/python/worker.ex`
- Create: `lib/anytune/python/pool.ex`
- Create: `test/anytune/python/worker_test.exs`

**Step 1: Create Python worker**

Create `priv/python/worker.py`:

```python
"""Anytune Python worker.

Long-lived process that communicates via JSON over stdin/stdout.
Handles optimization, forecasting, and heavy ML tasks.
"""

import sys
import json


def handle_ping(request):
    return {"status": "pong"}


def handle_optimize(request):
    from optimizer import run_optimization
    return run_optimization(request)


HANDLERS = {
    "ping": handle_ping,
    "optimize": handle_optimize,
}


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue

        try:
            request = json.loads(line)
            command = request.get("command", "")
            handler = HANDLERS.get(command)

            if handler:
                result = handler(request)
                response = {"ok": True, "id": request.get("id"), "result": result}
            else:
                response = {"ok": False, "id": request.get("id"), "error": f"unknown command: {command}"}

        except Exception as e:
            response = {"ok": False, "id": request.get("id", None), "error": str(e)}

        sys.stdout.write(json.dumps(response) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
```

Create `priv/python/optimizer.py`:

```python
"""Bayesian optimization with Random Forest surrogate."""

import json

def run_optimization(request):
    """Run optimization loop.

    The optimizer suggests configs, sends them back to Elixir for scoring,
    then receives scores. This is handled as a batch: Elixir pre-computes
    initial suggestions, or we do the full loop here with callback.

    For now: suggest N initial random points from the parameter space.
    Full suggest/tell loop will be implemented when the Elixir-side
    optimization flow is connected.
    """
    from skopt import Optimizer
    from skopt.space import Real, Integer, Categorical

    dimensions_data = request.get("dimensions", [])
    n_iterations = request.get("n_iterations", 50)
    n_initial_points = request.get("n_initial_points", 10)
    prior_observations = request.get("prior_observations", [])

    # Build dimensions
    dimensions = []
    for dim in dimensions_data:
        name = dim["name"]
        dim_type = dim["type"]

        if dim_type == "float":
            dimensions.append(Real(dim["low"], dim["high"], name=name))
        elif dim_type == "integer":
            prior = dim.get("prior", "uniform")
            dimensions.append(Integer(dim["low"], dim["high"], name=name, prior=prior))
        elif dim_type == "categorical":
            dimensions.append(Categorical(dim["choices"], name=name))

    if not dimensions:
        return {"error": "no dimensions provided"}

    optimizer = Optimizer(
        dimensions=dimensions,
        base_estimator="RF",
        acq_func="EI",
        n_initial_points=n_initial_points,
        random_state=42,
    )

    # Feed prior observations
    for obs in prior_observations:
        vector = obs["vector"]
        score = obs["score"]
        optimizer.tell(vector, -score)  # skopt minimizes

    # Generate suggestions
    suggestions = []
    for _ in range(min(n_iterations, 5)):
        vector = optimizer.ask()
        config = {}
        for i, dim in enumerate(dimensions_data):
            config[dim["name"]] = vector[i]
        suggestions.append({"vector": vector, "config": config})

    return {"suggestions": suggestions}
```

Create `priv/python/requirements.txt`:

```
numpy
scikit-optimize
prophet
```

**Step 2: Create Elixir worker module**

```elixir
# lib/anytune/python/worker.ex
defmodule Anytune.Python.Worker do
  @moduledoc """
  Manages a single Python worker process via erlexec.
  """

  use GenServer
  require Logger

  @worker_script "priv/python/worker.py"

  defstruct [:os_pid, :port, :pending, :id_counter]

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  def call(worker, command, payload, timeout \\ 30_000) do
    GenServer.call(worker, {:call, command, payload}, timeout)
  end

  # Server

  @impl true
  def init(_opts) do
    python_path = find_python()
    script_path = find_script()

    {:ok, pid, os_pid} = :exec.run(
      ~c"#{python_path} #{script_path}",
      [:stdin, :stdout, :stderr, :monitor]
    )

    {:ok, %__MODULE__{os_pid: os_pid, port: pid, pending: %{}, id_counter: 0}}
  end

  @impl true
  def handle_call({:call, command, payload}, from, state) do
    id = state.id_counter + 1
    request = Map.merge(payload, %{"command" => command, "id" => id})
    json = Jason.encode!(request) <> "\n"

    :exec.send(state.os_pid, json)

    pending = Map.put(state.pending, id, from)
    {:noreply, %{state | pending: pending, id_counter: id}}
  end

  @impl true
  def handle_info({:stdout, _os_pid, data}, state) do
    data
    |> String.split("\n", trim: true)
    |> Enum.reduce(state, fn line, st ->
      case Jason.decode(line) do
        {:ok, %{"id" => id} = response} ->
          case Map.pop(st.pending, id) do
            {nil, pending} ->
              %{st | pending: pending}

            {from, pending} ->
              if response["ok"] do
                GenServer.reply(from, {:ok, response["result"]})
              else
                GenServer.reply(from, {:error, response["error"]})
              end
              %{st | pending: pending}
          end

        _ ->
          Logger.warning("Unexpected Python output: #{line}")
          st
      end
    end)
    |> then(&{:noreply, &1})
  end

  @impl true
  def handle_info({:stderr, _os_pid, data}, state) do
    Logger.warning("Python stderr: #{String.trim(data)}")
    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, _os_pid, :process, _pid, reason}, state) do
    Logger.error("Python worker died: #{inspect(reason)}")
    # Reply error to all pending callers
    Enum.each(state.pending, fn {_id, from} ->
      GenServer.reply(from, {:error, :worker_died})
    end)
    {:stop, {:worker_died, reason}, %{state | pending: %{}}}
  end

  @impl true
  def terminate(_reason, state) do
    if state.os_pid do
      :exec.stop(state.os_pid)
    end
  end

  defp find_python do
    System.find_executable("python3") || System.find_executable("python") || "python3"
  end

  defp find_script do
    # Check priv directory of the application
    case :code.priv_dir(:anytune) do
      {:error, _} ->
        # Development: use relative path
        Path.join(File.cwd!(), @worker_script)

      priv_dir ->
        Path.join(to_string(priv_dir), "python/worker.py")
    end
  end
end
```

**Step 3: Create Pool module**

```elixir
# lib/anytune/python/pool.ex
defmodule Anytune.Python.Pool do
  @moduledoc """
  Simple pool of Python workers.
  """

  use Supervisor

  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(opts) do
    size = Keyword.get(opts, :size, 2)

    children =
      for i <- 1..size do
        Supervisor.child_spec(
          {Anytune.Python.Worker, []},
          id: {Anytune.Python.Worker, i}
        )
      end

    Supervisor.init(children, strategy: :one_for_one)
  end

  def call(pool, command, payload, timeout \\ 30_000) do
    workers = Supervisor.which_children(pool)

    case workers do
      [] ->
        {:error, :no_workers}

      children ->
        # Simple round-robin: pick a random worker
        {_id, pid, _type, _modules} = Enum.random(children)
        Anytune.Python.Worker.call(pid, command, payload, timeout)
    end
  end
end
```

**Step 4: Write worker test**

```elixir
# test/anytune/python/worker_test.exs
defmodule Anytune.Python.WorkerTest do
  use ExUnit.Case

  alias Anytune.Python.Worker

  @tag :python
  test "ping returns pong" do
    {:ok, worker} = Worker.start_link([])
    assert {:ok, %{"status" => "pong"}} = Worker.call(worker, "ping", %{})
    GenServer.stop(worker)
  end

  @tag :python
  test "unknown command returns error" do
    {:ok, worker} = Worker.start_link([])
    assert {:error, _} = Worker.call(worker, "nonexistent", %{})
    GenServer.stop(worker)
  end
end
```

**Step 5: Run tests**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/python/worker_test.exs"`
Expected: All pass (requires Python in PATH)

---

### Task 10: Optimizer (Elixir side)

**Files:**
- Create: `lib/anytune/optimizer.ex`
- Create: `test/anytune/optimizer_test.exs`

**Step 1: Write test**

```elixir
defmodule Anytune.OptimizerTest do
  use ExUnit.Case

  alias Anytune.Optimizer

  @tag :python
  test "optimize returns a config using the tunable's score function" do
    pool_name = :"pool_#{:erlang.unique_integer([:positive])}"
    {:ok, _pool} = Anytune.Python.Pool.start_link(name: pool_name, size: 1)

    {:ok, result} = Optimizer.optimize(
      pool_name,
      Anytune.TestTunable,
      n_iterations: 5
    )

    assert is_map(result)
    assert Map.has_key?(result, "knob_a")
  end
end
```

**Step 2: Implement Optimizer**

```elixir
defmodule Anytune.Optimizer do
  @moduledoc """
  Drives Bayesian optimization via the Python worker pool.
  """

  require Logger

  alias Anytune.Python.Pool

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
        # Score each suggestion using the tunable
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
```

**Step 3: Run test**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test test/anytune/optimizer_test.exs"`
Expected: Pass

---

### Task 11: Supervisor and Public API

**Files:**
- Create: `lib/anytune/supervisor.ex`
- Modify: `lib/anytune.ex`
- Create: `test/anytune_test.exs`

**Step 1: Write integration test**

```elixir
defmodule AnytuneTest do
  use ExUnit.Case

  @tag :python
  test "full lifecycle: start, ingest, query, optimize" do
    name = :"anytune_#{:erlang.unique_integer([:positive])}"

    {:ok, _pid} = Anytune.start_link(
      name: name,
      tunable: Anytune.TestTunable,
      python_pool: [size: 1]
    )

    # Ingest baseline
    for _ <- 1..20 do
      Anytune.ingest(name, %{"tps" => 1000.0})
    end

    # Query — no degradation yet
    assert Anytune.query(name, {:cusum_degradation, [:_, :_]}) == []

    # Ingest degraded values
    for _ <- 1..30 do
      Anytune.ingest(name, %{"tps" => 700.0})
    end

    # Should now have degradation
    results = Anytune.query(name, {:cusum_degradation, [:_, :_]})
    assert length(results) > 0

    # Optimize
    {:ok, config} = Anytune.optimize(name)
    assert is_map(config)
    assert Map.has_key?(config, "knob_a")
  end
end
```

**Step 2: Implement Supervisor**

```elixir
defmodule Anytune.Supervisor do
  @moduledoc false

  use Supervisor

  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    sup_name = :"#{name}_sup"
    Supervisor.start_link(__MODULE__, opts, name: sup_name)
  end

  @impl true
  def init(opts) do
    name = Keyword.fetch!(opts, :name)
    tunable = Keyword.fetch!(opts, :tunable)
    rules = Keyword.get(opts, :rules, [])
    pool_opts = Keyword.get(opts, :python_pool, [size: 2])

    store_name = :"#{name}_store"
    detection_name = :"#{name}_detection"
    pool_name = :"#{name}_pool"

    children = [
      {Anytune.FactStore, name: store_name, rules: rules},
      {Anytune.Detection.Server,
        name: detection_name,
        fact_store: store_name,
        metric_definitions: tunable.metric_definitions()},
      {Anytune.Python.Pool, Keyword.merge(pool_opts, name: pool_name)}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
```

**Step 3: Implement public API in lib/anytune.ex**

```elixir
defmodule Anytune do
  @moduledoc """
  Generic adaptive tuning library.

  Provides detection, forecasting, and optimization with
  user-extensible Datalog decision rules.
  """

  def start_link(opts) do
    # Store config in persistent_term for lookup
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

  def child_spec(opts) do
    name = Keyword.fetch!(opts, :name)
    %{
      id: {__MODULE__, name},
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor
    }
  end

  def ingest(name, metrics) when is_map(metrics) do
    config = :persistent_term.get({__MODULE__, name})
    Anytune.Detection.Server.ingest(config.detection, metrics)
  end

  def query(name, pattern) do
    config = :persistent_term.get({__MODULE__, name})
    Anytune.FactStore.query(config.store, pattern)
  end

  def optimize(name, opts \\ []) do
    config = :persistent_term.get({__MODULE__, name})
    Anytune.Optimizer.optimize(config.pool, config.tunable, opts)
  end

  def load_rules(name, path) do
    config = :persistent_term.get({__MODULE__, name})
    Anytune.FactStore.load_rules_file(config.store, path)
  end
end
```

**Step 4: Run all tests**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test"`
Expected: All tests pass

---

### Task 12: Final Verification

**Step 1: Run full test suite**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix test --trace"`
Expected: All tests pass with details

**Step 2: Check compilation with no warnings**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix compile --warnings-as-errors"`
Expected: Compilation succeeds

**Step 3: Verify dialyzer (optional)**

Run: `nix develop -c bash -c "cd /Users/samrose/anytune && mix dialyzer"`
Expected: No errors (may take a while on first run to build PLT)
