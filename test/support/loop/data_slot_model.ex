defmodule AshPlanning.Test.Loop.DataSlotModel do
  @moduledoc false
  # The slot model as a model whose files are data: no declaration, a definition per
  # published model version (`definition/1`), served for versions keyed `data_slots...`.
  # Its build also pins a definition it resolved itself.

  @behaviour AshPlanning.Model

  alias AshOpenLineage.Snapshot.Definition
  alias AshPlanning.Test.Loop.SlotModel

  @impl true
  def definition(%{key: "data_slots" <> _ = key}) do
    declared = SlotModel.definition()
    {:ok, %{declared | key: key, decision_key: "slots.rules"}}
  end

  def definition(_version), do: :error

  @doc "The definition this model's build pins beside the binding's."
  def rules, do: %Definition{kind: :dmn, key: "slots.rules", version: "4", content_hash: "ab12"}

  @impl true
  def build(run, opts, cutoff, definitions) do
    with {:ok, built} <- SlotModel.build(run, opts, cutoff, definitions) do
      {:ok, Map.put(built, :definitions, [rules()])}
    end
  end

  defdelegate scope(opts), to: SlotModel
  defdelegate decode(payload, answer), to: SlotModel
  defdelegate summarize(assignments, payload, candidate), to: SlotModel
  defdelegate obligations(assignments), to: SlotModel
  defdelegate validate(payload, assignments), to: SlotModel
  defdelegate current_inputs(payload, context), to: SlotModel
  defdelegate apply_plan(candidate, payload, context), to: SlotModel
  defdelegate edits(candidate, payload, context), to: SlotModel
end
