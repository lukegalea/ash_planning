defmodule AshPlanning.Test.Loop.SlotModel do
  @moduledoc false
  # A synthetic model over `AshPlanning.Test.Loop.Slot`: a plan moves slots to new
  # starts. A test can put `{__MODULE__, :before_write}` in the process dictionary: a
  # zero-arity function run between the fence and the writes, to land a concurrent
  # edit exactly there.

  use AshPlanning.Model, otp_app: :ash_planning

  alias AshOpenLineage.Snapshot.Input
  alias AshOpenLineage.Snapshot.CanonicalJSON
  alias AshPlanning.Test.Loop.Slot

  model :slots do
    purpose :"planning.personal_week"
    model_file "priv/test/slots.mzn"
    checker_file "priv/test/slots.mzc.mzn"
    validator AshPlanning.Test.Loop.SlotValidator
    validator_file "test/support/loop/slot_validator.ex"
    capabilities [:integer_variables]
    backend AshPlanning.Backend.Fake
    backend_profile %{"solver" => "gecode", "time_limit_ms" => 1_000}
  end

  @impl true
  def scope(opts), do: %{"label" => Keyword.get(opts, :label, "all")}

  @impl true
  def build(_run, opts, _cutoff, _definitions) do
    slots = slots()

    inputs =
      Enum.map(slots, fn slot ->
        status = if slot.id in Keyword.get(opts, :unresolved, []), do: :unresolved, else: :value
        input(slot, status)
      end)

    {:ok,
     %{
       effective_at: ~U[2026-11-02 00:00:00.000000Z],
       inputs: inputs,
       reasons: Map.new(Keyword.get(opts, :unresolved, []), &{"slot:#{&1}", "no_start"}),
       body: %{
         "data" => %{"n" => length(slots)},
         "versions" => Map.new(slots, &{&1.id, &1.version_number})
       },
       stats: %{"slots" => length(slots)}
     }}
  end

  @impl true
  def decode(_payload, answer), do: {:ok, %{"moves" => Map.get(answer, "moves", [])}}

  @impl true
  def summarize(assignments, _payload, _candidate),
    do: Map.put(assignments, "moved", length(assignments["moves"]))

  @impl true
  def obligations(%{"moves" => moves}) do
    for %{"id" => id, "start" => nil} <- moves, do: %{"id" => id, "reason" => "unplaced"}
  end

  @impl true
  def validate(payload, assignments),
    do: AshPlanning.Test.Loop.SlotValidator.validate(payload, assignments)

  @impl true
  def current_inputs(_payload, _context), do: {:ok, Enum.map(slots(), &input(&1, :value))}

  @impl true
  def apply_plan(candidate, payload, context) do
    if hook = Process.get({__MODULE__, :before_write}), do: hook.()

    %{"moves" => moves} = Jason.decode!(candidate.assignments)

    Enum.reduce_while(moves, {:ok, %{"moved" => 0}}, fn %{"id" => id, "start" => start},
                                                        {:ok, acc} ->
      with {:ok, slot} <- Ash.get(Slot, id, authorize?: false),
           true <- slot.version_number == payload["versions"][id] || {:error, :version_conflict},
           {:ok, _moved} <-
             slot
             |> Ash.Changeset.for_update(:move, %{start: start}, actor: context.actor)
             |> Ash.update(authorize?: false) do
        {:cont, {:ok, Map.update!(acc, "moved", &(&1 + 1))}}
      else
        {:error, error} -> {:halt, {:error, {:refused, error}}}
      end
    end)
  end

  @impl true
  def edits(candidate, _payload, context) do
    if hook = Process.get({__MODULE__, :on_edits}), do: hook.(context)

    %{"moves" => moves} = Jason.decode!(candidate.assignments)

    {:ok,
     for %{"id" => id, "start" => start} <- moves do
       slot = Ash.get!(Slot, id, authorize?: false)

       %{
         resource: Slot,
         record_id: id,
         action_type: :update,
         action: :move,
         changes:
           Enum.reject(
             [
               start: {slot.start, start},
               version_number: {slot.version_number, slot.version_number + 1}
             ],
             fn {_attribute, {old, new}} -> old == new end
           )
       }
     end}
  end

  defp slots, do: Slot |> Ash.Query.sort(label: :asc) |> Ash.read!(authorize?: false)

  defp input(slot, status) do
    %Input{
      key: "slot:#{slot.id}",
      role: :slot,
      status: status,
      source: %{resource: "Slot", id: slot.id, version_number: slot.version_number},
      content_hash:
        :crypto.hash(:sha256, CanonicalJSON.encode!(%{start: slot.start}))
        |> Base.encode16(case: :lower)
    }
  end
end
