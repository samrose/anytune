defmodule Anytune.Python.ForecastTest do
  use ExUnit.Case

  @tag :python
  test "forecast returns predictions for sufficient data" do
    {:ok, worker} = Anytune.Python.Worker.start_link([])

    # Generate 48 hourly data points (enough for Prophet's minimum of 24)
    base = ~N[2024-01-01 00:00:00]

    timestamps =
      for i <- 0..47 do
        NaiveDateTime.add(base, i * 3600)
        |> NaiveDateTime.to_iso8601()
      end

    values = for _ <- 0..47, do: 1000.0 + :rand.uniform() * 100

    payload = %{
      "timestamps" => timestamps,
      "values" => values,
      "periods" => 6,
      "freq" => "h",
      "metric" => "tps"
    }

    result = Anytune.Python.Worker.call(worker, "forecast", payload, 60_000)

    case result do
      {:ok, %{"forecast" => forecast}} ->
        assert is_list(forecast)
        assert length(forecast) == 6

        Enum.each(forecast, fn row ->
          assert is_binary(row["ds"])
          assert is_float(row["yhat"])
          assert is_float(row["yhat_lower"])
          assert is_float(row["yhat_upper"])
        end)

      {:ok, %{"error" => "prophet not installed"}} ->
        # Prophet may not be installed in CI; skip gracefully
        :ok
    end

    GenServer.stop(worker)
  end

  @tag :python
  test "forecast rejects insufficient data" do
    {:ok, worker} = Anytune.Python.Worker.start_link([])

    payload = %{
      "timestamps" => ["2024-01-01T00:00:00", "2024-01-01T01:00:00"],
      "values" => [100.0, 110.0],
      "periods" => 6,
      "freq" => "h",
      "metric" => "tps"
    }

    # Python worker returns validation errors in the result payload
    assert {:ok, %{"error" => "insufficient data (need at least 24 data points)"}} =
             Anytune.Python.Worker.call(worker, "forecast", payload, 60_000)

    GenServer.stop(worker)
  end
end
