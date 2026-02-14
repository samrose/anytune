# Anytune Design

A generic adaptive tuning library that provides detection, forecasting, and optimization — orchestrated by Elixir, powered by Python ML, with user-extensible decision rules via Datalog.

## Problem

pgtune is a sophisticated PostgreSQL auto-tuner (CUSUM, Prophet, E-Divisive, Random Forest/Bayesian Optimization, blue-green canary deployment), but it's hardcoded to PostgreSQL. The detection-to-optimization pipeline is general-purpose. The decision matrix (`layered_detector.py`) is a series of if/elif branches that should be composable, user-extensible Datalog rules.

Anytune extracts the analytical core into a reusable Elixir library that can tune anything adaptively over time.

## Scope

**Anytune provides:** Detection, forecasting, optimization, and the Datalox rule engine. The full analytical pipeline.

**Consumer provides:** Metric collection, scoring functions, parameter definitions, and what to do with results (deploy, rollback, alert). Anytune is the brain, not the hands.

## Architecture

```
Consumer App (pgtune-elixir, mxc, anything)

  Anytune.ingest(tuner, metrics)
       |
       v
  Anytune (library)
  +--------------------------------------------------+
  |                                                    |
  |  Fast Detection        Datalox Engine              |
  |  (Pure Elixir)         (Decision Rules)            |
  |  - CUSUM          <->  Facts asserted              |
  |  - Seasonal             after each cycle           |
  |  - Confidence           User-extensible            |
  |                                                    |
  |  Python Worker Pool (erlexec)                      |
  |  +------------------+ +------------------+         |
  |  | Detection        | | Optimizer        |         |
  |  | - Prophet         | | - RF/BayesOpt   |         |
  |  | - E-Divisive      | | - Scoring       |         |
  |  | - USL             | |                 |         |
  |  +------------------+ +------------------+         |
  +--------------------------------------------------+
       |
       v
  Consumer reads results, derived facts,
  and acts via its own logic / Datalox rules
```

## Key Design Decisions

### Metric Ingestion: Push-Based

The consumer pushes metrics via `Anytune.ingest/2`. Anytune is a library, not a service. The consumer knows its domain (how to connect, what to query, when to sample). Pull is trivially built on push by the consumer.

### Runtime Split: Elixir for Fast Detection, Python for Heavy ML

CUSUM and seasonal baseline are trivial arithmetic — a few floating point operations. Calling Python over a pipe for this is unnecessary overhead. These run in pure Elixir, in-process.

Prophet, Random Forest/Bayesian Optimization, E-Divisive, and USL modeling genuinely need numpy/sklearn and run infrequently (minutes to hours apart). These run in Python workers.

The fast detection path never leaves the BEAM. Python is only invoked for work that justifies the boundary crossing.

### Python Orchestration: erlexec with Worker Pools

- erlexec manages long-lived Python processes with OS-level monitoring, signals, and crash isolation
- Workers are pre-warmed at startup (Python imports numpy/sklearn once, then handles requests)
- JSON-over-stdin/stdout communication — one JSON object per line
- Worker pool provides backpressure and automatic restart on crash
- Ships as a hex dependency, no sidecar deployment needed

### Datalox Integration: Flat Facts

Detection results are asserted as flat, predicate-per-concept facts:

```prolog
cusum_degradation("tps", 4.2).
seasonal_expected("tps", true).
query_regression("q123", same_load, 0.65).
usl_deviation(-0.18).
otava_change_point("tps", 0.85).
```

Different signals have different shapes. Flat predicates compose naturally in Datalog and match the pattern mxc already uses. User-extensible rules are immediately readable.

### Consumer Interface: Behaviour

```elixir
defmodule Anytune.Tunable do
  @callback metric_definitions() :: [Anytune.MetricDef.t()]
  @callback parameter_space() :: [Anytune.Dimension.t()]
  @callback score(config :: map()) :: float()
end
```

