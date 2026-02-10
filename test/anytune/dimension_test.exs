defmodule Anytune.DimensionTest do
  use ExUnit.Case, async: true

  alias Anytune.Dimension

  test "creates a float dimension" do
    dim = %Dimension{name: "shared_buffers_mb", type: :float, low: 512.0, high: 4096.0}
    assert dim.name == "shared_buffers_mb"
    assert dim.type == :float
  end

  test "creates an integer dimension with log-uniform prior" do
    dim = %Dimension{name: "work_mem_mb", type: :integer, low: 4, high: 512, prior: :log_uniform}
    assert dim.prior == :log_uniform
  end

  test "creates a categorical dimension" do
    dim = %Dimension{name: "enable_idx", type: :categorical, choices: [0, 1]}
    assert dim.choices == [0, 1]
  end
end
