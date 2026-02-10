defmodule Anytune.Python.Worker do
  @moduledoc """
  Manages a single long-lived Python worker process via erlexec.

  The worker runs `priv/python/worker.py`, which accepts JSON commands
  on stdin and returns JSON responses on stdout (one object per line).
  Each request includes an `id` field for correlating responses.

  Supported commands: `"ping"`, `"optimize"`, `"edivisive"`, `"forecast"`, `"usl"`.
  """

  use GenServer
  require Logger

  @worker_script "priv/python/worker.py"

  defstruct [:os_pid, :port, :pending, :id_counter]

  # Client API

  @doc """
  Starts a Python worker process.
  """
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc """
  Sends a command to the Python worker and waits for the response.

  Returns `{:ok, result_map}` or `{:error, reason}`.

  ## Examples

      {:ok, %{"status" => "pong"}} = Worker.call(worker, "ping", %{})
  """
  def call(worker, command, payload, timeout \\ 30_000) do
    GenServer.call(worker, {:call, command, payload}, timeout)
  end

  # Server

  @impl true
  def init(_opts) do
    python_path = find_python()
    script_path = find_script()

    {:ok, pid, os_pid} =
      :exec.run(
        ~c"#{python_path} -u #{script_path}",
        [:stdin, :stdout, :stderr, :monitor]
      )

    {:ok, %__MODULE__{os_pid: os_pid, port: pid, pending: %{}, id_counter: 0}}
  end

  @impl true
  def handle_call({:call, command, payload}, from, state) do
    id = state.id_counter + 1
    request = Map.merge(payload, %{"command" => command, "id" => id})
    json = Jason.encode!(request) <> "\n"

    :exec.send(state.os_pid, json)

    pending = Map.put(state.pending, id, from)
    {:noreply, %{state | pending: pending, id_counter: id}}
  end

  @impl true
  def handle_info({:stdout, _os_pid, data}, state) do
    data
    |> to_string()
    |> String.split("\n", trim: true)
    |> Enum.reduce(state, fn line, st ->
      case Jason.decode(line) do
        {:ok, %{"id" => id} = response} ->
          case Map.pop(st.pending, id) do
            {nil, pending} ->
              %{st | pending: pending}

            {from, pending} ->
              if response["ok"] do
                GenServer.reply(from, {:ok, response["result"]})
              else
                GenServer.reply(from, {:error, response["error"]})
              end

              %{st | pending: pending}
          end

        _ ->
          Logger.warning("Unexpected Python output: #{line}")
          st
      end
    end)
    |> then(&{:noreply, &1})
  end

  @impl true
  def handle_info({:stderr, _os_pid, data}, state) do
    Logger.warning("Python stderr: #{String.trim(to_string(data))}")
    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, _os_pid, :process, _pid, reason}, state) do
    Logger.error("Python worker died: #{inspect(reason)}")

    Enum.each(state.pending, fn {_id, from} ->
      GenServer.reply(from, {:error, :worker_died})
    end)

    {:stop, {:worker_died, reason}, %{state | pending: %{}}}
  end

  @impl true
  def terminate(_reason, state) do
    if state.os_pid do
      :exec.stop(state.os_pid)
    end
  end

  defp find_python do
    System.find_executable("python3") || System.find_executable("python") || "python3"
  end

  defp find_script do
    case :code.priv_dir(:anytune) do
      {:error, _} ->
        Path.join(File.cwd!(), @worker_script)

      priv_dir ->
        Path.join(to_string(priv_dir), "python/worker.py")
    end
  end
end
