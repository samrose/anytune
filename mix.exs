defmodule Anytune.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :anytune,
      version: @version,
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      name: "Anytune",
      description: "Generic adaptive tuning library"
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Anytune.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:datalox, github: "samrose/datalox"},
      {:erlexec, "~> 2.0"},
      {:jason, "~> 1.4"},
      {:nimble_pool, "~> 1.1"},
      {:telemetry, "~> 1.2"}
    ]
  end
end
