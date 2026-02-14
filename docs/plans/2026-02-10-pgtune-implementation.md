# pgtune Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build pgtune, a standalone Elixir application that auto-tunes PostgreSQL databases running on mxc microVMs. Composes anytune (detection + optimization), datalox (decision rules), and mxc (microVM orchestration) with PostgreSQL-specific metrics collection, scoring, and blue-green canary deployment.

**Architecture:** Single OTP app with Ecto repo (own PG), anytune supervised tree, MetricsPoller (Postgrex → target PG), DeploymentManager (mxc API for VM lifecycle + PgBouncer routing), Plug REST API.

**Tech Stack:** Elixir 1.18 / OTP 27, anytune, mxc, datalox, Postgrex, Ecto, Plug/Cowboy, Jason. NixOS microVM configs for PostgreSQL and PgBouncer.

**Prerequisite:** This is a NEW project (separate repo from anytune). Create at `/Users/samrose/pgtune-ex/` or similar.

---

### Task 1: Mix Project Scaffolding

**Files:**
- Create: `mix.exs`
- Create: `lib/pgtune.ex`
- Create: `lib/pgtune/application.ex`
- Create: `config/config.exs`
- Create: `config/dev.exs`
- Create: `config/test.exs`
- Create: `config/runtime.exs`
- Create: `test/test_helper.exs`

**Step 1: Create mix.exs**

```elixir
defmodule Pgtune.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :pgtune,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      elixirc_paths: elixirc_paths(Mix.env()),
      name: "pgtune",
      description: "PostgreSQL auto-tuner on mxc microVMs"
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Pgtune.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:anytune, github: "samrose/anytune"},
      {:mxc, github: "samrose/mxc"},
      {:datalox, github: "samrose/datalox"},
      {:postgrex, "~> 0.19"},
      {:ecto_sql, "~> 3.12"},
      {:plug_cowboy, "~> 2.7"},
      {:jason, "~> 1.4"}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get", "ecto.setup"],
      "ecto.setup": ["ecto.create", "ecto.migrate"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"]
    ]
  end
end
```

**Step 2: Create minimal lib/pgtune.ex**

```elixir
defmodule Pgtune do
  @moduledoc "PostgreSQL auto-tuner on mxc microVMs."
end
```

**Step 3: Create lib/pgtune/application.ex**

```elixir
defmodule Pgtune.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = []
    opts = [strategy: :one_for_one, name: Pgtune.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
```

**Step 4: Create config files**

`config/config.exs`:
```elixir
import Config
config :pgtune, ecto_repos: [Pgtune.Repo]
import_config "#{config_env()}.exs"
```

`config/dev.exs`:
```elixir
import Config
config :pgtune, Pgtune.Repo,
  database: "pgtune_dev",
  hostname: "localhost",
  show_sensitive_data_on_connection_error: true,
  pool_size: 10
```

`config/test.exs`:
```elixir
import Config
config :pgtune, Pgtune.Repo,
  database: "pgtune_test#{System.get_env("MIX_TEST_PARTITION")}",
  hostname: "localhost",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10
```

`config/runtime.exs`:
```elixir
import Config

if config_env() == :prod do
  config :pgtune, Pgtune.Repo,
    url: System.fetch_env!("DATABASE_URL"),
    pool_size: String.to_integer(System.get_env("POOL_SIZE", "10"))

  config :pgtune,
    target_url: System.fetch_env!("TARGET_POSTGRES_URL"),
    mxc_coordinator: System.get_env("MXC_COORDINATOR", "http://localhost:4000")
end
```

**Step 5: Create test/test_helper.exs**

```elixir
ExUnit.start()
```

**Step 6: Fetch deps and verify compilation**

Run: `mix deps.get && mix compile`
Expected: Compilation succeeds

---

### Task 2: Ecto Repo & Migrations

**Files:**
- Create: `lib/pgtune/repo.ex`
- Create: migrations for system_snapshots, workload_snapshots, optimizer_observations, optimization_runs

**Step 1: Create Repo**

```elixir
defmodule Pgtune.Repo do
  use Ecto.Repo, otp_app: :pgtune, adapter: Ecto.Adapters.Postgres
end
```

**Step 2: Create migrations**

Migration 1 — `create_system_snapshots`:
```elixir
create table(:system_snapshots) do
  add :snapshot_time, :utc_datetime_usec, null: false
  add :tps, :float
  add :conn_active, :integer
  add :conn_idle, :integer
  add :buffer_hit_ratio, :float
  add :temp_bytes, :bigint
  add :latency_p50, :float
  add :latency_p95, :float
  add :latency_p99, :float
end
create index(:system_snapshots, [:snapshot_time])
```

