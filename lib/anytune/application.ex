defmodule Anytune.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = []
    opts = [strategy: :one_for_one, name: Anytune.AppSupervisor]
    Supervisor.start_link(children, opts)
  end
end
