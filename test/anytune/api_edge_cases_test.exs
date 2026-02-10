defmodule Anytune.ApiEdgeCasesTest do
  use ExUnit.Case

  test "ingest ignores unknown metrics" do
    name = :"anytune_edge_#{:erlang.unique_integer([:positive])}"

    {:ok, _pid} =
      Anytune.start_link(
        name: name,
        tunable: Anytune.TestTunable,
        python_pool: [size: 1]
      )

    # Should not crash when ingesting metrics not in metric_definitions
    assert :ok = Anytune.ingest(name, %{"unknown_metric" => 42.0})
  end

  test "query returns empty list for no matches" do
    name = :"anytune_empty_#{:erlang.unique_integer([:positive])}"

    {:ok, _pid} =
      Anytune.start_link(
        name: name,
        tunable: Anytune.TestTunable,
        python_pool: [size: 1]
      )

    assert [] = Anytune.query(name, {:nonexistent_predicate, [:_]})
  end

  test "load_rules with missing file returns error" do
    name = :"anytune_rules_#{:erlang.unique_integer([:positive])}"

    {:ok, _pid} =
      Anytune.start_link(
        name: name,
        tunable: Anytune.TestTunable,
        python_pool: [size: 1]
      )

    assert {:error, _} = Anytune.load_rules(name, "/nonexistent/rules.dl")
  end
end
