defmodule Anytune.Detection.SeasonalBaseline do
  @moduledoc """
  Day-of-week + hour-of-day seasonal baseline.

  Port of pgtune's `seasonal_baseline.py` to pure Elixir.
  Maintains in-memory baselines keyed by `(day_of_week, hour, metric)`.
  Uses Welford's online algorithm for numerically stable running
  mean and variance.
  """

  defstruct baselines: %{}

  @type key :: {non_neg_integer(), non_neg_integer(), String.t()}
  @type stats :: {float(), float(), non_neg_integer()}
  @type t :: %__MODULE__{baselines: %{key() => stats()}}

  @default_sigma 2.5
  @min_samples 5

  @doc """
  Creates a new empty seasonal baseline.
  """
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc """
  Records an observed value for the given datetime and metric.

  Accumulates into the `(day_of_week, hour, metric)` bucket using
  Welford's online algorithm.
  """
  @spec record(t(), NaiveDateTime.t(), String.t(), number()) :: t()
  def record(%__MODULE__{} = bl, %NaiveDateTime{} = dt, metric, value) do
    key = {Date.day_of_week(NaiveDateTime.to_date(dt)), dt.hour, metric}

    {old_mean, old_m2, old_n} = Map.get(bl.baselines, key, {0.0, 0.0, 0})
    n = old_n + 1

    # Welford's online algorithm
    delta = value - old_mean
    mean = old_mean + delta / n
    delta2 = value - mean
    m2 = old_m2 + delta * delta2

    %{bl | baselines: Map.put(bl.baselines, key, {mean, m2, n})}
  end

  @doc """
  Returns `true` if enough samples (>= #{@min_samples}) have been recorded
  for the given datetime slot and metric.
  """
  @spec has_baseline?(t(), NaiveDateTime.t(), String.t()) :: boolean()
  def has_baseline?(%__MODULE__{} = bl, %NaiveDateTime{} = dt, metric) do
    key = {Date.day_of_week(NaiveDateTime.to_date(dt)), dt.hour, metric}

    case Map.get(bl.baselines, key) do
      {_, _, n} when n >= @min_samples -> true
      _ -> false
    end
  end

  @doc """
  Checks whether `value` falls within the expected range for the given
  datetime slot and metric.

  Returns:
  - `true` if within `mean +/- sigma * std`
  - `false` if outside
  - `nil` if no baseline exists yet (fewer than #{@min_samples} samples)

  The `sigma` parameter defaults to #{@default_sigma}.
  """
  @spec is_expected?(t(), NaiveDateTime.t(), String.t(), number(), float()) :: boolean() | nil
  def is_expected?(%__MODULE__{} = bl, %NaiveDateTime{} = dt, metric, value, sigma \\ @default_sigma) do
    key = {Date.day_of_week(NaiveDateTime.to_date(dt)), dt.hour, metric}

    case Map.get(bl.baselines, key) do
      {mean, m2, n} when n >= @min_samples ->
        std = if m2 == 0, do: 0.0, else: :math.sqrt(m2 / n)

        if std == 0 do
          value == mean
        else
          lower = mean - sigma * std
          upper = mean + sigma * std
          value >= lower and value <= upper
        end

      _ ->
        nil
    end
  end
end
