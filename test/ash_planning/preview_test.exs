defmodule AshPlanning.PreviewTest do
  # `Loop.preview/2`: what an apply would write, computed without writing, and the
  # property that it equals what the apply recorded.
  use ExUnit.Case, async: false
  use ExUnitProperties

  alias AshPlanning.{EditSet, Loop}
  alias AshPlanning.Test.Loop, as: Actors
  alias AshPlanning.Test.Loop.{Fixtures, NoPreviewModel, SlotModel}

  @viewer Actors.person(3)

  setup do
    Fixtures.reset!()
    start_supervised!(%{id: :log, start: {Actors, :start_log, []}})
    start_supervised!(%{id: :writes, start: {Actors, :start_writes, []}})
    Process.delete({SlotModel, :before_write})
    Process.delete({SlotModel, :on_edits})
    a = Fixtures.slot!("a", 8)
    b = Fixtures.slot!("b", 12)
    %{a: a, b: b}
  end

  defp preview(candidate, extra \\ []),
    do: Loop.preview(candidate, Keyword.merge([models: [SlotModel], actor: @viewer], extra))

  defp edit_elsewhere(slot, start) do
    Task.async(fn ->
      slot
      |> Fixtures.reload!()
      |> Ash.Changeset.for_update(:move, %{start: start})
      |> Ash.update!(authorize?: false)
    end)
    |> Task.await()
  end

  describe "the preview is the apply" do
    property "for any plan over any slots, the preview equals the writes the apply recorded" do
      check all(
              starts <- list_of(integer(0..40), min_length: 1, max_length: 5),
              moved <- list_of(integer(0..40), length: length(starts)),
              keep <- list_of(boolean(), length: length(starts)),
              max_runs: 25
            ) do
        Fixtures.reset!()

        slots =
          starts |> Enum.with_index() |> Enum.map(fn {s, i} -> Fixtures.slot!("s#{i}", s) end)

        moves =
          for {slot, to, true} <- Enum.zip([slots, moved, keep]),
              do: %{"id" => slot.id, "start" => to}

        candidate = Fixtures.approved!(moves)

        assert {:ok, previewed} = preview(candidate)

        written_before = length(Actors.writes())
        assert {:ok, _applied} = Fixtures.apply(candidate)

        observed = Enum.drop(Actors.writes(), written_before)
        assert {:ok, recorded} = EditSet.new(observed)
        assert previewed == recorded
      end
    end
  end

  describe "the preview is pure" do
    test "it writes nothing, leaves the candidate and the sources as they are, and repeats",
         %{a: a, b: b} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      writes = Actors.writes()
      decisions = Actors.decisions()

      assert {:ok, first} = preview(candidate)
      assert {:ok, ^first} = preview(candidate)

      assert [%{record_id: id, action: "move", changes: changes}] = first.edits
      assert id == a.id

      assert changes == %{
               "start" => %{"old" => 8, "new" => 20},
               "version_number" => %{"old" => 1, "new" => 2}
             }

      assert Actors.writes() == writes
      assert Actors.decisions() == decisions
      assert Fixtures.reload!(a).start == 8
      assert Fixtures.reload!(b).start == 12
      assert Fixtures.reload!(candidate).disposition == :approved
    end

    test "a plan that moves nothing previews as an empty set, not as no preview", %{} do
      candidate = Fixtures.approved!([])
      assert {:ok, %EditSet{edits: []}} = preview(candidate)
    end

    test "the model reads as the viewer who asked", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      test_pid = self()
      Process.put({SlotModel, :on_edits}, &send(test_pid, {:edits_context, &1}))

      assert {:ok, _set} = preview(candidate, tenant: nil)
      assert_received {:edits_context, %{actor: @viewer, tenant: nil}}
    end
  end

  describe "what is refused" do
    test "a source that moved since the snapshot: the plan would be refused, so it is", %{
      a: a,
      b: b
    } do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      edit_elsewhere(b, 40)

      assert {:error, {:drift, [%{key: key, reason: :changed}]}} = preview(candidate)
      assert key == "slot:#{b.id}"
      assert {:error, _refused} = Fixtures.apply(candidate)
    end

    test "a candidate that is decided has nothing to preview", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      {:ok, applied} = Fixtures.apply(candidate)

      assert {:error, :decided} = preview(applied)
      assert {:error, :decided} = preview(Fixtures.reload!(candidate))
    end

    test "a model that declares no preview has none, never an empty set", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      assert {:error, :no_preview} = preview(candidate, models: [NoPreviewModel])
    end

    test "an unknown model, missing models and a missing run", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])

      assert {:error, :model_unavailable} = preview(candidate, models: [])
      assert {:error, {:unavailable, :models}} = Loop.preview(candidate, actor: @viewer)

      orphan = %{candidate | run_id: Ecto.UUID.generate()}
      assert {:error, {:unavailable, :run}} = preview(orphan)
    end

    test "a sealed payload the host cannot unseal is not previewed", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      unseal = fn _record, _field -> {:error, :unseal_denied} end

      assert {:error, :unseal_denied} = preview(candidate, unseal: unseal)
    end
  end
end
