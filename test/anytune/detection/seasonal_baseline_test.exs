defmodule Anytune.Detection.SeasonalBaselineTest do
  use ExUnit.Case, async: true

  alias Anytune.Detection.SeasonalBaseline

  test "new/0 creates empty baseline" do
    baseline = SeasonalBaseline.new()
    assert baseline.baselines == %{}
  end

  test "record/4 stores values by day-of-week and hour" do
    baseline = SeasonalBaseline.new()
    # Monday at 10am
    dt = ~N[2026-02-09 10:00:00]
    baseline = SeasonalBaseline.record(baseline, dt, "tps", 1000.0)
    baseline = SeasonalBaseline.record(baseline, dt, "tps", 1020.0)
    baseline = SeasonalBaseline.record(baseline, dt, "tps", 980.0)

    assert SeasonalBaseline.has_baseline?(baseline, dt, "tps") == false

    # Need at least 5 samples
    baseline = SeasonalBaseline.record(baseline, dt, "tps", 1010.0)
    baseline = SeasonalBaseline.record(baseline, dt, "tps", 990.0)
    assert SeasonalBaseline.has_baseline?(baseline, dt, "tps")
  end

  test "is_expected?/5 returns true for values within range" do
    baseline = SeasonalBaseline.new()
    dt = ~N[2026-02-09 10:00:00]

    baseline =
      Enum.reduce(1..20, baseline, fn _, bl ->
        SeasonalBaseline.record(bl, dt, "tps", 1000.0 + :rand.uniform() * 20 - 10)
      end)

    assert SeasonalBaseline.is_expected?(baseline, dt, "tps", 1005.0)
  end

  test "is_expected?/5 returns false for values outside range" do
    baseline = SeasonalBaseline.new()
    dt = ~N[2026-02-09 10:00:00]

    baseline =
      Enum.reduce(1..20, baseline, fn _, bl ->
        SeasonalBaseline.record(bl, dt, "tps", 1000.0)
      end)

    refute SeasonalBaseline.is_expected?(baseline, dt, "tps", 500.0)
  end

  test "is_expected?/5 returns nil when no baseline exists" do
    baseline = SeasonalBaseline.new()
    dt = ~N[2026-02-09 10:00:00]
    assert SeasonalBaseline.is_expected?(baseline, dt, "tps", 1000.0) == nil
  end
end
