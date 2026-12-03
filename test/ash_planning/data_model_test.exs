defmodule AshPlanning.DataModelTest do
  # A model whose files are data (`definition/1`): one module serves every version
  # published for it, through the whole loop.
  use ExUnit.Case, async: false

  alias AshPlanning.{Loop, Model}
  alias AshPlanning.Test.Loop, as: Actors
  alias AshPlanning.Test.Loop.{DataSlotModel, Fixtures, SlotModel}

  setup do
    Fixtures.reset!()
    a = Fixtures.slot!("a", 8)
    key = "data_slots_#{System.unique_integer([:positive])}"
    %{a: a, version: Fixtures.model_version!(%{key: key})}
  end

  defp prepared!(version) do
    {:ok, run} =
      Loop.prepare(
        Fixtures.run!(version),
        DataSlotModel,
        Fixtures.opts(model_version: version, binding: Fixtures.binding_for(version))
      )

    run
  end

  defp candidate!(version, moves, opts \\ []) do
    run = prepared!(version)

    {:ok, _solved} =
      Loop.solve(
        run,
        DataSlotModel,
        version,
        Fixtures.opts(
          [
            backend: AshPlanning.Backend.Fake,
            backend_data: %{fake_candidates: [%{"moves" => moves}]}
          ] ++ opts
        )
      )

    {run, Fixtures.candidates(run)}
  end

  describe "finding the model" do
    test "a declared model by its key, a data model by its version", %{version: version} do
      models = [SlotModel, DataSlotModel]

      assert {:ok, SlotModel} = Model.for_version(models, %{key: "slots"})
      assert {:ok, DataSlotModel} = Model.for_version(models, version)
      assert :error = Model.for_version(models, %{key: "elsewhere"})
      assert :error = Model.for_version([SlotModel], version)
    end

    test "for_key finds only declared models", %{version: version} do
      assert :error = Model.for_key([DataSlotModel], version.key)
    end

    test "the definition for a version is the version's own", %{version: version} do
      assert {:ok, %{key: key, purpose_atom: :"planning.personal_week"}} =
               Model.definition_for(DataSlotModel, version)

      assert key == version.key
      assert :error = Model.definition_for(DataSlotModel, %{key: "elsewhere"})
      assert :error = Model.definition_for(DataSlotModel, nil)
      assert {:ok, %{key: "slots"}} = Model.definition_for(SlotModel, nil)
    end
  end

  describe "the loop" do
    test "prepares, pinning the model's own definitions after the binding's",
         %{version: version} do
      run = prepared!(version)

      assert run.preparation_status == :prepared
      {:ok, payload} = Loop.payload(run, :problem_payload)
      {:ok, snapshot} = AshPlanning.Snapshot.from_payload(payload)

      assert Enum.map(snapshot.definitions, & &1.kind) == [:mzn, :mzn, :validator, :dmn]
      assert List.last(snapshot.definitions) == DataSlotModel.rules()
    end

    test "a version the model does not serve fails preparation", %{version: version} do
      other = %{version | key: "elsewhere"}

      {:ok, run} =
        Loop.prepare(
          Fixtures.run!(version),
          DataSlotModel,
          Fixtures.opts(model_version: other, binding: Fixtures.binding_for(other))
        )

      assert run.preparation_status == :preparation_failed
      assert run.stats["reason"] == "model_unavailable"
    end

    test "solves, then runs the version's checker when the backend recorded no verdict", %{
      a: a,
      version: version
    } do
      {run, [candidate]} = candidate!(version, [%{"id" => a.id, "start" => 9}])

      assert Fixtures.reload!(run).solve_status in [:optimal, :feasible]
      assert candidate.check_status == :correct
    end

    test "previews and applies a candidate found by its version", %{a: a, version: version} do
      {_run, [candidate]} = candidate!(version, [%{"id" => a.id, "start" => 9}])

      approved =
        candidate
        |> Ash.Changeset.for_update(:approve, %{}, actor: Actors.person())
        |> Ash.update!(authorize?: false)

      assert {:ok, %{edits: [%{record_id: id, action: "move"}]}} =
               Loop.preview(approved,
                 models: [SlotModel, DataSlotModel],
                 actor: Actors.person()
               )

      assert id == a.id
      assert {:ok, applied} = Fixtures.apply(approved)
      assert applied.disposition == :applied
      assert Fixtures.reload!(a).start == 9
    end
  end
end
