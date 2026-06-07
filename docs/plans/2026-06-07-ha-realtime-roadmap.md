# Anytune Real-Time + High-Availability Roadmap

**Status:** Proposed
**Date:** 2026-06-07
**Scope:** Harden Anytune from a single-node, in-memory analytical library into something that can run real-time detection on a highly-available system, and define a concrete way to test that claim against real HA software.

---

## 0. Architectural direction (decided 2026-06-07)

**Anytune stays a library. It does not become a service. The *domain tuner* (e.g. pgtune) is the service that embeds it.**

This decision shapes everything below, so it comes first. Anytune is currently one library that fuses two parts with opposite deployment gravity: a fast, dependency-light detection core that *wants* to be co-located (a library), and a heavy, Python-bound ML half that *wants* to be out-of-process (a service/worker). The fix is to split the package along that seam, not to servicify the whole thing.

**Target package layout:**

- **`anytune_core`** — pure Elixir: CUSUM, seasonal baseline, Datalox rule evaluation, the fact store, the `Anytune.Store` behaviour. **No Python, no erlexec.** Trivially embeddable in any Elixir app; this is the genuinely reusable, dependency-light library. The hot path lives here and never leaves the BEAM.
- **`anytune_ml`** — the heavy ML (Prophet, E-Divisive, USL, BayesOpt). An **optional** dependency. Instead of erlexec-spawning Python inside every host, it talks to an **out-of-process** Python worker over a socket/gRPC. Deploy the ML service once; many `anytune_core` clients share it. The Python deployment burden stops being transitive — apps that only need detection never inherit a venv.

**Consequence for HA:** the "learning brain" and the Python runtime move *out* of every consumer process. M1 (durability) and M3 (distribution) get dramatically simpler — there's one ML/state tier to make HA, with thin cores as clients, instead of N un-coordinated brains smeared across host replicas.

**And:** because `anytune_ml` is now a clean boundary behind a behaviour, we *will eventually be able to* **incrementally replace Python internals with Elixir** without touching any consumer (see Track P). **But that replacement is deferred until much later** — first we confirm, with the existing Python implementations, that autotuning actually works end-to-end (experiment E6). Python is the reference implementation; we don't port it until the approach is proven. The split and the behaviour seam are done early so the eventual port is a drop-in; the porting itself waits.

---

## 1. Where we are today

Anytune already does the hard *analytical* part well. The gaps are all about **durability, distribution, and load behavior** — not the math.

### Already real-time ✅
- **Pure-Elixir detection** is O(1) per metric and never calls Python:
  - CUSUM — `lib/anytune/detection/cusum.ex:91`
  - Seasonal baseline (Welford online variance) — `lib/anytune/detection/seasonal_baseline.ex:74`
- **Backpressure** on heavy ML via NimblePool blocking checkout — `lib/anytune/python/pool.ex` (test: `test/anytune/python/pool_test.exs:14`).
- **Python crash isolation** — erlexec `:monitor` + `:DOWN` handler fails in-flight requests and the pool auto-restarts — `lib/anytune/python/worker.ex:106`.
- Heavy ML (Prophet, E-Divisive, USL, BayesOpt) is deliberately off the hot path (60s timeouts, hourly/daily cadence).

### Gaps for real-time + HA ❌
| # | Gap | Evidence |
|---|-----|----------|
| G1 | **No state persistence.** CUSUM/seasonal baselines + Datalox facts live in GenServer memory. Restart = relearn from scratch. Config is in node-local `:persistent_term`. | `lib/anytune.ex:64`, `detection/server.ex:53`, `fact_store.ex:95` |
| G2 | **No clustering / failover.** Zero references to `node`/`cluster`/`net_kernel`. Single node = SPOF. | (absence) |
| G3 | **Unbounded blocking ingest.** `Detection.Server.ingest/2` is a `GenServer.call` with no queue limit or load-shedding. | `detection/server.ex:46` |
| G4 | **Weak intra-instance supervision.** `:one_for_one` between Detection and FactStore — Detection keeps writing to a dead FactStore. | `lib/anytune/supervisor.ex` |
| G5 | **No Python worker liveness check.** A *hung* (not crashed) worker stays in the pool invisibly. | `python/worker.ex` |
| G6 | **No performance budgets.** No ingest-latency SLO, no load tests; Datalox assertion latency is unmeasured (most likely real-time bottleneck). | `test/` |

---

## 2. Roadmap