Migration 2 — `create_workload_snapshots`:
```elixir
create table(:workload_snapshots) do
  add :snapshot_time, :utc_datetime_usec, null: false
  add :queryid, :bigint
  add :query, :text
  add :calls_delta, :integer
  add :mean_exec_time, :float
  add :total_exec_time, :float
  add :rows, :bigint
  add :shared_blks_hit, :bigint
  add :shared_blks_read, :bigint
  add :temp_blks_written, :bigint
end
create index(:workload_snapshots, [:snapshot_time])
create index(:workload_snapshots, [:queryid, :snapshot_time])
```

Migration 3 — `create_optimizer_observations`:
```elixir
create table(:optimizer_observations) do
  add :workload_type, :string
  add :config, :map
  add :score, :float
  add :score_type, :string  # surrogate | live_test | deployment
  add :baseline_metrics, :map
  add :measured_metrics, :map
  add :improvement_pct, :float
  timestamps()
end
```

Migration 4 — `create_optimization_runs`:
```elixir
create table(:optimization_runs) do
  add :action, :string  # knobs | queries | holistic
  add :status, :string  # running | promoted | rolled_back | failed
  add :config, :map
  add :baseline_metrics, :map
  add :result_metrics, :map
  add :improvement_pct, :float
  add :deployment_state, :string
  add :canary_workload_id, :string
  timestamps()
end
```

**Step 3: Add Repo to supervision tree in application.ex**

**Step 4: Run migrations**

Run: `mix ecto.create && mix ecto.migrate`
Expected: Database created, tables exist

---

### Task 3: Config Agent & Pgtune.Tunable

**Files:**
- Create: `lib/pgtune/config.ex`
- Create: `lib/pgtune/tunable.ex`
- Create: `lib/pgtune/workload_detector.ex`
- Create: `test/pgtune/tunable_test.exs`

**Step 1: Create Config agent**

```elixir
defmodule Pgtune.Config do
  use Agent

  def start_link(opts) do
    Agent.start_link(fn -> Map.new(opts) end, name: __MODULE__)
  end

  def get(key), do: Agent.get(__MODULE__, &Map.get(&1, key))
  def get(key, default), do: Agent.get(__MODULE__, &Map.get(&1, key, default))
  def put(key, value), do: Agent.update(__MODULE__, &Map.put(&1, key, value))
end
```

**Step 2: Create WorkloadDetector**

Pure Elixir module that classifies OLTP/OLAP/Mixed from recent metrics. Maintains a rolling classification updated on each metrics ingestion. Uses same heuristics as Python pgtune: high TPS → OLTP, high latency + temp_bytes → OLAP.

**Step 3: Create Pgtune.Tunable**

Implements `Anytune.Tunable` behaviour:
- `metric_definitions/0` — tps, latency_p99, buffer_hit_ratio with CUSUM thresholds
- `parameter_space/0` — workload-aware knob dimensions + dynamic index/hint dimensions
- `score/1` — delegates to Pgtune.Scorer (surrogate or live)

**Step 4: Write tests verifying Tunable returns valid metric defs and dimensions**

---

### Task 4: MetricsPoller

**Files:**
- Create: `lib/pgtune/metrics_poller.ex`
- Create: `test/pgtune/metrics_poller_test.exs`

**Step 1: Implement MetricsPoller GenServer**

- Connects to target PostgreSQL via Postgrex (connection managed as part of state)
- Every 60s (configurable), queries:
  - `pg_stat_database` for aggregate metrics
  - `pg_stat_activity` for connection counts
  - `pg_stat_statements` for per-query metrics (diffed against previous snapshot)
- Computes TPS from xact_commit delta, latencies from pg_stat_statements
- Calls `Anytune.ingest(:pgtune, system_metrics)` for detection
- Calls `Pgtune.MetricsStore.record_system_snapshot/1` for persistence
- Calls `Pgtune.MetricsStore.record_workload_snapshots/1` for per-query persistence

**Step 2: Write tests with mocked Postgrex responses**

Test that MetricsPoller correctly transforms pg_stat_* rows into the expected metrics map format.

---

### Task 5: MetricsStore

**Files:**
- Create: `lib/pgtune/metrics_store.ex`
- Create: Ecto schemas for SystemSnapshot, WorkloadSnapshot, OptimizerObservation, OptimizationRun
- Create: `test/pgtune/metrics_store_test.exs`