No `apply`, no `rollback`. Anytune detects, forecasts, and optimizes. The consumer decides what to do with the results — via Datalox rules, hardcoded logic, or however they want.

### Consumer Owns Deployment

Deployment strategies vary wildly across domains (blue-green canary for PostgreSQL, VM placement for mxc). Anytune does not manage the deploy-validate-rollback cycle. The consumer can orchestrate this with their own Datalox rules.

## Supervision Tree

```
Anytune.Supervisor (:my_tuner)
+-- Anytune.DetectionServer     -- Elixir CUSUM + seasonal, runs on ingest
+-- Anytune.FactStore           -- Datalox DB, rules, fact management
+-- Anytune.PythonPool          -- erlexec worker pool
|   +-- Worker 1 (prophet, e-divisive, usl)
|   +-- Worker 2
+-- Anytune.Optimizer           -- Drives RF/BayesOpt via python pool
+-- Anytune.Scheduler           -- Periodic tasks (baseline refit, batch analysis)
```

Started as a child in the consumer's supervision tree:

```elixir
{Anytune,
  name: :my_tuner,
  tunable: MyApp.PostgresTunable,
  rules: ["priv/rules/tuning.dl"],
  python_pool: [size: 2],
  detection: [interval: :timer.seconds(60)]}
```

## Public API

```elixir
# Push metrics
Anytune.ingest(:my_tuner, %{"tps" => 1200, "latency_p99" => 12.5})

# Query the decision engine
Anytune.query(:my_tuner, {:should_optimize, [:_]})

# Run optimization on demand
{:ok, config} = Anytune.optimize(:my_tuner)

# Get forecast
{:ok, forecast} = Anytune.forecast(:my_tuner, "tps", hours: 24)

# Load additional rules at runtime
Anytune.load_rules(:my_tuner, "path/to/custom_rules.dl")

# Subscribe to derived facts
Anytune.subscribe(:my_tuner, {:should_optimize, [:_]}, fn fact ->
  # react
end)
```

## Tunable Behaviour

### metric_definitions/0

Tells Anytune what metrics exist and how to interpret them:

```elixir
def metric_definitions do
  [
    %Anytune.MetricDef{
      name: "tps",
      degradation_direction: :decrease,
      cusum_threshold: 4.0,
      cusum_drift: 0.5
    },
    %Anytune.MetricDef{
      name: "latency_p99",
      degradation_direction: :increase,
      cusum_threshold: 4.0,
      cusum_drift: 0.5
    }
  ]
end
```

### parameter_space/0

Defines what the optimizer can search over:

```elixir
def parameter_space do
  [
    %Anytune.Dimension{name: "shared_buffers_mb", type: :float, low: 512, high: 4096},
    %Anytune.Dimension{name: "work_mem_mb", type: :integer, low: 4, high: 512, prior: :log_uniform},
    %Anytune.Dimension{name: "random_page_cost", type: :float, low: 1.0, high: 4.0}
  ]
end
```

### score/1

Given a config map, return a score (0.0-1.0, higher is better). The consumer decides how to compute it.

## Detection Flow

### On Ingest (Immediate, Pure Elixir)

1. DetectionServer receives metrics map
2. CUSUM detectors update accumulators, check for threshold breach
3. Seasonal baseline checks if values are within expected range
4. Results asserted as facts into Datalox
5. Rules evaluate, deriving facts like `should_optimize(knobs)`
6. Subscription callbacks fire

### Periodic (Python via erlexec, Background)

| Task | Default Interval | Runtime |
|---|---|---|
| Seasonal baseline refit | 6 hours | Elixir |
| Prophet forecast | 1 hour | Python |
| E-Divisive batch analysis | 6 hours | Python |
| USL model update | 1 hour | Python |

Python results are asserted as facts when they return:

```prolog
prophet_forecast("tps", 1250, 1100, 1400).
otava_change_point("tps", 0.85).
usl_deviation(-0.18).
```

The fast path never blocks on Python. Rules that reference Python-derived facts simply don't fire until those facts exist.

## Optimization Flow

