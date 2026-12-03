defmodule AshPlanning.ApplyCandidateTest do
  # The apply half of the loop: the one fence, the writes, and the settlement of a refused
  # apply, including when a concurrent edit or decision lands around it.
  use ExUnit.Case, async: false

  alias AshPlanning.Loop
  alias AshPlanning.Test.Loop, as: Actors
  alias AshPlanning.Test.Loop.{Candidate, Fixtures, SlotModel}

  @machinery Actors.machinery().id
  @person Actors.person().id
  @other Actors.person(3).id

  setup do
    Fixtures.reset!()
    start_supervised!(%{id: :log, start: {Actors, :start_log, []}})
    Process.delete({SlotModel, :before_write})
    a = Fixtures.slot!("a", 8)
    b = Fixtures.slot!("b", 12)
    %{a: a, b: b}
  end

  # Another process edits the slot, as a concurrent person would.
  defp edit_elsewhere(slot, start) do
    Task.async(fn ->
      slot
      |> Fixtures.reload!()
      |> Ash.Changeset.for_update(:move, %{start: start})
      |> Ash.update!(authorize?: false)
    end)
    |> Task.await()
  end

  defp decide_elsewhere(candidate, action, actor) do
    Task.async(fn ->
      candidate
      |> Fixtures.reload!()
      |> Ash.Changeset.for_update(action, %{}, actor: actor)
      |> Ash.update!(authorize?: false)
    end)
    |> Task.await()
  end

  defp before_write(fun), do: Process.put({SlotModel, :before_write}, fun)

  # The decisions committed after the approval, in commit order.
  defp after_approval do
    {_before, [{:approve, _} | rest]} =
      Enum.split_while(Actors.decisions(), &(elem(&1, 0) != :approve))

    rest
  end

  test "an approved, current candidate is applied through the model, as the person",
       %{a: a, b: b} do
    candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])

    assert {:ok, applied} = Fixtures.apply(candidate)
    assert applied.disposition == :applied
    assert applied.applied_by_actor_id == @person
    assert applied.__metadata__[:planning_apply] == %{"moved" => 1}
    assert Fixtures.reload!(a).start == 20
    assert Fixtures.reload!(b).start == 12
    assert after_approval() == [{:apply, @person}]
  end

  describe "the fence refuses, and the refusal is settled stale then rejected" do
    test "a source edited after approval: nothing is written", %{a: a, b: b} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      edit_elsewhere(b, 40)

      assert {:error, error} = Fixtures.apply(candidate)
      assert Exception.message(error) =~ "a source changed since the snapshot (slot:#{b.id})"

      assert Fixtures.reload!(a).start == 8
      settled = Fixtures.reload!(candidate)
      assert {settled.disposition, settled.freshness} == {:rejected, :stale}
      assert after_approval() == [{:mark_stale, @machinery}, {:reject, @person}]
    end

    test "a demand that appeared in scope after the snapshot", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      Task.async(fn -> Fixtures.slot!("c", 30) end) |> Task.await()

      assert {:error, error} = Fixtures.apply(candidate)
      assert Exception.message(error) =~ "a source changed since the snapshot"
      assert Fixtures.reload!(a).start == 8

      assert {:rejected, :stale} =
               {Fixtures.reload!(candidate).disposition, Fixtures.reload!(candidate).freshness}
    end

    test "an edit landing between the fence and the writes refuses the write", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      before_write(fn -> edit_elsewhere(a, 50) end)

      assert {:error, error} = Fixtures.apply(candidate)
      assert Exception.message(error) =~ "apply refused: version_conflict"

      # the concurrent edit stands; the plan's does not
      assert Fixtures.reload!(a).start == 50
      settled = Fixtures.reload!(candidate)
      assert {settled.disposition, settled.freshness} == {:rejected, :stale}
      assert after_approval() == [{:mark_stale, @machinery}, {:reject, @person}]
    end

    test "a watcher marking it stale meanwhile: settlement only rejects", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])

      before_write(fn ->
        edit_elsewhere(a, 50)
        decide_elsewhere(candidate, :mark_stale, Actors.machinery())
      end)

      assert {:error, _} = Fixtures.apply(candidate)

      settled = Fixtures.reload!(candidate)
      assert {settled.disposition, settled.freshness} == {:rejected, :stale}
      # one mark_stale (the watcher's), then the person's reject
      assert after_approval() == [{:mark_stale, @machinery}, {:reject, @person}]
    end

    test "another person rejecting it meanwhile: their decision stands", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])

      before_write(fn ->
        edit_elsewhere(a, 50)
        decide_elsewhere(candidate, :reject, Actors.person(3))
      end)

      assert {:error, _} = Fixtures.apply(candidate)

      settled = Fixtures.reload!(candidate)
      assert settled.disposition == :rejected
      assert after_approval() == [{:reject, @other}]
    end
  end

  describe "refused without a verdict on freshness: nothing written, nothing settled" do
    defp approved_on(run_attrs, payload) do
      version = Fixtures.model_version!(run_attrs[:version] || %{})
      run = Fixtures.run!(version, Map.get(run_attrs, :run, %{}))

      {:ok, run} =
        Loop.update(run, :prepare, Fixtures.opts(), %{
          preparation_status: :prepared,
          snapshot_digest: String.duplicate("0", 64),
          knowledge_cutoff: DateTime.utc_now(),
          problem_payload: payload
        })

      candidate =
        Candidate
        |> Ash.Changeset.for_create(
          :propose,
          %{run_id: run.id, index: 0, assignments: ~s({"moves":[]})},
          actor: Actors.machinery()
        )
        |> Ash.create!(authorize?: false)

      candidate
      |> Ash.Changeset.for_update(:record_check, %{check_status: :correct})
      |> Ash.update!(authorize?: false)
      |> Ash.Changeset.for_update(:approve, %{})
      |> Ash.update!(authorize?: false)
    end

    defp refuses(candidate, message) do
      assert {:error, error} = Fixtures.apply(candidate)
      assert Exception.message(error) =~ message
      unchanged = Fixtures.reload!(candidate)
      assert {unchanged.disposition, unchanged.freshness} == {:approved, :current}
    end

    test "an envelope whose digest does not verify", %{a: a} do
      candidate = Fixtures.approved!([%{"id" => a.id, "start" => 20}])
      run = Ash.get!(AshPlanning.Test.Loop.Run, candidate.run_id, authorize?: false)
      {:ok, payload} = Loop.payload(run, :problem_payload)
      tampered = put_in(payload, ["snapshot", "effective_at"], "2030-01-01T00:00:00Z")

      forged = approved_on(%{}, Jason.encode!(tampered))
      refuses(forged, "cannot apply: snapshot_digest_mismatch")
      assert Fixtures.reload!(a).start == 8
    end

    test "a payload with no envelope" do
      refuses(approved_on(%{}, ~s({"data":{}})), "cannot apply: no_snapshot")
    end

    test "a payload that is not JSON" do
      refuses(approved_on(%{}, "not json"), "cannot apply: unreadable")
    end

    test "a model version no declared model answers" do
      refuses(
        approved_on(%{version: %{key: "unknown_model"}}, ~s({})),
        "cannot apply: model_unavailable"
      )
    end

    test "a run whose model version is gone" do
      candidate = approved_on(%{run: %{model_version_id: Ecto.UUID.generate()}}, ~s({}))
      refuses(candidate, "cannot apply: model_version unavailable")
    end
  end

  test "a scenario candidate is refused before the fence, and nothing is settled", %{a: a} do
    version = Fixtures.model_version!()
    run = Fixtures.prepared!(version, run: %{world: :scenario, scenario_ref: "what-if-1"})

    {:ok, _} =
      Loop.solve(
        run,
        SlotModel,
        version,
        Fixtures.opts(
          backend: AshPlanning.Backend.Fake,
          backend_data: %{fake_candidates: [%{"moves" => [%{"id" => a.id, "start" => 20}]}]}
        )
      )

    [candidate] = Fixtures.candidates(run)
    assert candidate.world == :scenario

    approved =
      candidate |> Ash.Changeset.for_update(:approve, %{}) |> Ash.update!(authorize?: false)

    assert {:error, error} = Fixtures.apply(approved)
    assert Exception.message(error) =~ "scenario_world"
    assert Fixtures.reload!(a).start == 8
    assert Fixtures.reload!(approved).disposition == :approved
  end

  test "options are checked when the resource compiles" do
    assert {:error, _} = AshPlanning.Changes.ApplyCandidate.init(models: [])
    assert {:error, _} = AshPlanning.Changes.ApplyCandidate.init(models: [SlotModel])

    assert {:error, _} =
             AshPlanning.Changes.ApplyCandidate.init(
               models: [SlotModel],
               machinery_actor: {Actors, :machinery, []},
               unseal: :nope
             )

    assert {:ok, _} =
             AshPlanning.Changes.ApplyCandidate.init(
               models: [SlotModel],
               machinery_actor: {Actors, :machinery, []}
             )
  end
end
