defmodule Anytune.Detection.Confidence do
  @moduledoc """
  Calculates a confidence score (0.0-1.0) from combined detection signals.

  Port of pgtune's `_calculate_confidence` logic. Combines evidence from
  CUSUM degradation counts, USL deviation, Otava change point confirmation,
  and seasonal unexpectedness into a single score.
  """

  @doc """
  Calculates confidence from a map of detection signals.

  ## Signal keys

    * `:cusum_degradation_count` - Number of metrics with CUSUM degradation (0+).
    * `:usl_deviation` - USL deviation fraction (negative = below expected).
    * `:otava_confirms` - Whether E-Divisive confirmed a change point (boolean).
    * `:seasonal_unexpected` - Whether the value is outside seasonal range (boolean).

  ## Examples

      Confidence.calculate(%{cusum_degradation_count: 2, otava_confirms: true})
      #=> 0.45
  """
  @spec calculate(map()) :: float()
  def calculate(signals) when is_map(signals) do
    confidence = 0.0

    cusum_count = Map.get(signals, :cusum_degradation_count, 0)
    confidence = confidence + min(cusum_count * 0.15, 0.3)

    confidence =
      if Map.get(signals, :usl_deviation, 0.0) < -0.15,
        do: confidence + 0.15,
        else: confidence

    confidence =
      if Map.get(signals, :otava_confirms, false),
        do: confidence + 0.15,
        else: confidence

    confidence =
      if Map.get(signals, :seasonal_unexpected, false),
        do: confidence + 0.1,
        else: confidence

    min(confidence, 1.0)
  end
end
