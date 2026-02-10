defmodule Anytune.TunableTest do
  use ExUnit.Case, async: true

  test "TestTunable implements all callbacks" do
    metrics = Anytune.TestTunable.metric_definitions()
    assert length(metrics) == 1
    assert hd(metrics).name == "tps"

    space = Anytune.TestTunable.parameter_space()
    assert length(space) == 1
    assert hd(space).name == "knob_a"

    score = Anytune.TestTunable.score(%{"knob_a" => 50.0})
    assert score == 1.0

    score = Anytune.TestTunable.score(%{"knob_a" => 0.0})
    assert score == 0.0
  end
end
