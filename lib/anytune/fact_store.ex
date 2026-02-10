defmodule Anytune.FactStore do
  @moduledoc """
  Manages the Datalox database instance for Anytune.

  Handles fact assertion/retraction, rule loading, and query API.
  Loads shipped detection rules from `priv/rules/detection.dl` on startup,
  plus any user-provided rule files.
  """

  use GenServer
  require Logger

  # Client API

  @doc """
  Starts the FactStore GenServer.

  ## Options

    * `:name` - Process registration name. Default `Anytune.FactStore`.
    * `:rules` - List of paths to additional `.dl` rule files. Default `[]`.
  """
  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Asserts a fact into the Datalox database.

  ## Examples

      FactStore.assert_fact(store, {:cusum_degradation, ["tps", 4.2]})
  """
  def assert_fact(store, fact) do
    GenServer.call(store, {:assert, fact})
  end

  @doc """
  Retracts a fact from the Datalox database.

  ## Examples

      FactStore.retract_fact(store, {:cusum_degradation, ["tps", 4.2]})
  """
  def retract_fact(store, fact) do
    GenServer.call(store, {:retract, fact})
  end

  @doc """
  Queries facts matching a pattern. Use `:_` as wildcard.

  Returns a deduplicated list of matching facts.

  ## Examples

      FactStore.query(store, {:cusum_degradation, ["tps", :_]})
      #=> [{:cusum_degradation, ["tps", 4.2]}]
  """
  def query(store, pattern) do
    GenServer.call(store, {:query, pattern})
  end

  @doc """
  Atomically replaces all facts for a predicate with new facts.

  Retracts all existing facts matching `{predicate, List.duplicate(:_, arity)}`
  then asserts the new facts.

  ## Examples

      FactStore.replace_facts(store, :metric_value, 2, [
        {:metric_value, ["tps", 1200]},
        {:metric_value, ["latency", 45]}
      ])
  """
  def replace_facts(store, predicate, arity, new_facts) do
    GenServer.call(store, {:replace, predicate, arity, new_facts})
  end

  @doc """
  Loads additional rules from a `.dl` file at runtime.

  ## Examples

      FactStore.load_rules_file(store, "priv/rules/custom.dl")
  """
  def load_rules_file(store, path) do
    GenServer.call(store, {:load_rules_file, path})
  end

  # Server

  @impl true
  def init(opts) do
    db_name = :"anytune_db_#{:erlang.unique_integer([:positive])}"
    {:ok, db} = Datalox.new(name: db_name)

    # Load shipped rules then user rules
    rule_paths = Keyword.get(opts, :rules, [])

    shipped_path = shipped_rules_path()

    if shipped_path && File.exists?(shipped_path) do
      case Datalox.load_file(db, shipped_path) do
        :ok -> :ok
        {:error, reason} -> Logger.warning("Failed to load shipped rules: #{inspect(reason)}")
      end
    end

    Enum.each(rule_paths, fn path ->
      if File.exists?(path) do
        case Datalox.load_file(db, path) do
          :ok -> :ok
          {:error, reason} -> Logger.warning("Failed to load #{path}: #{inspect(reason)}")
        end
      else
        Logger.warning("Rules file not found: #{path}")
      end
    end)

    {:ok, %{db: db}}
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
    {:reply, :ok, state}
  end

  @impl true
  def handle_call({:load_rules_file, path}, _from, state) do
    case Datalox.load_file(state.db, path) do
      :ok -> {:reply, :ok, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  defp shipped_rules_path do
    case :code.priv_dir(:anytune) do
      {:error, _} ->
        path = Path.join(File.cwd!(), "priv/rules/detection.dl")
        if File.exists?(path), do: path

      priv_dir ->
        path = Path.join(to_string(priv_dir), "rules/detection.dl")
        if File.exists?(path), do: path
    end
  end
end