**Step 1: Create Ecto schemas**

Simple Ecto schemas matching the migrations. No complex logic.

**Step 2: Implement MetricsStore**

- `record_system_snapshot/1` — inserts system metrics
- `record_workload_snapshots/1` — bulk inserts per-query metrics
- `record_observation/1` — records optimizer observation
- `recent_system_metrics/1` — queries last N minutes of system snapshots
- `recent_workload_metrics/2` — queries last N minutes for a specific queryid
- `query_baselines/0` — computes per-query baselines from recent history

**Step 3: Write tests against sandbox DB**

---

### Task 6: Query Regression Detector

**Files:**
- Create: `lib/pgtune/query_regression.ex`
- Create: `test/pgtune/query_regression_test.exs`

**Step 1: Implement QueryRegression module**

Port of Python pgtune's `query_regression.py`:
- Takes current per-query metrics and baseline (from MetricsStore)
- For each query: compare mean_exec_time against baseline
- If degradation > 20% at similar call volume → regression
- Asserts `{:query_regression, [queryid, "same_load", regression_pct]}` into anytune's fact store

**Step 2: Write tests with synthetic query data**

---

### Task 7: Index & Hint Analyzers

**Files:**
- Create: `lib/pgtune/index_analyzer.ex`
- Create: `lib/pgtune/hint_analyzer.ex`
- Create: `test/pgtune/index_analyzer_test.exs`
- Create: `test/pgtune/hint_analyzer_test.exs`

**Step 1: Implement IndexAnalyzer**

