defmodule AshPlanning.Test.Loop.SlotValidator do
  @moduledoc false
  # The fixture model's independent validator: a slot starts inside the 96 quarter-hours
  # of a day. Synthetic.

  @behaviour AshPlanning.Validator

  @impl true
  def validate(_problem, %{"moves" => moves}) do
    case Enum.reject(moves, &(&1["start"] in 0..95)) do
      [] -> :ok
      bad -> {:error, Enum.map(bad, &AshPlanning.Violation.new(:start_outside_day, &1["id"]))}
    end
  end
end