Milestones MA + M0–M3 are ordered by dependency; **Track P** (Python→Elixir replacement) runs in parallel once MA lands. Each item maps to a gap above (§1) or to the architectural direction (§0). Treat MA/M0/M1 as prerequisites for any honest HA claim.

### MA — Split the package (architectural prerequisite)
*Goal: realize the §0 decision so every later milestone targets the right tier.*

- **MA.1** Carve `anytune_core` out of the current `lib/`: detection (`cusum.ex`, `seasonal_baseline.ex`, `detection/server.ex`), `fact_store.ex`, Datalox rules, and the `Anytune.Store` behaviour (introduced in M1). Zero Python/erlexec deps in this package.
- **MA.2** Move the Python pool + workers (`python/pool.ex`, `python/worker.ex`) and all ML call sites (`anytune.ex` Prophet/E-Divisive/USL, `optimizer.ex`) into `anytune_ml` as an **optional** dependency.
- **MA.3** Define the seam as a behaviour — `Anytune.ML` with callbacks `forecast/2`, `changepoints/2`, `usl_fit/2`, `optimize/2` — so `anytune_core` depends on the *behaviour*, not on Python. Default impl: `Anytune.ML.None` (returns `{:error, :ml_unavailable}`) so core works standalone.
- **MA.4** Replace the in-process erlexec transport with an **out-of-process** client: `anytune_ml` talks to a standalone Python worker service over a UNIX socket / gRPC. Keep the NimblePool checkout semantics, but pool *connections* to the shared service rather than spawning interpreters per host. (The existing erlexec path stays as a `:embedded` fallback for single-node/dev.)
- **MA.5** Update the pgtune design to consume `anytune_core` directly and point `anytune_ml` at a deployed ML service (or embedded mode in dev).

**Exit criteria:** a host app can depend on `anytune_core` alone, run detection + rules, and ship a release with **no Python in it**. Adding `anytune_ml` + an ML service endpoint enables forecasting/optimization with no code change in the host.

### M0 — Make it measurable (prereq for everything)
*Goal: know the actual hot-path latency before optimizing it.*

- **M0.1 (G6)** Add a `Benchee` benchmark for `Anytune.ingest/2` across metric cardinality (1, 10, 100, 1k metrics/call) and Datalox fact-set sizes (1k, 100k, 1M facts). Report p50/p95/p99.
- **M0.2 (G6)** Add a sustained-load test: drive N metrics/sec for M minutes, record queue depth on `Detection.Server` (`Process.info(pid, :message_queue_len)`) and GC pauses.
- **M0.3 (G6)** Emit `:telemetry` events on ingest start/stop and Python pool checkout/checkin so the test harness (§4) can scrape them.

**Exit criteria:** a documented ingest-latency SLO (proposal: **p99 < 10 ms** at target cardinality) and a reproducible load script.

### M1 — Durability (G1)
*Goal: survive a process/node restart without losing learned baselines.*

- **M1.1** Add a pluggable `Anytune.Store` behaviour with a default in-memory impl and a **CubDB** (or RocksDB) persistent impl. Persist:
  - CUSUM detector state (mean, std, accumulators) per metric
  - Seasonal baseline (mean, m2, n) per `{dow, hour, metric}`
  - Datalox fact log (append-only, replay on boot)
- **M1.2** Snapshot on interval + write-ahead the fact log; recover state in `Detection.Server.init/1` and `FactStore.init/1`.
- **M1.3** Move per-instance config off `:persistent_term` into the supervised, recoverable store so a restarted instance rehydrates identically.

**Exit criteria:** kill -9 the BEAM mid-workload; on restart, baselines and facts match pre-crash within one sample interval. A node restart no longer triggers a relearn window.

### M2 — Load behavior & supervision (G3, G4, G5)
*Goal: predictable degradation under overload, no silent stalls.*

- **M2.1 (G3)** Make ingest non-blocking with a **bounded** queue. Options: `GenStage`/`Broadway` ingest stage, or an explicit bounded mailbox with a shedding policy (`drop_newest` | `drop_oldest` | `block_with_timeout`). Surface a `{:error, :overloaded}` to callers rather than unbounded buildup.
- **M2.2 (G4)** Change the per-instance supervisor so FactStore is a dependency of Detection: use `:rest_for_one` (FactStore → Detection → Pool) so a FactStore crash restarts Detection too. — `lib/anytune/supervisor.ex`
- **M2.3 (G5)** Add a Python worker heartbeat: periodic `ping` with a deadline; evict and replace workers that miss it. Track per-worker last-response time in pool state. — `python/pool.ex`, `python/worker.ex`
- **M2.4 (G3)** Add a circuit breaker around the Python pool (e.g. `:fuse`): when ML calls time out repeatedly, fail fast and let pure-Elixir detection continue.

