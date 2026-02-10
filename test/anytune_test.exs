defmodule AnytuneTest do
  use ExUnit.Case

  @tag :python
  test "full lifecycle: start, ingest, query, optimize" do
    name = :"anytune_#{:erlang.unique_integer([:positive])}"

    {:ok, _pid} =
      Anytune.start_link(
        name: name,
        tunable: Anytune.TestTunable,
        python_pool: [size: 1]
      )

    # Ingest baseline
    for _ <- 1..20 do
      Anytune.ingest(name, %{"tps" => 1000.0})
    end

    # Query - no degradation yet
    assert Anytune.query(name, {:cusum_degradation, [:_, :_]}) == []

    # Ingest degraded values
    for _ <- 1..30 do
      Anytune.ingest(name, %{"tps" => 700.0})
    end

    # Should now have degradation
    results = Anytune.query(name, {:cusum_degradation, [:_, :_]})
    assert length(results) > 0

    # Optimize
    {:ok, config} = Anytune.optimize(name)
    assert is_map(config)
    assert Map.has_key?(config, "knob_a")
  end

  @tag :python
  test "edivisive detects change points in a shifted series" do
    name = :"anytune_ed_#{:erlang.unique_integer([:positive])}"

    {:ok, _pid} =
      Anytune.start_link(
        name: name,
        tunable: Anytune.TestTunable,
        python_pool: [size: 1]
      )

    # Create a series with a clear shift at the midpoint
    stable_high = List.duplicate(100.0, 50)
    stable_low = List.duplicate(50.0, 50)
    values = stable_high ++ stable_low

    {:ok, result} = Anytune.edivisive(name, "tps", values)
    assert is_list(result["change_points"])
  end

  @tag :python
  test "usl fit returns model parameters" do
    name = :"anytune_usl_#{:erlang.unique_integer([:positive])}"

    {:ok, _pid} =
      Anytune.start_link(
        name: name,
        tunable: Anytune.TestTunable,
        python_pool: [size: 1]
      )

    # Generate synthetic USL-like data with high contention
    # so the curve clearly peaks and declines
    alpha = 0.3
    beta = 0.02
    concurrency = Enum.to_list(1..20)

    throughput =
      Enum.map(concurrency, fn n ->
        1000.0 * n / (1.0 + alpha * (n - 1) + beta * n * (n - 1))
      end)

    {:ok, result} =
      Anytune.usl(name, :fit, %{
        "concurrency" => concurrency,
        "throughput" => throughput
      })

    assert is_float(result["alpha"])
    assert is_float(result["beta"])
    # Just verify the fit returns parameters and samples_used
    assert result["samples_used"] == 20
  end
end
