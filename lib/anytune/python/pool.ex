defmodule Anytune.Python.Pool do
  @moduledoc """
  Pool of long-lived Python worker processes, backed by `NimblePool`.

  Each pool resource is an `Anytune.Python.Worker` GenServer that owns
  one OS Python process via erlexec. Callers check out a worker via
  `call/4`; checkout blocks until a worker is free, which gives proper
  backpressure and prevents the random-dispatch head-of-line blocking
  the previous Supervisor-based pool suffered from.
  """

  @behaviour NimblePool

  alias Anytune.Python.Worker

  @doc """
  Starts the pool.

  ## Options

    * `:name` - Process registration name. Default `Anytune.Python.Pool`.
    * `:size` - Number of Python workers. Default `2`.
    * `:lazy` - When `true`, workers start on first checkout instead of
      eagerly at pool start. Default `false`.
  """
  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    size = Keyword.get(opts, :size, 2)
    lazy = Keyword.get(opts, :lazy, false)

    NimblePool.start_link(
      worker: {__MODULE__, []},
      pool_size: size,
      lazy: lazy,
      name: name
    )
  end

  @doc false
  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :name, __MODULE__),
      start: {__MODULE__, :start_link, [opts]},
      type: :worker
    }
  end

  @doc """
  Stops the pool and all its workers.
  """
  def stop(pool, reason \\ :normal, timeout \\ 5_000) do
    NimblePool.stop(pool, reason, timeout)
  end

  @doc """
  Checks out a worker, sends `command` with `payload`, and returns the
  response. Blocks until a worker is free.

  `timeout` bounds both the checkout wait and the per-call operation
  on the Python side.

  Returns `{:ok, result_map}`, `{:error, reason}`, or `{:error, :pool_timeout}`
  if no worker becomes free in time.
  """
  def call(pool, command, payload, timeout \\ 30_000) do
    NimblePool.checkout!(
      pool,
      :checkout,
      fn _from, worker_pid ->
        result = Worker.call(worker_pid, command, payload, timeout)
        {result, :ok}
      end,
      timeout
    )
  catch
    :exit, {:timeout, _} -> {:error, :pool_timeout}
  end

  # ============ NimblePool callbacks ============

  @impl NimblePool
  def init_worker(pool_state) do
    {:ok, pid} = Worker.start_link([])
    {:ok, pid, pool_state}
  end

  @impl NimblePool
  def handle_checkout(:checkout, _from, worker_pid, pool_state) do
    {:ok, worker_pid, worker_pid, pool_state}
  end

  @impl NimblePool
  def handle_checkin(_client_state, _from, worker_pid, pool_state) do
    {:ok, worker_pid, pool_state}
  end

  @impl NimblePool
  def terminate_worker(_reason, worker_pid, pool_state) do
    if Process.alive?(worker_pid) do
      try do
        GenServer.stop(worker_pid, :shutdown, 1_000)
      catch
        :exit, _ -> :ok
      end
    end

    {:ok, pool_state}
  end
end
