defmodule AshPlanning.EditSetTest do
  use ExUnit.Case, async: true

  alias AshPlanning.EditSet

  @update %{
    resource: AshPlanning.Test.Loop.Slot,
    record_id: "b",
    action_type: :update,
    action: :move,
    changes: [start: {8, 20}]
  }

  test "an edit is normalised to plain data and encodes as JSON" do
    assert {:ok, set} = EditSet.new([@update])

    assert [
             %{
               "resource" => "AshPlanning.Test.Loop.Slot",
               "record_id" => "b",
               "action_type" => "update",
               "action" => "move",
               "changes" => %{"start" => %{"old" => 8, "new" => 20}}
             }
           ] = EditSet.encode(set)

    assert {:ok, _json} = Jason.encode(EditSet.encode(set))
  end

  test "one input gives one set, whatever its order" do
    other = %{@update | record_id: "a"}
    assert EditSet.new([@update, other]) == EditSet.new([other, @update])
  end

  test "a create has new values only and may have no key yet" do
    create = %{
      resource: "Task",
      record_id: nil,
      action_type: :create,
      action: "plan",
      changes: %{start: 3}
    }

    assert {:ok, %EditSet{edits: [%{record_id: nil, changes: %{"start" => %{"new" => 3}}}]}} =
             EditSet.new([create])
  end

  test "a destroy has no changes" do
    destroy = %{
      resource: "Task",
      record_id: "t",
      action_type: :destroy,
      action: "drop",
      changes: %{}
    }

    assert {:ok, %EditSet{edits: [%{changes: %{}}]}} = EditSet.new([destroy])
    assert {:error, {:invalid_edit, _}} = EditSet.new([%{destroy | changes: %{start: 1}}])
  end

  test "an edit that is not an edit is refused, never dropped" do
    for bad <- [
          %{@update | action_type: :upsert},
          %{@update | changes: [start: 20]},
          Map.delete(@update, :resource),
          %{@update | action: nil}
        ] do
      assert {:error, {:invalid_edit, ^bad}} = EditSet.new([@update, bad])
    end
  end

  test "no edits is an empty set, which is a preview that found nothing to write" do
    assert {:ok, %EditSet{edits: []}} = EditSet.new([])
  end
end
