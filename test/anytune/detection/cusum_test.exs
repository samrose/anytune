defmodule Anytune.Detection.CUSUMTest do
  use ExUnit.Case, async: true

  alias Anytune.Detection.CUSUM

  test "new/2 creates a detector with threshold and drift" do
    detector = CUSUM.new(4.0, 0.5)
    assert detector.threshold == 4.0
    assert detector.drift == 0.5
    assert detector.mean == 0.0
    assert detector.std == 1.0
  end

  test "initialize/2 sets baseline from values" do
    detector = CUSUM.new(4.0, 0.5)
    detector = CUSUM.initialize(detector, [100.0, 102.0, 98.0, 101.0, 99.0])
    assert_in_delta detector.mean, 100.0, 0.1
    assert detector.std > 0
  end

  test "update/2 returns no detection for normal values" do
    detector =
      CUSUM.new(4.0, 0.5)
      |> CUSUM.initialize([100.0, 102.0, 98.0, 101.0, 99.0])

    {_detector, result} = CUSUM.update(detector, 100.5)
    assert result.detected == false
    assert result.direction == nil
  end

  test "update/2 detects upward shift" do
    detector =
      CUSUM.new(4.0, 0.5)
      |> CUSUM.initialize([100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0])

    # Feed values that are well above mean
    {detector, _} =
      Enum.reduce(1..20, {detector, nil}, fn _, {det, _} ->
        CUSUM.update(det, 110.0)
      end)

    # After enough high values, should detect
    {_detector, result} = CUSUM.update(detector, 110.0)
    assert result.detected == true
    assert result.direction == :increase
  end

  test "update/2 detects downward shift" do
    detector =
      CUSUM.new(4.0, 0.5)
      |> CUSUM.initialize([100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0])

    {detector, _} =
      Enum.reduce(1..20, {detector, nil}, fn _, {det, _} ->
        CUSUM.update(det, 90.0)
      end)

    {_detector, result} = CUSUM.update(detector, 90.0)
    assert result.detected == true
    assert result.direction == :decrease
  end

  test "reset/1 clears accumulators" do
    detector =
      CUSUM.new(4.0, 0.5)
      |> CUSUM.initialize([100.0, 100.0, 100.0, 100.0, 100.0])

    {detector, _} = CUSUM.update(detector, 200.0)
    detector = CUSUM.reset(detector)
    assert detector.cusum_pos == 0.0
    assert detector.cusum_neg == 0.0
  end
end
