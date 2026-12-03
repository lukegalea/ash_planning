defmodule AshPlanning.Test.Loop.NoPreviewModel do
  @moduledoc false
  # The slot model as a model that declares no preview: every callback but `edits/3`.

  @behaviour AshPlanning.Model

  alias AshPlanning.Test.Loop.SlotModel

  defdelegate definition(), to: SlotModel
  defdelegate scope(opts), to: SlotModel
  defdelegate build(run, opts, cutoff, definitions), to: SlotModel
  defdelegate decode(payload, answer), to: SlotModel
  defdelegate summarize(assignments, payload, candidate), to: SlotModel
  defdelegate obligations(assignments), to: SlotModel
  defdelegate validate(payload, assignments), to: SlotModel
  defdelegate current_inputs(payload, context), to: SlotModel
  defdelegate apply_plan(candidate, payload, context), to: SlotModel
end
