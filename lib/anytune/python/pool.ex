defmodule Anytune.Python.Pool do
  @moduledoc """
  Supervisor that manages a pool of `Anytune.Python.Worker` processes.

  Workers are started eagerly on pool init and restarted individually
  on crash (`:one_for_one`). Requests are dispatched to a random worker.
  """

  use Supervisor

  @doc """
  Starts the worker pool.

  ## Options

    * `:name` - Process registration name. Default `Anytune.Python.Pool`.
    * `:size` - Number of Python workers to start. Default `2`.
  """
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

  @doc """
  Sends a command to a random worker in the pool.

  Returns `{:ok, result_map}` or `{:error, reason}`.
  """
  def call(pool, command, payload, timeout \\ 30_000) do
    workers = Supervisor.which_children(pool)

    case workers do
      [] ->
        {:error, :no_workers}

      children ->
        {_id, pid, _type, _modules} = Enum.random(children)
        Anytune.Python.Worker.call(pid, command, payload, timeout)
    end
  end
end
