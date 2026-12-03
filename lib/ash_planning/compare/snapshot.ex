defmodule AshPlanning.Compare.Snapshot do
  @moduledoc """
  One scenario's runs: a number per run key, and the runs that errored. Built by
  `AshPlanning.Compare.snapshot/2`. A simulation: it carries `label: "SIMULATION"`.
  """

  @type t :: %__MODULE__{
          scenario: String.t(),
          values: %{optional(term()) => number()},
          errored: %{optional(term()) => term()},
          label: String.t()
        }

  @enforce_keys [:scenario, :values, :errored]
  defstruct [:scenario, :values, :errored, label: "SIMULATION"]
end
