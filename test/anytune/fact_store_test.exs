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
