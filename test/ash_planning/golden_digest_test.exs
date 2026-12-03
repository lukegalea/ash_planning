defmodule AshPlanning.GoldenDigestTest do
  # The Wave-1 cross-host golden fixture, rebuilt from the envelope in
  # ash_open_lineage's snapshot_canonical_json_test (synthetic values). Every host that
  # consumes the snapshot contract must reproduce this digest.
  use ExUnit.Case, async: true

  @golden_digest "2be6f74cd9c618c1c0d0513b1acada801eda16113e21e6f33b86d542b73c036d"

  defdelegate golden_snapshot, to: AshPlanning.Test.Golden

  test "golden digest reproduces through AshPlanning.Snapshot" do
    sealed = AshPlanning.Snapshot.seal(golden_snapshot())
    assert AshPlanning.Snapshot.digest(sealed) == @golden_digest
    assert AshPlanning.Snapshot.verify(sealed)
  end

  test "tampering breaks verification" do
    sealed = AshPlanning.Snapshot.seal(golden_snapshot())
    refute AshPlanning.Snapshot.verify(%{sealed | payload_hash: "ff66"})
    refute AshPlanning.Snapshot.verify(golden_snapshot())
  end

  test "consumption accessors" do
    snap = golden_snapshot()
    assert [%{key: "personal_week"}] = AshPlanning.Snapshot.definitions(snap, :mzn)

    assert %{content_hash: "cc33"} =
             AshPlanning.Snapshot.definition(snap, :dmn, "canonical.planning_requirements")

    assert length(AshPlanning.Snapshot.inputs(snap, role: :demand)) == 1
    assert [%{status: :unresolved}] = AshPlanning.Snapshot.unresolved_inputs(snap)
    refute AshPlanning.Snapshot.complete?(snap)
    assert [%{id: "task-1"}, %{id: "pol-9"}] = AshPlanning.Snapshot.sources(snap)
  end
end
