defmodule Anytune.Python.WorkerTest do
  use ExUnit.Case

  alias Anytune.Python.Worker

  @tag :python
  test "ping returns pong" do
    {:ok, worker} = Worker.start_link([])
    assert {:ok, %{"status" => "pong"}} = Worker.call(worker, "ping", %{})
    GenServer.stop(worker)
  end

  @tag :python
  test "unknown command returns error" do
    {:ok, worker} = Worker.start_link([])
    assert {:error, _} = Worker.call(worker, "nonexistent", %{})
    GenServer.stop(worker)
  end
end