**Exit criteria:** under 10× target ingest rate, the system sheds load and keeps p99 detection latency within SLO; a hung Python worker is evicted within one heartbeat interval.

### M3 — Distribution & failover (G2)
*Goal: no single point of failure; survive node loss.*

- **M3.1** Cluster the BEAM (`libcluster`) and register tuner instances via a global/`:via` registry (`Horde.Registry` + `Horde.DynamicSupervisor`) so an instance restarts on a surviving node.
- **M3.2** Choose a state-replication strategy for baselines/facts:
  - **Active/standby (simpler):** persist to a shared/replicated store (the durable store from M1 backed by replicated storage); standby rehydrates on takeover.
  - **Active/active (harder):** CRDT-replicated baselines (`DeltaCrdt`) + a single writer for config decisions via leader election.
  - *Recommendation: ship active/standby first.*
- **M3.3** Leader election for the *actuation* decision (only one node may apply a config change to the tuned target) — `:global` lock or Horde singleton.

**Exit criteria:** kill the node running a tuner; a standby resumes detection within the failover budget (proposal: **< 5 s**) with baselines intact and at most one missed sample window.

### Track P — incrementally replace Python with Elixir (DEFERRED — do not start yet)
*Goal: shrink the Python surface algorithm-by-algorithm behind the `Anytune.ML` behaviour (MA.3), with zero consumer impact. Each port is independently shippable and A/B-comparable against the Python implementation before cutover.*

> **⏸ Explicitly deferred until much later.** Do not begin Track P until we have **confirmed end-to-end that autotuning actually works using the existing Python implementations** — i.e. experiment **E6 (closed-loop tuning)** passes on the §4 harness and we trust the recommendations it produces. Rewriting the ML in Elixir before the approach is proven would be optimizing something we haven't validated. Python is the reference implementation; we keep it until the autotuning loop earns the right to be ported. The package split (MA) and the `Anytune.ML` behaviour seam are still done early — they cost little and make the *eventual* port a drop-in — but the actual porting (P1–P4) waits. Treat the effort estimates and ordering below as a plan-on-the-shelf, not current work.

Feasibility was checked against the current Elixir numerical stack — Nx (`Nx.LinAlg.cholesky`/`solve`/`lstsq`, `defn` autodiff), Scholar (linear/ridge/bayesian-ridge/polynomial/isotonic regression, KNN, clustering; **no Gaussian Processes**, **no high-level `curve_fit`**), EXGBoost (trees/forests), Polaris (optimizers), Explorer (dataframes). You build the algorithms on these primitives rather than importing them.

Ordered easiest→hardest (do the easy wins first — they delete most of the Python surface):

- **P1 — USL (easy, ~1 day).** 3-parameter nonlinear least squares: `X(N) = λN / (1 + α(N−1) + βN(N−1))`. Implement the residual in `defn`, take the Jacobian via `Nx.Defn.grad`, run a few Gauss-Newton / Levenberg-Marquardt steps. No GP, no Scholar gap. Validate against existing USL test data (mind the negative-R² fitting caveat already noted in project memory).
- **P2 — E-Divisive (medium, ~3–5 days).** Pure Nx: pairwise Euclidean distances, energy/divergence statistic, divisive hierarchical search, permutation test for significance. The permutation test is the cost and is embarrassingly parallel (Nx batching or `Task.async_stream`). Watch the O(n²) distance matrix on long series — fine for the hundreds-to-low-thousands points typical here; use a streaming/approximate variant only if histories get very long.
- **P3 — BayesOpt (harder, ~1–3 weeks).** Two viable routes:
  - **Preferred: TPE** (Tree-structured Parzen Estimator, à la Optuna) — density-ratio estimation, no GP, far more numerically robust to implement. Best fit for low-dim config tuning.
  - **Alt: RF-surrogate** via EXGBoost (skopt supports forest-based BO) — sidesteps GP Cholesky fragility.
  - **Last resort: GP from scratch** on `Nx.LinAlg.cholesky` + `solve` + Polaris for kernel-hyperparameter fitting + closed-form EI. Doable (~150 lines) but you inherit the numerical-robustness work (jitter, ill-conditioning) that skopt/GPyTorch hardened over years. Only if TPE/RF prove insufficient.