1. Consumer calls `Anytune.optimize/1` (triggered by subscription, manual, etc.)
2. Optimizer fetches `parameter_space/0` from the Tunable module
3. Sends dimensions to Python worker to initialize skopt Optimizer (Random Forest + Bayesian Optimization)
4. For each iteration: Python suggests config, Elixir calls `Tunable.score/1`, score sent back to Python
5. After N iterations, best config returned to consumer
6. Prior observations persist across optimization runs — the Random Forest learns over time

## Shipped Rules

Anytune ships default decision rules in `priv/rules/detection.dl`:

```prolog
metric_degraded(Metric) :-
    cusum_degradation(Metric, _),
    not seasonal_expected(Metric, true).

metric_confirmed(Metric) :-
    metric_degraded(Metric),
    otava_change_point(Metric, _).

should_optimize(knobs) :-
    metric_degraded(Metric),
    not query_regression(_, _, _).

should_optimize(queries) :-
    query_regression(_, _, _).

should_optimize(holistic) :-
    metric_degraded(_),
    query_regression(_, _, _).

high_confidence :-
    metric_degraded(Metric),
    otava_change_point(Metric, _),
    usl_deviation_bad.

usl_deviation_bad :-
    usl_deviation(D), D < -15.
```

### Consumer Rules (Extensions)

Consumers add their own `.dl` files:

```prolog
suppress_action :-
    now(T), business_hours(T).

should_optimize(knobs) :-
    metric_degraded(_),
    high_confidence,
    not suppress_action.
```

Rule loading order: shipped defaults, then consumer rules from config paths, then runtime rules via `Anytune.load_rules/2`.

## Project Structure

```
anytune/
+-- mix.exs
+-- lib/
|   +-- anytune.ex                   # Public API
|   +-- anytune/
|       +-- tunable.ex               # Behaviour definition
|       +-- metric_def.ex            # MetricDef struct
|       +-- dimension.ex             # Dimension struct
|       +-- supervisor.ex            # Top-level supervisor
|       +-- detection/
|       |   +-- server.ex            # GenServer, runs detectors on ingest
|       |   +-- cusum.ex             # Pure Elixir CUSUM
|       |   +-- seasonal_baseline.ex # Pure Elixir seasonal baseline
|       |   +-- confidence.ex        # Signal confidence calculator
|       +-- fact_store.ex            # Datalox DB, rule loading, fact lifecycle
|       +-- optimizer.ex             # Drives optimization via Python pool
|       +-- scheduler.ex             # Periodic heavy tasks
|       +-- python/
|           +-- pool.ex              # erlexec worker pool
|           +-- worker.ex            # Single worker lifecycle
+-- priv/
|   +-- rules/
|   |   +-- detection.dl             # Shipped default rules
|   +-- python/
|       +-- worker.py                # JSON stdin/stdout loop
|       +-- prophet_forecaster.py
|       +-- edivisive.py
|       +-- usl_model.py
|       +-- optimizer.py
|       +-- requirements.txt
+-- test/
```

## Dependencies

### Elixir

| Dep | Purpose |
|---|---|
| datalox | Rule engine for decision layer |
| erlexec | Python process management |
| jason | JSON encoding for Python IPC |
| telemetry | Instrumentation |

### Python (requirements.txt)

| Dep | Purpose |
|---|---|
| numpy | Numerical operations |
| scikit-optimize | Random Forest + Bayesian optimization |
| prophet | Time-series forecasting |

Consumer must have Python 3.10+ with requirements installed.

## Known Consumer: pgtune

The first consumer of Anytune is **pgtune** — a standalone Elixir application that auto-tunes PostgreSQL databases running on mxc microVMs. pgtune implements `Anytune.Tunable` with PostgreSQL-specific metrics, scoring, and holistic optimization (knobs + indexes + hints). It uses mxc for blue-green canary deployment and PgBouncer traffic routing, all on NixOS microVMs.

See `docs/plans/2026-02-10-pgtune-design.md` for the full design.