- Queries `pg_qualstats` (if available) for column access patterns
- Identifies slow queries from MetricsStore
- Tests candidates via `hypopg` (hypothetical indexes)
- Returns list of `Anytune.Dimension` structs (categorical: create/don't create each index)

**Step 2: Implement HintAnalyzer**

- Runs EXPLAIN on regressed queries
- Tests with/without INDEX hints via pg_hint_plan
- Returns list of `Anytune.Dimension` structs (categorical: apply/don't apply each hint)

**Step 3: Write tests — IndexAnalyzer and HintAnalyzer can be tested with mocked query results**

---

### Task 8: Surrogate Scorer

**Files:**
- Create: `lib/pgtune/scorer.ex`
- Create: `test/pgtune/scorer_test.exs`

**Step 1: Implement Scorer**

Port of Python pgtune's `scorer.py` heuristics to Elixir:
- Validate RAM constraints: `shared_buffers + work_mem * max_connections < total_RAM`
- Penalize known-bad combinations
- Reward workload-appropriate configs (OLTP favors low work_mem, OLAP favors high)
- Score index and hint candidates based on hypopg estimates
- Returns composite score 0.0-1.0

**Step 2: Write tests with various config maps**

---

### Task 9: Datalox Rules

**Files:**
- Create: `priv/rules/pgtune.dl`

**Step 1: Write PostgreSQL-specific rules**

Port the decision matrix from Python pgtune's `layered_detector.py` to Datalog:
- `should_optimize(queries)` — query regression without workload shift
- `should_optimize(knobs)` — metric degradation without query regression
- `should_optimize(holistic)` — both signals present
- `action_ready(Action)` — confidence gating
- `suppress_action` — cooldown after recent optimization
- `should_act(Action)` — final trigger combining readiness and cooldown

**Step 2: Verify rules load correctly via anytune's FactStore**

---

### Task 10: DeploymentManager

**Files:**
- Create: `lib/pgtune/deployment_manager.ex`
- Create: `lib/pgtune/pgbouncer.ex`
- Create: `test/pgtune/deployment_manager_test.exs`

**Step 1: Implement DeploymentManager GenServer**

FSM states: `idle → capturing_baseline → launching_canary → applying_config → routing_traffic → validating → promoting | rolling_back → idle`

Key operations:
- `start_optimization(action)` — begins the pipeline
- `capture_baseline/0` — snapshots recent metrics from MetricsStore
- `launch_canary/0` — calls `Mxc.Coordinator.deploy_workload/1` with replica microVM config
- `apply_config/1` — connects to canary via Postgrex, runs ALTER SYSTEM + reload
- `route_traffic/1` — calls PgBouncer module to update routing weights
- `validate/0` — compares canary metrics to baseline
- `promote/0` — apply to primary, route back, stop canary
- `rollback/0` — route back to primary, stop canary

Persists FSM state to optimization_runs table for crash recovery.

**Step 2: Implement PgBouncer module**

- Generates PgBouncer config from routing weights
- Pushes config to PgBouncer microVM (via SSH or config reload mechanism)
- `update_routing/2` — takes primary/canary IPs and traffic percentages

**Step 3: Write tests with mocked mxc API calls**

---

### Task 11: NixOS MicroVM Configs

**Files:**
- Create: `priv/nix/postgres.nix`
- Create: `priv/nix/postgres-replica.nix`
- Create: `priv/nix/pgbouncer.nix`

**Step 1: Create PostgreSQL primary VM config**

NixOS module with:
- PostgreSQL 17
- pg_stat_statements extension
- pg_qualstats extension
- pg_hint_plan extension
- Streaming replication support (wal_level = replica)
- Firewall opens port 5432

**Step 2: Create PostgreSQL replica VM config**

Extends primary with:
- hot_standby = on
- primary_conninfo configured (parameterized)
- Starts via pg_basebackup from primary

**Step 3: Create PgBouncer VM config**

NixOS module with:
- PgBouncer package
- Template config supporting dynamic backend routing
- Reload mechanism for config updates

---

### Task 12: REST API

**Files:**
- Create: `lib/pgtune/router.ex`
- Create: `test/pgtune/router_test.exs`

**Step 1: Implement Plug router**

Endpoints:
- `GET /api/status` — current state + workload type
- `GET /api/metrics` — latest snapshot
- `GET /api/metrics/history` — time-series query
- `GET /api/config` — current PG config on target
- `POST /api/optimize` — trigger optimization
- `GET /api/optimization/:id` — run status
- `GET /api/optimizations` — history
- `GET /api/infrastructure` — mxc workload status
- `POST /api/infrastructure` — ensure infra running
- `POST /api/ingest` — push metrics (in-VM agent mode)

**Step 2: Write tests using Plug.Test**

---

### Task 13: Public API & Supervision Tree

**Files:**
- Modify: `lib/pgtune.ex`
- Modify: `lib/pgtune/application.ex`
- Create: `test/pgtune_test.exs`

**Step 1: Wire up the full supervision tree in application.ex**

```elixir
children = [
  Pgtune.Repo,
  Pgtune.Config,
  {Anytune, name: :pgtune, tunable: Pgtune.Tunable,
    rules: [Path.join(:code.priv_dir(:pgtune), "rules/pgtune.dl")],
    python_pool: [size: 2]},
  Pgtune.WorkloadDetector,
  Pgtune.MetricsPoller,
  Pgtune.IndexAnalyzer,
  Pgtune.HintAnalyzer,
  Pgtune.DeploymentManager,
  {Plug.Cowboy, scheme: :http, plug: Pgtune.Router, options: [port: 8080]}
]
```

**Step 2: Implement public API in lib/pgtune.ex**

Delegates to internal modules:
- `Pgtune.start/1` — configure and start
- `Pgtune.optimize/0`, `Pgtune.optimize/1` — trigger optimization
- `Pgtune.status/0` — query DeploymentManager state
- `Pgtune.metrics/0` — latest from MetricsPoller
- `Pgtune.workload_type/0` — from WorkloadDetector
- `Pgtune.query/1` — delegate to Anytune.query
- `Pgtune.optimization_history/1` — from MetricsStore
- `Pgtune.ensure_infrastructure/0` — launch VMs via mxc
- `Pgtune.teardown/0` — stop all VMs

**Step 3: Set up anytune subscription**

On app start, subscribe to `{:should_act, [:_]}` and route to DeploymentManager.

**Step 4: Write integration test**

Test the full flow with mocked target PG and mocked mxc coordinator.

---

### Task 14: Nix Flake

**Files:**
- Create: `flake.nix`

**Step 1: Create flake with devshell**

Include: Elixir 1.18, Erlang 27, Python 3.12 with anytune deps, PostgreSQL 17 (for local dev).

**Step 2: Add nixosConfigurations for microVMs**

Reference the nix configs from priv/nix/ as microvm configurations that mxc can build and launch.

---

### Task 15: Final Verification

**Step 1: Run full test suite**

Run: `mix test --trace`
Expected: All tests pass

**Step 2: Compile with warnings-as-errors**

Run: `mix compile --warnings-as-errors`
Expected: Clean compilation

**Step 3: Verify nix flake builds**

Run: `nix build`
Expected: Release builds successfully

**Step 4: Manual smoke test**

1. Launch dev PostgreSQL
2. Start pgtune pointing at it
3. Verify metrics collection works
4. Verify detection fires on synthetic degradation
5. Verify optimization suggests a config