- **P4 — Prophet (hardest, decide last).** The genuine holdout: a Bayesian structural time-series model fit via Stan — expensive to reimplement faithfully. Likely **don't** port Prophet itself; instead evaluate whether a lighter Elixir forecaster (STL decomposition + trend/seasonal model, or a small state-space model in Nx) is sufficient for baseline forecasting. Keep Python Prophet as an `anytune_ml` backend until/unless the substitute proves out.

**Payoff:** after P1–P3, Python is reduced to forecasting only. If P4's substitute proves out, `anytune_ml` becomes **pure BEAM** — no venv, no out-of-process service, no Python supervision/pooling/heartbeat (M2.3) — collapsing most of the HA complexity in M1–M3.

**Exit criteria (per algorithm):** the Elixir impl matches the Python impl within an agreed tolerance on the shared test fixtures, and runs as the default `Anytune.ML` backend with the Python path retained as fallback for one release.

---

## 3. Recommended candidate to tune in HA: **PostgreSQL**

PostgreSQL is the right first target, for reasons specific to this codebase:

1. **The algorithms already exist for it.** `pgtune` (Python, at `/Users/samrose/pgtune`) is the source of Anytune's analytics, and `docs/plans/2026-02-10-pgtune-design.md` already describes rebuilding pgtune on top of Anytune. Tuning Postgres exercises the real intended path, not a toy.
2. **Clear, safe-ish tunables with measurable effect:** `shared_buffers`, `work_mem`, `effective_cache_size`, `max_connections`, `random_page_cost`, autovacuum knobs. Most are `SET`/`ALTER SYSTEM` + reload — no restart for many of them.
3. **Native HA topology** to tune against: primary + streaming replicas with automated failover — exactly the "highly available system" the question is about.
4. **A trivial, repeatable workload generator** exists: `pgbench`.

**Alternatives considered:** Redis (redis-operator) — simpler but fewer meaningful tunables; Kafka — rich tunables but heavy to stand up; JVM-heap tuning — interesting but the failover story is muddier. PostgreSQL wins on alignment + signal-to-effort.

---

## 4. How to actually test it: a simple k8s HA harness

Goal: a laptop-runnable cluster that (a) provides a genuinely HA Postgres, (b) lets us inject failures, and (c) feeds live metrics into Anytune and applies its recommendations.

### 4.1 Cluster
- **kind** (Kubernetes-in-Docker), 1 control-plane + 3 workers. (minikube or k3d work equally well.)
  ```bash
  kind create cluster --name anytune-ha --config kind-3workers.yaml
  ```

### 4.2 HA PostgreSQL: **CloudNativePG (CNPG)**
CNPG is the simplest path to *real* Postgres HA on k8s: a `Cluster` CR gives you a primary + N replicas with automatic failover, plus a `-rw` (read-write, follows primary) and `-ro` Service. That `-rw` Service is the magic — it survives failover transparently.

```yaml
# pg-cluster.yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata: { name: pg-ha }
spec:
  instances: 3                      # 1 primary + 2 replicas
  storage: { size: 1Gi }
  postgresql:
    parameters:                     # <-- the surface Anytune tunes
      shared_buffers: "128MB"
      work_mem: "4MB"
      max_connections: "100"
      effective_cache_size: "512MB"
```
```bash
kubectl apply -f https://raw.githubusercontent.com/cloudnative-pg/cloudnative-pg/release-1.24/releases/cnpg-1.24.0.yaml
kubectl apply -f pg-cluster.yaml
```
Why CNPG over the alternatives: failover is built in and observable via CR status; tunables are first-class `spec.postgresql.parameters` (Anytune can `kubectl patch` them and CNPG performs a rolling, failover-safe apply); metrics are exposed Prometheus-style out of the box. (Patroni/Stolon also work but are more moving parts; bare StatefulSet has no real failover.)

### 4.3 Workload
- `pgbench` as a k8s `Deployment`/`Job` pointed at the `pg-ha-rw` Service, with a variable, **seasonal** load profile (cron-driven TPS changes) so the seasonal baseline and CUSUM both have something to detect.

