# Anytune Design

A generic adaptive tuning library that provides detection, forecasting, and optimization — orchestrated by Elixir, powered by Python ML, with user-extensible decision rules via Datalog.

> **Doc status (reconciled with code 2026-06-07).** This document is the original design plus corrections to match the implementation as it actually stands. The Python worker pool is now backed by [NimblePool](https://hex.pm/packages/nimble_pool). Two pieces described in the original design are **not yet implemented** and are flagged inline below: the periodic **Scheduler** and **subscriptions** (`Anytune.subscribe/4`). Heavy ML is currently invoked **on demand** through the public API (`forecast/3`, `edivisive/4`, `usl/3`, `optimize/2`), not on a timer.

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
  |  Python Worker Pool (NimblePool + erlexec)         |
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

### Python Orchestration: NimblePool over erlexec workers

- The pool is a `NimblePool` (`Anytune.Python.Pool`, implementing the `NimblePool` behaviour). Each pooled worker is a `GenServer` (`Anytune.Python.Worker`) that wraps one long-lived Python OS process spawned via `:exec.run/2` with `[:stdin, :stdout, :stderr, :monitor]`.
- erlexec gives OS-level monitoring and crash isolation; the worker's `:DOWN` handler fails in-flight requests with `{:error, :worker_died}` and NimblePool replaces the worker.
- NimblePool provides FIFO **backpressure**: callers `checkout!` a worker, blocking when all are busy — no head-of-line blocking from random dispatch. `Anytune.Python.Pool.call/4` wraps checkout + the worker call with a timeout (default 30s; ML calls pass 60s), returning `{:error, :pool_timeout}` if no worker frees in time.
- Workers are pre-warmed at startup (`lazy: false` by default), so Python imports numpy/sklearn/etc. once, then handles requests.
- JSON-over-stdin/stdout communication — one JSON object per line.
- Ships as a hex dependency, no sidecar deployment needed. (The HA roadmap proposes moving Python out-of-process behind an `Anytune.ML` behaviour — see `docs/plans/2026-06-07-ha-realtime-roadmap.md`.)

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

Each tuner instance is an `Anytune.Supervisor` (registered as `:"#{name}_sup"`, `strategy: :one_for_one`) with three children:

```
Anytune.Supervisor (:my_tuner_sup)
+-- Anytune.FactStore         (:my_tuner_store)      -- Datalox DB, rules, fact management
+-- Anytune.Detection.Server  (:my_tuner_detection)  -- Elixir CUSUM + seasonal, runs on ingest
+-- Anytune.Python.Pool       (:my_tuner_pool)       -- NimblePool of erlexec workers
    +-- Worker 1 (prophet, e-divisive, usl, optimizer)
    +-- Worker 2
```

> **Not supervised processes (current code):**
> - `Anytune.Optimizer` is a **plain module** (`Anytune.Optimizer.optimize/3`) called on demand via `Anytune.optimize/2` — it drives RF/BayesOpt through the pool but is not its own GenServer.
> - There is **no `Anytune.Scheduler`** yet. Periodic heavy tasks (see "Periodic" below) are not auto-run; the consumer triggers them via the public API. This is planned, not built.
>
> A top-level `Anytune.Application` also starts an (empty) `Anytune.AppSupervisor`; tuner instances are started per the `child_spec` below, typically under the consumer's own tree.

Started as a child in the consumer's supervision tree:

```elixir
{Anytune,
  name: :my_tuner,
  tunable: MyApp.PostgresTunable,
  rules: ["priv/rules/tuning.dl"],
  python_pool: [size: 2]}
```

Recognized options: `:name`, `:tunable`, `:rules` (list of `.dl` paths), `:python_pool` (forwarded to the pool, e.g. `[size: 2]`). *(A `:detection` interval option is not yet consumed — there is no scheduler to honor it.)*

## Public API

```elixir
# Push metrics (immediate, pure-Elixir detection + rule eval)
Anytune.ingest(:my_tuner, %{"tps" => 1200, "latency_p99" => 12.5})

# Query the decision engine
Anytune.query(:my_tuner, {:should_optimize, [:_]})

# Run optimization on demand (RF/BayesOpt via the Python pool)
{:ok, config} = Anytune.optimize(:my_tuner, iterations: 50)

# Forecast (Prophet) — pass the series explicitly
{:ok, forecast} =
  Anytune.forecast(:my_tuner, "tps",
    timestamps: tss, values: vals, periods: 24, freq: "H")

# E-Divisive change-point detection (Apache Otava)
{:ok, result} = Anytune.edivisive(:my_tuner, "tps", values, min_magnitude: 0.10)

# USL model: :fit | :predict | :deviation
{:ok, usl} =
  Anytune.usl(:my_tuner, :fit, %{"concurrency" => [...], "throughput" => [...]})

# Load additional rules at runtime
Anytune.load_rules(:my_tuner, "path/to/custom_rules.dl")
```

> **Not yet implemented:** `Anytune.subscribe/4` (push notification of derived facts). The original design called for it; today consumers poll with `Anytune.query/2` after `ingest/2`. The "subscription callbacks fire" step in the Detection Flow below reflects that future API, not current behavior.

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

1. `Anytune.Detection.Server` receives metrics map
2. CUSUM detectors update accumulators, check for threshold breach
3. Seasonal baseline checks if values are within expected range
4. Results asserted as facts into Datalox
5. Rules evaluate, deriving facts like `should_optimize(knobs)`
6. *(Planned)* Subscription callbacks fire — see the `subscribe/4` note above; not implemented yet.

### Periodic / Heavy ML (Python via NimblePool, on demand)

> **Not yet implemented as a scheduler.** The original design called for a background `Anytune.Scheduler` running these tasks on intervals. Today there is no scheduler — the consumer invokes heavy ML **on demand** through the public API, and is responsible for any timing/cadence. The intervals below are the *intended* defaults for a future scheduler, not current behavior.

| Task | Intended Interval | Runtime | Current trigger |
|---|---|---|---|
| Seasonal baseline refit | 6 hours | Elixir | continuous online update on `ingest/2` (no batch refit) |
| Prophet forecast | 1 hour | Python | `Anytune.forecast/3` |
| E-Divisive batch analysis | 6 hours | Python | `Anytune.edivisive/4` |
| USL model update | 1 hour | Python | `Anytune.usl/3` |

When a consumer runs these, Python results can be asserted as facts (the consumer asserts them, or a future scheduler will):

```prolog
prophet_forecast("tps", 1250, 1100, 1400).
otava_change_point("tps", 0.85).
usl_deviation(-0.18).
```

The fast path never blocks on Python. Rules that reference Python-derived facts simply don't fire until those facts exist.

## Optimization Flow

1. Consumer calls `Anytune.optimize/2` (triggered manually, by polling `query/2`, etc.)
2. `Anytune.Optimizer.optimize/3` fetches `parameter_space/0` from the Tunable module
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
|       +-- application.ex           # OTP app, starts (empty) AppSupervisor
|       +-- tunable.ex               # Behaviour definition
|       +-- metric_def.ex            # MetricDef struct
|       +-- dimension.ex             # Dimension struct
|       +-- supervisor.ex            # Per-tuner supervisor (FactStore, Detection, Pool)
|       +-- detection/
|       |   +-- server.ex            # GenServer, runs detectors on ingest
|       |   +-- cusum.ex             # Pure Elixir CUSUM
|       |   +-- seasonal_baseline.ex # Pure Elixir seasonal baseline
|       |   +-- confidence.ex        # Signal confidence calculator
|       +-- fact_store.ex            # Datalox DB, rule loading, fact lifecycle
|       +-- optimizer.ex             # On-demand module: drives optimization via Python pool
|       +-- python/
|           +-- pool.ex              # NimblePool of Python workers
|           +-- worker.ex            # Single worker lifecycle (GenServer + erlexec)
|       # (no scheduler.ex yet — periodic tasks not implemented)
+-- priv/
|   +-- python/
|       +-- worker.py                # JSON stdin/stdout dispatch loop
|       +-- prophet_forecaster.py
|       +-- edivisive.py
|       +-- usl_model.py
|       +-- optimizer.py
|       +-- requirements.txt
|       +-- tests/                   # pytest suite for the Python workers
+-- priv/rules/
|   +-- detection.dl                 # Shipped default rules
+-- test/
```

## Dependencies

### Elixir

| Dep | Purpose |
|---|---|
| datalox | Rule engine for decision layer |
| erlexec | Python OS-process management |
| nimble_pool | Worker pool for the Python processes |
| jason | JSON encoding for Python IPC |
| telemetry | Instrumentation |

### Python (priv/python/requirements.txt)

| Dep | Purpose |
|---|---|
| numpy | Numerical operations |
| scipy | Curve fitting (USL) and numerical routines |
| pandas | Data frames for Prophet / time-series handling |
| scikit-optimize | Random Forest + Bayesian optimization |
| prophet | Time-series forecasting |
| otava | E-Divisive change-point detection (Apache Otava) |
| pytest | Python worker test suite |

Consumer must have Python 3.10+ with requirements installed (e.g. a `.venv`).

## Known Consumer: pgtune

The first consumer of Anytune is **pgtune** — a standalone Elixir application that auto-tunes PostgreSQL databases running on mxc microVMs. pgtune implements `Anytune.Tunable` with PostgreSQL-specific metrics, scoring, and holistic optimization (knobs + indexes + hints). It uses mxc for blue-green canary deployment and PgBouncer traffic routing, all on NixOS microVMs.

See `docs/plans/2026-02-10-pgtune-design.md` for the full design.
