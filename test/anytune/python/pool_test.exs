defmodule Anytune.Python.PoolTest do
  use ExUnit.Case

  alias Anytune.Python.Pool

  @tag :python
  test "pool starts workers and dispatches ping" do
    {:ok, pool} = Pool.start_link(size: 2)
    assert {:ok, %{"status" => "pong"}} = Pool.call(pool, "ping", %{})
    Pool.stop(pool)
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

    Pool.stop(pool)
  end

  @tag :python
  test "pool returns error for unknown commands" do
    {:ok, pool} = Pool.start_link(size: 1)
    assert {:error, _} = Pool.call(pool, "nonexistent", %{})
    Pool.stop(pool)
  end

  @tag :python
  test "checkout returns :pool_timeout when no worker becomes available in time" do
    {:ok, pool} = Pool.start_link(size: 1)

    # Warm the worker so the first ping pays the Python startup cost,
    # leaving the actual contention test deterministic.
    {:ok, _} = Pool.call(pool, "ping", %{})

    parent = self()

    blocker =
      spawn(fn ->
        NimblePool.checkout!(
          pool,
          :checkout,
          fn _from, _worker_pid ->
            send(parent, :holding)

            receive do
              :release -> {:ok, :ok}
            end
          end,
          10_000
        )
      end)

    assert_receive :holding, 5_000

    # Blocker holds the single worker; a new caller with a tiny timeout
    # should fail with :pool_timeout instead of being dispatched onto
    # the busy worker (which is what the old random-dispatch pool did).
    assert {:error, :pool_timeout} = Pool.call(pool, "ping", %{}, 100)

    send(blocker, :release)
    Pool.stop(pool)
  end

  @tag :python
  test "lazy workers start on first checkout" do
    {:ok, pool} = Pool.start_link(size: 1, lazy: true)
    assert {:ok, %{"status" => "pong"}} = Pool.call(pool, "ping", %{})
    Pool.stop(pool)
  end
end