### 4.4 Anytune in the loop
Run Anytune (or the pgtune-on-anytune app) as a Deployment in-cluster:
1. **Collect:** poll `pg_stat_*` / `pg_stat_statements` (or scrape CNPG's Prometheus metrics) every interval → `Anytune.ingest(:pg, metrics)`.
2. **Detect:** CUSUM + seasonal fire immediately; Datalox rules derive recommendations.
3. **Actuate (guarded):** apply recommendations by `kubectl patch cluster/pg-ha` — but gated behind M3.3 leader election so only one Anytune replica writes.
4. **Observe:** export Anytune's `:telemetry` (M0.3) to Prometheus + Grafana to watch detection latency, queue depth, and recommendations vs. actual workload shifts.

### 4.5 The HA experiments (this is the actual test)
Run these against the live harness and assert on the M-milestone exit criteria:

| Experiment | How | What it validates |
|---|---|---|
| **E1 — Primary failover** | `kubectl delete pod pg-ha-1` (the primary) | Anytune keeps ingesting through the `-rw` Service blip; CUSUM doesn't false-positive on the failover transient (or flags it correctly). |
| **E2 — Anytune node loss** | Delete the node/pod running the active Anytune tuner | M3: a standby resumes detection within the failover budget with baselines intact (M1). |
| **E3 — Restart durability** | Restart the Anytune pod mid-workload | M1: baselines/facts rehydrate; no relearn window. |
| **E4 — Overload** | Spike pgbench to 10× clients | M2: ingest sheds load, p99 detection latency holds SLO, ML circuit breaker trips without killing detection. |
| **E5 — Python worker hang** | Inject a `sleep`-forever into the Python worker | M2.3: hung worker evicted within one heartbeat; pool recovers. |
| **E6 — Closed-loop tuning** | Let it run a seasonal cycle | End-to-end: a recommended `work_mem`/`shared_buffers` change is applied via CNPG rolling update and improves a target metric (e.g. p95 query latency) without an availability dip. |

### 4.6 Chaos (optional, stronger signal)
Add **chaos-mesh** or **litmus** to randomize pod kills / network partitions and run E1–E5 continuously, asserting the SLOs hold across many failovers rather than one.

---

## 5. Suggested sequencing

```
MA (split pkg) ─► M0 (measure) ─► M1 (durable) ─► M2 (load + supervision) ─► M3 (distribute)
     │                │               │                   │                       │
     │              E0 baseline     E3 durability      E4,E5 overload/hang    E1,E2 failover
     │              (latency SLO)                                             E6 closed-loop
     │
     ⋮  (deferred — gated on E6)
     └┄┄►  Track P (Python→Elixir): P1 USL ┄► P2 E-Divisive ┄► P3 BayesOpt(TPE) ┄► P4 Prophet?
           ONLY after E6 confirms autotuning works with Python. Plan-on-the-shelf until then.
```

MA comes first — it defines the package seam every later milestone targets. Build the §4 harness during M0 (you need a real workload to benchmark against anyway), then each HA milestone "graduates" by passing its experiments on that harness. **Track P does not start with the others** — it is deferred until experiment **E6 (closed-loop tuning)** proves the autotuning approach actually works on the existing Python implementations. MA and the `Anytune.ML` seam are still done early (cheap, and they make the eventual port a drop-in), but P1–P4 wait. Only after M3 + E1/E2/E6 pass is the "real-time on a highly-available system" claim actually earned — and only then does replacing Python become worth doing.

---

## 6. Open questions
- Ingest SLO target: is **p99 < 10 ms** the right bar, or is the use case fine with 100 ms?
- Failover budget: **< 5 s** standby takeover — acceptable, or does actuation need stricter?
- Active/standby vs active/active replication for M3 — start simple (standby) unless multi-region is a near-term requirement.
- Does actuation belong in Anytune at all, or only in pgtune (Anytune stays advisory, pgtune owns the `kubectl patch`)? Current design leans pgtune-owns-actuation; this roadmap assumes that split. **(Consistent with §0: Anytune is the library, the domain tuner is the service that actuates.)**
- ML transport for MA.4 — UNIX socket vs gRPC vs a small HTTP/JSON service? gRPC gives schemas + streaming; a socket is simpler for single-host. Decide alongside whether the ML service is per-cluster or per-tuner.
- Track P cutover policy — how long to keep the Python fallback per ported algorithm, and what tolerance counts as "matches Python" on the shared fixtures?
- Does `anytune_ml` keep an `:embedded` (in-process erlexec) mode for dev/single-node, or is out-of-process the only supported path? (Leaning: keep embedded for dev ergonomics, out-of-process for prod.)
