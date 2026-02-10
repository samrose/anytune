defmodule Anytune.Detection.Server do
  @moduledoc """
  GenServer that runs CUSUM and seasonal baseline detection on each ingest.

  On each call to `ingest/2`, this server:

  1. Updates CUSUM detectors for each known metric
  2. Records the value in the seasonal baseline
  3. Checks if the value is within the seasonal expected range
  4. Asserts all results as Datalox facts via `Anytune.FactStore`

  The first `@baseline_samples` ingestions per metric are used to
  initialize the CUSUM baseline. No detection occurs during this phase.
  """

  use GenServer
  require Logger

  alias Anytune.Detection.{CUSUM, SeasonalBaseline}
  alias Anytune.FactStore

  @baseline_samples 10

  # Client API

  @doc """
  Starts the DetectionServer.

  ## Options

    * `:name` - Process registration name. Default `Anytune.Detection.Server`.
    * `:fact_store` - Required. Name of the `Anytune.FactStore` process.
    * `:metric_definitions` - Required. List of `Anytune.MetricDef` structs.
  """
  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Ingests a metrics sample and runs detection.

  `metrics` is a map of `%{"metric_name" => numeric_value}`.
  Only metrics matching the configured `metric_definitions` are processed.
  """
  def ingest(server, metrics) when is_map(metrics) do
    GenServer.call(server, {:ingest, metrics})
  end

  # Server

  @impl true
  def init(opts) do
    fact_store = Keyword.fetch!(opts, :fact_store)
    metric_defs = Keyword.fetch!(opts, :metric_definitions)

    detectors =
      Map.new(metric_defs, fn md ->
        {md.name,
         %{
           cusum: CUSUM.new(md.cusum_threshold, md.cusum_drift),
           definition: md,
           sample_buffer: [],
           initialized: false
         }}
      end)

    {:ok,
     %{
       fact_store: fact_store,
       detectors: detectors,
       seasonal: SeasonalBaseline.new()
     }}
  end

  @impl true
  def handle_call({:ingest, metrics}, _from, state) do
    now = NaiveDateTime.utc_now()
    {state, cusum_results} = run_cusum(state, metrics)
    state = record_seasonal(state, now, metrics)
    seasonal_results = check_seasonal(state, now, metrics)

    # Assert facts
    assert_metric_values(state.fact_store, metrics)
    assert_cusum_results(state.fact_store, cusum_results)
    assert_seasonal_results(state.fact_store, seasonal_results)
    assert_now(state.fact_store)

    {:reply, :ok, state}
  end

  defp run_cusum(state, metrics) do
    {detectors, results} =
      Enum.reduce(metrics, {state.detectors, []}, fn {name, value}, {dets, acc} ->
        case Map.get(dets, name) do
          nil ->
            {dets, acc}

          det_state ->
            {det_state, result} = update_detector(det_state, value)
            results = if result, do: [{name, result} | acc], else: acc
            {Map.put(dets, name, det_state), results}
        end
      end)

    {%{state | detectors: detectors}, results}
  end

  defp update_detector(%{initialized: false, sample_buffer: buf} = det_state, value) do
    buf = [value | buf]

    if length(buf) >= @baseline_samples do
      cusum = CUSUM.initialize(det_state.cusum, Enum.reverse(buf))
      {%{det_state | cusum: cusum, initialized: true, sample_buffer: []}, nil}
    else
      {%{det_state | sample_buffer: buf}, nil}
    end
  end

  defp update_detector(%{initialized: true} = det_state, value) do
    {cusum, result} = CUSUM.update(det_state.cusum, value)
    det_state = %{det_state | cusum: cusum}

    if result.detected do
      {det_state, result}
    else
      {det_state, nil}
    end
  end

  defp record_seasonal(state, now, metrics) do
    seasonal =
      Enum.reduce(metrics, state.seasonal, fn {name, value}, bl ->
        if Map.has_key?(state.detectors, name) do
          SeasonalBaseline.record(bl, now, name, value)
        else
          bl
        end
      end)

    %{state | seasonal: seasonal}
  end

  defp check_seasonal(state, now, metrics) do
    Enum.flat_map(metrics, fn {name, value} ->
      case SeasonalBaseline.is_expected?(state.seasonal, now, name, value) do
        nil -> []
        expected -> [{name, expected}]
      end
    end)
  end

  defp assert_metric_values(store, metrics) do
    facts = Enum.map(metrics, fn {name, value} -> {:metric_value, [name, value]} end)
    FactStore.replace_facts(store, :metric_value, 2, facts)
  end

  defp assert_cusum_results(store, results) do
    facts =
      results
      |> Enum.filter(fn {_name, result} ->
        result.detected and result.direction != nil
      end)
      |> Enum.map(fn {name, result} ->
        {:cusum_degradation, [name, result.cusum_value]}
      end)

    FactStore.replace_facts(store, :cusum_degradation, 2, facts)
  end

  defp assert_seasonal_results(store, results) do
    facts =
      Enum.map(results, fn {name, expected} ->
        {:seasonal_expected, [name, expected]}
      end)

    FactStore.replace_facts(store, :seasonal_expected, 2, facts)
  end

  defp assert_now(store) do
    now = System.os_time(:second)
    FactStore.replace_facts(store, :now, 1, [{:now, [now]}])
  end
end
