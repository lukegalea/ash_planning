defmodule AshPlanning.Test.Golden do
  @moduledoc false
  # The cross-host golden snapshot (synthetic values), shared by the digest, fence and
  # loop tests. Every host that consumes the snapshot contract reproduces its digest.

  alias AshOpenLineage.Snapshot

  @golden_digest "2be6f74cd9c618c1c0d0513b1acada801eda16113e21e6f33b86d542b73c036d"

  def digest, do: @golden_digest

  def golden_snapshot do
    {:ok, eff, _} = DateTime.from_iso8601("2026-11-05T08:30:00.123456Z")
    {:ok, cut, _} = DateTime.from_iso8601("2026-11-04T22:00:00.000000Z")

    %Snapshot{
      id: "019a2c7e-4b1d-7c2e-9f3a-5d6e7f8a9b0c",
      purpose: :"planning.personal_week",
      effective_at: eff,
      knowledge_cutoff: cut,
      world: :operational,
      authority: %{tenant: "t-demo-01", actor_id: "usr-042", completeness: :full},
      inputs: [
        %Snapshot.Input{
          key: "task.alpha",
          role: :demand,
          status: :value,
          source: %{resource: "Task", id: "task-1", version_number: 7},
          content_hash: "aa11"
        },
        %Snapshot.Input{
          key: "policy.hours",
          role: :parameter,
          status: :value,
          source: %{resource: "Policy", id: "pol-9", version_number: 2},
          content_hash: "bb22"
        },
        %Snapshot.Input{
          key: "policy.hours",
          role: :constraint,
          status: :unresolved,
          source: nil,
          content_hash: nil
        }
      ],
      definitions: [
        %Snapshot.Definition{
          kind: :dmn,
          key: "canonical.planning_requirements",
          version: "1.0.0",
          content_hash: "cc33"
        },
        %Snapshot.Definition{kind: :mzn, key: "personal_week", version: "3", content_hash: "dd44"}
      ],
      payload_hash: "ee55"
    }
  end
end
