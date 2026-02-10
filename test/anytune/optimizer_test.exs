defmodule Anytune.OptimizerTest do
  use ExUnit.Case

  alias Anytune.Optimizer

  @tag :python
  test "optimize returns a config using the tunable's score function" do
    pool_name = :"pool_#{:erlang.unique_integer([:positive])}"
    {:ok, _pool} = Anytune.Python.Pool.start_link(name: pool_name, size: 1)

    {:ok, result} =
      Optimizer.optimize(
        pool_name,
        Anytune.TestTunable,
        n_iterations: 5
      )

    assert is_map(result)
    assert Map.has_key?(result, "knob_a")
  end
end
