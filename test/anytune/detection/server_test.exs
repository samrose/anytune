defmodule Anytune.Detection.ServerTest do
  use ExUnit.Case

  alias Anytune.Detection.Server
  alias Anytune.FactStore

  setup do
    store_name = :"store_#{:erlang.unique_integer([:positive])}"
    {:ok, _store} = FactStore.start_link(name: store_name)

    metrics = [
      %Anytune.MetricDef{
        name: "tps",
        degradation_direction: :decrease,
        cusum_threshold: 4.0,
        cusum_drift: 0.5
      }
    ]

    server_name = :"server_#{:erlang.unique_integer([:positive])}"

    {:ok, _server} =
      Server.start_link(
        name: server_name,
        fact_store: store_name,
        metric_definitions: metrics
      )

    %{server: server_name, store: store_name}
  end

  test "ingest records metric values as facts", %{server: server, store: store} do
    Server.ingest(server, %{"tps" => 1200.0})
    results = FactStore.query(store, {:metric_value, [:_, :_]})
    assert length(results) == 1
    assert {:metric_value, ["tps", 1200.0]} in results
  end

  test "ingest initializes CUSUM from first N samples without triggering", %{server: server, store: store} do
    # Feed 10 baseline values
    for _ <- 1..10 do
      Server.ingest(server, %{"tps" => 1000.0})
    end

    # No degradation expected during baseline
    results = FactStore.query(store, {:cusum_degradation, [:_, :_]})
    assert results == []
  end

  test "ingest detects degradation after baseline", %{server: server, store: store} do
    # Feed baseline
    for _ <- 1..20 do
      Server.ingest(server, %{"tps" => 1000.0})
    end

    # Feed degraded values
    for _ <- 1..30 do
      Server.ingest(server, %{"tps" => 800.0})
    end

    results = FactStore.query(store, {:cusum_degradation, [:_, :_]})
    assert length(results) > 0
  end
end
