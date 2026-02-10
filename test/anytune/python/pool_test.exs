defmodule Anytune.Python.PoolTest do
  use ExUnit.Case

  alias Anytune.Python.Pool

  @tag :python
  test "pool starts workers and dispatches ping" do
    {:ok, pool} = Pool.start_link(size: 2)
    assert {:ok, %{"status" => "pong"}} = Pool.call(pool, "ping", %{})
    Supervisor.stop(pool)
  end

  @tag :python
  test "pool handles concurrent requests" do
    {:ok, pool} = Pool.start_link(size: 2)

    tasks =
      for _ <- 1..5 do
        Task.async(fn -> Pool.call(pool, "ping", %{}) end)
      end

    results = Task.await_many(tasks, 10_000)

    assert Enum.all?(results, fn
      {:ok, %{"status" => "pong"}} -> true
      _ -> false
    end)

    Supervisor.stop(pool)
  end

  @tag :python
  test "pool returns error for unknown commands" do
    {:ok, pool} = Pool.start_link(size: 1)
    assert {:error, _} = Pool.call(pool, "nonexistent", %{})
    Supervisor.stop(pool)
  end
end
