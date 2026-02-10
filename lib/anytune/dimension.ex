defmodule Anytune.Dimension do
  @moduledoc """
  Defines a dimension in the optimizer's search space.

  ## Fields

    * `:name` - Dimension identifier string (e.g. `"shared_buffers_mb"`).
    * `:type` - `:float`, `:integer`, or `:categorical`.
    * `:low` - Lower bound (for `:float` and `:integer` types).
    * `:high` - Upper bound (for `:float` and `:integer` types).
    * `:prior` - `:uniform` or `:log_uniform` (for numeric types). Default `nil`.
    * `:choices` - List of valid values (for `:categorical` type). Default `nil`.

  ## Examples

      # Continuous float dimension
      %Anytune.Dimension{name: "random_page_cost", type: :float, low: 1.0, high: 4.0}

      # Integer with log-uniform prior
      %Anytune.Dimension{name: "work_mem_mb", type: :integer, low: 4, high: 512, prior: :log_uniform}

      # Categorical
      %Anytune.Dimension{name: "wal_level", type: :categorical, choices: ["minimal", "replica", "logical"]}
  """

  @enforce_keys [:name, :type]
  defstruct [:name, :type, :low, :high, :prior, :choices]

  @type t :: %__MODULE__{
          name: String.t(),
          type: :float | :integer | :categorical,
          low: number() | nil,
          high: number() | nil,
          prior: :uniform | :log_uniform | nil,
          choices: list() | nil
        }
end
