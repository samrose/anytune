defmodule Anytune.Detection.ConfidenceTest do
  use ExUnit.Case, async: true

  alias Anytune.Detection.Confidence

  test "no signals yields 0.0" do
    assert Confidence.calculate(%{}) == 0.0
  end

  test "cusum degradation contributes to confidence" do
    assert Confidence.calculate(%{cusum_degradation_count: 2}) > 0.0
  end

  test "multiple signals combine" do
    score =
      Confidence.calculate(%{
        cusum_degradation_count: 1,
        otava_confirms: true,
        seasonal_unexpected: true
      })

    assert score > 0.3
  end

  test "confidence is capped at 1.0" do
    score =
      Confidence.calculate(%{
        cusum_degradation_count: 10,
        otava_confirms: true,
        usl_deviation: -0.5,
        seasonal_unexpected: true
      })

    assert score <= 1.0
  end
end
