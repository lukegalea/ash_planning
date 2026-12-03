defmodule AshPlanning.Compare.Result do
  @moduledoc """
  A paired difference (`alt - base`). A simulation: it carries `label: "SIMULATION"`.

    * `pairs`: the keys that paired up;
    * `mean_difference`: the mean of the per-pair differences;
    * `interval`: `%{level, low, high, method}`, or `nil` with `interval_reason`;
    * `dropped`: every run the pairing left out, as `%{key, side, reason}`.
  """

  @type dropped :: %{key: term(), side: :base | :alt, reason: term()}

  @type t :: %__MODULE__{
          base: String.t(),
          alt: String.t(),
          pairs: pos_integer(),
          mean_difference: float(),
          interval: nil | %{level: float(), low: float(), high: float(), method: :student_t},
          interval_reason: nil | :too_few_pairs,
          dropped: [dropped()],
          label: String.t()
        }

  @enforce_keys [:base, :alt, :pairs, :mean_difference, :interval, :interval_reason, :dropped]
  defstruct [
    :base,
    :alt,
    :pairs,
    :mean_difference,
    :interval,
    :interval_reason,
    :dropped,
    label: "SIMULATION"
  ]
end
