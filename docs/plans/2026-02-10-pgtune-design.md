# pgtune Design

A standalone Elixir/OTP application that auto-tunes PostgreSQL databases running on mxc microVMs. Uses anytune for detection and optimization, datalox for decision rules, and mxc for microVM orchestration including blue-green canary deployment.

## Problem

pgtune (Python) is a sophisticated PostgreSQL auto-tuner with multi-layered detection, holistic optimization (knobs + indexes + hints), and blue-green canary deployment. But it's built as 7 Docker services in Python. Now that anytune extracts the analytical core into Elixir and mxc provides microVM orchestration, we can rebuild pgtune as a single Elixir application that composes these libraries.

## Scope

**pgtune provides:** PostgreSQL-specific metrics collection, query regression detection, workload classification, index/hint candidate generation, surrogate and live scoring, blue-green canary deployment via mxc, and a REST API for control.

**pgtune delegates to:**
- **anytune** — CUSUM, seasonal baseline, Prophet, E-Divisive, USL, RF/BayesOpt optimizer, Python worker pool, datalox fact store
- **mxc** — microVM lifecycle (launch/stop PostgreSQL, PgBouncer), scheduling, health monitoring
- **datalox** — decision rules (via anytune's FactStore integration)

## Architecture

```
pgtune (standalone OTP app)
├── MetricsPoller        — Connects to target PG, collects pg_stat_* every 60s
├── Anytune Tuner        — Detection + optimization (anytune supervised tree)
├── Datalox Rules        — PG-specific decision rules (via anytune's FactStore)
├── DeploymentManager    — Blue-green canary via mxc + PgBouncer
├── Ecto Repo            — Own PostgreSQL for state (metrics, observations, audit)
└── REST API (Plug)      — Trigger optimization, query status, view history

mxc (library, called by pgtune)
├── PostgreSQL primary   — NixOS microVM workload
├── PostgreSQL replica   — NixOS microVM workload (canary, ephemeral)
└── PgBouncer            — NixOS microVM workload (traffic routing)
```

All infrastructure is mxc-managed. The target PostgreSQL, its streaming replica (canary), and PgBouncer all run as mxc microVM workloads. pgtune orchestrates the full lifecycle through mxc's Elixir API.

## Data Flow

```
MetricsPoller (polls target PG every 60s)
    │
    ├──→ Anytune.ingest(:pgtune, metrics)
    │       │
    │       ├── CUSUM detectors (pure Elixir, immediate)
    │       ├── Seasonal baseline (pure Elixir, immediate)
    │       └── Facts asserted into datalox
    │
    ├──→ MetricsStore (persists to own PG via Ecto)
    │       │
    │       └── History feeds periodic Python tasks:
    │           ├── Prophet forecast (hourly)
    │           ├── E-Divisive batch analysis (6h)
    │           └── USL model update (hourly)
    │
    └──→ QueryRegressionDetector (per-query analysis)
            │
            └── Asserts query_regression facts into datalox

Datalox rules evaluate after each ingest:
    should_act(Action) fires
        │
        └──→ Anytune.subscribe callback
                │
                └──→ DeploymentManager.start_optimization(action)
                        │
                        ├── Optimizer runs (30 surrogate + 3 live trials)
                        ├── Launch canary VM via mxc
                        ├── Route traffic via PgBouncer VM
                        ├── Validate canary metrics
                        └── Promote or rollback
```

## Key Design Decisions

### Standalone OTP App

pgtune is its own OTP application/release that depends on mxc, anytune, and datalox as libraries. It runs its own supervision tree and calls mxc's Elixir API to manage VMs. This keeps deployment simple — one release to run.

### All Infrastructure via mxc

Everything runs as mxc microVM workloads — the target PostgreSQL, PgBouncer for traffic routing, and ephemeral canary replicas. No Docker, no host-level services. mxc handles VM lifecycle, health monitoring, and crash recovery.

### Metrics: Push-Based Interface, Poll by Default

Anytune's `ingest/2` is push-based. pgtune's MetricsPoller implements the default polling path (connects to target PG via Postgrex). But the REST API also exposes `POST /api/ingest` so an in-VM agent could push metrics instead. Same ingestion path either way.

### Full Holistic Optimization

Knobs (ALTER SYSTEM), indexes (CREATE INDEX CONCURRENTLY), and query hints (pg_hint_plan) — all three dimensions from day one. Anytune's RF/BayesOpt optimizer handles mixed dimension types natively. The PostgreSQL-specific parts are candidate generation and scoring.

### Blue-Green Canary via mxc + PgBouncer

PgBouncer runs as its own mxc microVM workload. Canary deployment launches a streaming replica microVM, applies optimized config, and gradually shifts traffic (5% → 25% → 50% → 100%) through PgBouncer. Same proven approach as the Python pgtune, but orchestrated through mxc instead of Docker.

### Own PostgreSQL for State

pgtune runs its own small PostgreSQL (could be another mxc microVM or host-local) for metrics time-series, optimizer observations, and audit logs. Ecto with partitioned tables by day, matching the original pgtune's schema.

## Supervision Tree

```
Pgtune.Application
├── Pgtune.Repo                    — Ecto repo (own PG for state)
├── Pgtune.Config                  — Agent holding runtime config
├── {Anytune,                      — Anytune's full supervised tree
│     name: :pgtune,
│     tunable: Pgtune.Tunable,
│     rules: ["priv/rules/pgtune.dl"],
│     python_pool: [size: 2]}
├── Pgtune.MetricsPoller           — GenServer, polls target PG on interval
├── Pgtune.MetricsStore            — Writes raw metrics to Ecto
├── Pgtune.IndexAnalyzer           — Generates index candidates
├── Pgtune.HintAnalyzer            — Generates hint candidates
├── Pgtune.DeploymentManager       — Orchestrates blue-green canary lifecycle
├── Pgtune.WorkloadDetector        — Classifies OLTP/OLAP/Mixed
└── Pgtune.Router                  — Plug router for REST API
```

## Metrics Collection

### System Metrics (aggregate, every 60s)

Sourced from `pg_stat_database`, `pg_stat_activity`, computed from `pg_stat_statements` deltas:

```elixir
%{
  "tps" => 1200.0,
  "conn_active" => 15,
  "conn_idle" => 30,
  "buffer_hit_ratio" => 0.994,
  "temp_bytes" => 0,
  "latency_p50" => 2.1,
  "latency_p95" => 8.4,
  "latency_p99" => 12.5
}
```

### Per-Query Metrics (detailed, every 60s)

Sourced from `pg_stat_statements` diffed against previous snapshot:

```elixir
[
  %{queryid: 123, query: "SELECT ...", calls_delta: 450,
    mean_exec_time: 2.1, shared_blks_hit: 9800, shared_blks_read: 12},
  ...
]
```

### Dual Ingestion Modes

- **External polling (default):** MetricsPoller connects to target PG via Postgrex
- **Push from in-VM agent:** `POST /api/ingest` calls `Anytune.ingest(:pgtune, metrics)`

MetricsStore persists both system and per-query snapshots to pgtune's own PostgreSQL via Ecto. Partitioned by day. This history feeds periodic Python tasks (Prophet needs 7+ days, E-Divisive needs hours).

## Detection & Decision Rules

### Detection Layers

Detection is delegated to anytune, with pgtune adding PostgreSQL-specific analysis:

| Layer | Algorithm | Runtime | Source |
|-------|-----------|---------|--------|
| CUSUM | Cumulative sum detector | Elixir (anytune) | System metrics |
| Seasonal | Day/hour baselines | Elixir (anytune) | System metrics |
| Query Regression | Baseline comparison + z-score | Elixir (pgtune) | Per-query metrics |
| Prophet | Time-series forecasting | Python (anytune) | Metrics history |
| E-Divisive | Batch change points | Python (anytune) | Metrics history |
| USL | Scalability model | Python (anytune) | System metrics |

### pgtune Decision Rules (`priv/rules/pgtune.dl`)

```prolog
% Query-level problems → optimize queries (indexes + hints)
should_optimize(queries) :-
    query_regression(_, same_load, _),
    not workload_shift.

% General metric degradation → optimize knobs
should_optimize(knobs) :-
    metric_degraded(_),
    not query_regression(_, _, _).

% Both signals → full holistic
should_optimize(holistic) :-
    metric_degraded(_),
    query_regression(_, _, _).

% Confidence gating
action_ready(Action) :-
    should_optimize(Action),
    high_confidence.

% Cooldown — 5 minutes between optimization runs
suppress_action :-
    last_optimization_time(T),
    now(Now),
    Now - T < 300.

should_act(Action) :-
    action_ready(Action),
    not suppress_action.
```

These extend anytune's shipped defaults. Consumers can add their own `.dl` files (e.g., suppress during business hours).

### Triggering Optimization

```elixir
Anytune.subscribe(:pgtune, {:should_act, [:_]}, fn {:should_act, [action]} ->
  Pgtune.DeploymentManager.start_optimization(action)
end)
```

## Optimization & Scoring

### Tunable Implementation

`Pgtune.Tunable` implements `Anytune.Tunable` with PostgreSQL-specific dimensions:

- **Knob dimensions** — workload-aware ranges (OLTP/OLAP/Mixed adjust shared_buffers, work_mem, etc.)
- **Index dimensions** — generated dynamically by IndexAnalyzer from pg_qualstats + slow queries + hypopg testing
- **Hint dimensions** — generated dynamically by HintAnalyzer from EXPLAIN cost analysis

### Scoring Modes

| Mode | Approach | Speed | Accuracy |
|------|----------|-------|----------|
| Surrogate | Heuristics: RAM constraints, workload fit, known-bad combos | Instant | Low |
| Live | Apply config to canary VM, measure real metrics, compare to baseline | ~15min | High |

### Optimization Flow

1. Optimizer runs 30 surrogate trials (via anytune's RF/BayesOpt)
2. Live-tests top 3 candidates on canary microVM
3. Best config goes to full canary deployment
4. Prior observations persist in pgtune's PostgreSQL — RF improves across runs

### Workload Classification

Pure Elixir heuristic from collected metrics:

- High TPS + many connections → OLTP
- High latency + temp_bytes → OLAP
- Mixed signals → Mixed

Adjusts parameter ranges accordingly (e.g., OLTP: work_mem 4-64MB, OLAP: 128-512MB).

## Blue-Green Canary Deployment

### Infrastructure (all mxc workloads)

- **PostgreSQL primary** — NixOS microVM with PG 17, pg_stat_statements, pg_qualstats, pg_hint_plan
- **PostgreSQL replica** — NixOS microVM, streaming replication from primary (ephemeral, canary)
- **PgBouncer** — NixOS microVM for traffic routing between primary and canary

### Deployment Pipeline

```
Step 1: BASELINE CAPTURE
  └─ Snapshot last 60s of metrics from MetricsStore

Step 2: LAUNCH CANARY
  └─ Mxc.Coordinator.deploy_workload(%{type: "microvm", command: "pgtune-postgres-replica", ...})
  └─ NixOS config sets up streaming replication via pg_basebackup
  └─ Wait for replication lag < 10MB

Step 3: APPLY CONFIG TO CANARY
  └─ ALTER SYSTEM SET for each knob + pg_reload_conf()
  └─ Apply pg_hint_plan hints via session settings

Step 4: TRAFFIC ROUTING (via PgBouncer microVM)
  └─ 5% → 25% → 50% → 100% with 30s stabilization per step
  └─ Compare canary metrics to baseline at each step
  └─ Any regression → abort to rollback

Step 5: PROMOTE or ROLLBACK
  If improvements > 0 AND no regressions:
    └─ Apply knobs to primary (ALTER SYSTEM + reload)
    └─ CREATE INDEX CONCURRENTLY on primary
    └─ Route 100% back to primary
    └─ Stop canary via mxc
  If regression:
    └─ Route 100% to primary immediately
    └─ Stop canary via mxc

Step 6: CLEANUP
  └─ Stop canary VM, record observations, retract transient facts
```

### DeploymentManager FSM

```
idle → capturing_baseline → launching_canary → applying_config →
routing_traffic → validating → promoting | rolling_back → idle
```

State persisted to Ecto. On crash recovery: query mxc for running workloads, clean up orphaned canary VMs, reset PgBouncer routing.

## Error Handling

- **mxc VM dies:** mxc lifecycle rules detect via heartbeat timeout. pgtune subscribes to workload status. Primary dies → stop polling, alert. Canary dies mid-deploy → rollback.
- **Python worker dies:** anytune pool auto-restarts. Fast Elixir detection still works. Rules depending on Python facts don't fire until facts exist.
- **Network partition:** MetricsPoller tracks consecutive failures. After N failures, asserts `{:target_unreachable, []}` which suppresses optimization via datalox rules.
- **Crash mid-deployment:** DeploymentManager persists FSM state. On restart, checks mxc for orphaned canaries, resets PgBouncer routing.

## Public API

### Elixir

```elixir
Pgtune.start(target: "postgres://user:pass@vm-ip:5432/mydb",
             mxc_coordinator: "http://localhost:4000")

{:ok, result} = Pgtune.optimize()           # Auto-detect action
{:ok, result} = Pgtune.optimize(:holistic)   # Force holistic

Pgtune.status()                    # :idle | {:optimizing, step} | {:deploying, state}
Pgtune.metrics()                   # Latest collected metrics
Pgtune.workload_type()             # :oltp | :olap | :mixed
Pgtune.query({:should_act, [:_]})  # Query decision engine
Pgtune.optimization_history(limit: 10)

Pgtune.ensure_infrastructure()     # Launch PG primary + PgBouncer if not running
Pgtune.teardown()                  # Stop all mxc workloads
```

### REST API

```
GET  /api/status              — Current state + workload type
GET  /api/metrics             — Latest metrics snapshot
GET  /api/metrics/history     — Time-series with range params
GET  /api/config              — Current PostgreSQL config on target
POST /api/optimize            — Trigger optimization {action: "holistic"}
GET  /api/optimization/:id    — Status/result of a specific run
GET  /api/optimizations       — History of all runs
GET  /api/infrastructure      — mxc workload status
POST /api/infrastructure      — Ensure infrastructure is running
POST /api/ingest              — Push metrics (for in-VM agent mode)
```

## NixOS MicroVM Configs

Live in `priv/nix/`:

- **`postgres.nix`** — PostgreSQL 17, pg_stat_statements, pg_qualstats, pg_hint_plan, streaming replication support
- **`postgres-replica.nix`** — Same base as primary, starts as hot_standby with `primary_conninfo` pointing to primary VM
- **`pgbouncer.nix`** — PgBouncer with templated config, accepts config updates via reload

## Project Structure

```
pgtune/
├── mix.exs
├── lib/
│   ├── pgtune.ex                      # Public API
│   ├── pgtune/
│   │   ├── application.ex
│   │   ├── config.ex                  # Runtime config agent
│   │   ├── tunable.ex                 # Anytune.Tunable behaviour impl
│   │   ├── metrics_poller.ex          # Polls target PG via Postgrex
│   │   ├── metrics_store.ex           # Persists to own PG via Ecto
│   │   ├── workload_detector.ex       # OLTP/OLAP/Mixed classification
│   │   ├── index_analyzer.ex          # Index candidate generation
│   │   ├── hint_analyzer.ex           # Query hint generation
│   │   ├── scorer.ex                  # Surrogate + live scoring
│   │   ├── deployment_manager.ex      # Blue-green canary via mxc
│   │   ├── pgbouncer.ex              # PgBouncer config gen + reload
│   │   ├── repo.ex                   # Ecto repo
│   │   └── router.ex                 # Plug REST API
├── priv/
│   ├── rules/
│   │   └── pgtune.dl                 # PG-specific datalox rules
│   ├── repo/migrations/              # Ecto migrations
│   └── nix/
│       ├── postgres.nix              # NixOS microVM: PostgreSQL
│       ├── postgres-replica.nix      # NixOS microVM: streaming replica
│       └── pgbouncer.nix             # NixOS microVM: PgBouncer
├── test/
└── config/
    ├── config.exs
    ├── dev.exs
    ├── test.exs
    └── runtime.exs
```

## Dependencies

### Elixir

| Dep | Purpose |
|-----|---------|
| anytune | Detection, optimization, Python workers, datalox integration |
| mxc | MicroVM orchestration |
| datalox | Rule engine (transitive via anytune) |
| postgrex | Connect to target PostgreSQL for metrics |
| ecto_sql | Own PostgreSQL for state |
| plug_cowboy | REST API |
| jason | JSON encoding |

### Python (via anytune)

Anytune ships the Python worker pool with numpy, scikit-optimize, and prophet. pgtune does not need its own Python dependencies.

### NixOS

MicroVM configs require a nix flake with microvm.nix module. PostgreSQL, PgBouncer packages come from nixpkgs.
