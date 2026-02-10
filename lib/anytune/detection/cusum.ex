defmodule Anytune.Detection.CUSUM do
  @moduledoc """
  CUSUM (Cumulative Sum) detector for detecting mean shifts in a metric.

  Port of pgtune's `cusum_monitor.py` to pure Elixir. Runs in-process
  on the BEAM with no Python dependency.

  The CUSUM algorithm maintains two accumulators (positive and negative)
  that track cumulative deviations from the baseline mean. When either
  accumulator crosses the threshold, a shift is detected.

  ## Usage

      detector = CUSUM.new(4.0, 0.5)
      detector = CUSUM.initialize(detector, baseline_values)
      {detector, result} = CUSUM.update(detector, new_value)
      if result.detected, do: # handle shift
  """

  defstruct [:threshold, :drift, :mean, :std, :cusum_pos, :cusum_neg]

  @type t :: %__MODULE__{
          threshold: float(),
          drift: float(),
          mean: float(),
          std: float(),
          cusum_pos: float(),
          cusum_neg: float()
        }

  defmodule Result do
    @moduledoc false
    defstruct [:detected, :direction, :cusum_value]

    @type t :: %__MODULE__{
            detected: boolean(),
            direction: :increase | :decrease | nil,
            cusum_value: float()
          }
  end

  @doc """
  Creates a new CUSUM detector with the given threshold and drift parameters.

  - `threshold` controls sensitivity — lower values detect smaller shifts.
  - `drift` is subtracted each step to prevent false alarms from noise.
    Typical values: threshold=4.0, drift=0.5.
  """
  @spec new(float(), float()) :: t()
  def new(threshold, drift) do
    %__MODULE__{
      threshold: threshold,
      drift: drift,
      mean: 0.0,
      std: 1.0,
      cusum_pos: 0.0,
      cusum_neg: 0.0
    }
  end

  @doc """
  Initializes the detector baseline from a list of observed values.

  Computes the mean and standard deviation used to normalize future
  observations. Resets accumulators to zero.
  """
  @spec initialize(t(), [number()]) :: t()
  def initialize(%__MODULE__{} = detector, values) when is_list(values) and length(values) > 0 do
    n = length(values)
    mean = Enum.sum(values) / n

    variance =
      values
      |> Enum.map(fn v -> (v - mean) * (v - mean) end)
      |> Enum.sum()
      |> Kernel./(n)

    std = if variance == 0, do: 1.0e-10, else: :math.sqrt(variance)

    %{detector | mean: mean, std: std, cusum_pos: 0.0, cusum_neg: 0.0}
  end

  @doc """
  Updates the detector with a new observed value.

  Returns `{updated_detector, result}` where `result.detected` is `true`
  if a mean shift was detected, and `result.direction` is `:increase` or
  `:decrease`.
  """
  @spec update(t(), number()) :: {t(), Result.t()}
  def update(%__MODULE__{} = detector, value) do
    z = (value - detector.mean) / detector.std

    cusum_pos = max(0.0, detector.cusum_pos + z - detector.drift)
    cusum_neg = min(0.0, detector.cusum_neg + z + detector.drift)

    detector = %{detector | cusum_pos: cusum_pos, cusum_neg: cusum_neg}

    cond do
      cusum_pos > detector.threshold ->
        {detector, %Result{detected: true, direction: :increase, cusum_value: cusum_pos}}

      cusum_neg < -detector.threshold ->
        {detector, %Result{detected: true, direction: :decrease, cusum_value: cusum_neg}}

      true ->
        cusum_value = max(cusum_pos, abs(cusum_neg))
        {detector, %Result{detected: false, direction: nil, cusum_value: cusum_value}}
    end
  end

  @doc """
  Resets the CUSUM accumulators to zero without changing the baseline.
  """
  @spec reset(t()) :: t()
  def reset(%__MODULE__{} = detector) do
    %{detector | cusum_pos: 0.0, cusum_neg: 0.0}
  end
end
