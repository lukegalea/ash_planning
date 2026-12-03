defmodule AshPlanning.Fence do
  @moduledoc """
  The one fence a planning apply passes: the plan's pinned snapshot against its inputs
  as they are now.

      AshPlanning.Fence.check(pinned_snapshot, current_inputs) :: :ok | {:drift, [drift]}

  Pure. Each input is compared on its status, its source's `version_number` and its
  `content_hash` (`AshOpenLineage.Snapshot.recheck/2`), so a row whose version moved
  and a value whose content moved are both caught, whichever of the two a host's
  reader can see. Inputs are matched by `(role, key)`. Beyond what `recheck/2`
  reports:

    * an input the plan pinned and that is gone now is `:missing`;
    * an input that is there now and that the plan never saw is `:added`. A plan is
      a whole-scope plan: a demand that appeared in its scope after the snapshot (a
      new booking, a new task) is drift, not something to leave out silently.

  Definitions are not rechecked here: a run pins its model version and binding, and an
  apply writes what that model decided.

  Drift entries are `AshOpenLineage.Snapshot.drift()` maps plus `:role`, in a stable
  order: the pinned snapshot's order, then additions sorted by `(role, key)`.
  """

  alias AshOpenLineage.Snapshot
  alias AshOpenLineage.Snapshot.Input

  @type drift :: %{
          kind: :input,
          role: atom(),
          key: String.t(),
          reason: :changed | :missing | :added,
          pinned: map() | nil,
          current: map() | nil
        }

  @doc "`:ok` when the pin holds, `{:drift, entries}` otherwise."
  @spec check(Snapshot.t(), [Input.t()]) :: :ok | {:drift, [drift()]}
  def check(%Snapshot{} = pinned, current_inputs) when is_list(current_inputs) do
    pinned_by_role = Enum.group_by(pinned.inputs || [], & &1.role)
    current_by_role = Enum.group_by(current_inputs, & &1.role)

    changed =
      pinned_by_role
      |> Enum.flat_map(fn {role, inputs} ->
        current = %{pinned | inputs: Map.get(current_by_role, role, []), definitions: []}

        %{pinned | inputs: inputs, definitions: []}
        |> Snapshot.recheck(current)
        |> Enum.map(&Map.put(&1, :role, role))
      end)
      |> order_as(pinned.inputs || [])

    added =
      for %Input{role: role, key: key} = input <- current_inputs,
          not pinned?(pinned_by_role, role, key) do
        %{kind: :input, role: role, key: key, reason: :added, pinned: nil, current: print(input)}
      end
      |> Enum.sort_by(&{&1.role, &1.key})

    case changed ++ added do
      [] -> :ok
      drift -> {:drift, drift}
    end
  end

  defp pinned?(by_role, role, key), do: Enum.any?(Map.get(by_role, role, []), &(&1.key == key))

  defp order_as(drift, inputs) do
    position = inputs |> Enum.with_index() |> Map.new(fn {i, n} -> {{i.role, i.key}, n} end)
    Enum.sort_by(drift, &Map.get(position, {&1.role, &1.key}))
  end

  defp print(%Input{} = input) do
    %{
      status: input.status,
      version_number: input.source && input.source.version_number,
      content_hash: input.content_hash
    }
  end
end
