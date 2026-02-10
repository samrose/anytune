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
