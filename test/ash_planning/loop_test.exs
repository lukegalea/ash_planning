defmodule AshPlanning.LoopTest do
  # The generic loop over the ETS hosts with the scripted backend: prepare, solve, check.
  use ExUnit.Case, async: false

  alias AshPlanning.Loop
  alias AshPlanning.Test.Golden
  alias AshPlanning.Test.Loop.{CheckResult, Fixtures, SlotModel}

  setup do
    Fixtures.reset!()
    a = Fixtures.slot!("a", 8)
    b = Fixtures.slot!("b", 12)
    %{a: a, b: b, version: Fixtures.model_version!()}
  end

  defp solve(run, version, data, extra \\ []) do
    Loop.solve(
      run,
      SlotModel,
      version,
      Fixtures.opts([backend: AshPlanning.Backend.Fake, backend_data: data] ++ extra)
    )
  end

  describe "prepare" do
    test "seals the snapshot into the payload and records the digest", %{version: version} do
      run = Fixtures.prepared!(version)

      assert run.preparation_status == :prepared
      assert run.stats == %{"slots" => 2, "inputs" => 2}
      {:ok, payload} = Loop.payload(run, :problem_payload)
      assert {:ok, snapshot} = AshPlanning.Snapshot.from_payload(payload)
      assert snapshot.digest == run.snapshot_digest
      assert snapshot.purpose == :"planning.personal_week"
      assert snapshot.world == :operational
      assert Enum.map(snapshot.definitions, & &1.kind) == [:mzn, :mzn, :validator]
      assert payload["data"] == %{"n" => 2}
      assert is_binary(snapshot.payload_hash)
    end

    test "an unresolved input is needs_input, named with its reason, and nothing to solve",
         %{a: a, version: version} do
      {:ok, run} =
        Loop.prepare(
          Fixtures.run!(version),
          SlotModel,
          Fixtures.opts(
            model_version: version,
            binding: Fixtures.binding_for(version),
            unresolved: [a.id]
          )
        )

      assert run.preparation_status == :needs_input
      assert run.problem_payload == nil
      assert is_binary(run.snapshot_digest)

      assert [%{"id" => "slot:" <> _, "reason" => "no_start", "status" => "unresolved"}] =
               run.unresolved_inputs
    end

    test "a binding reviewed against another model is definition drift", %{version: version} do
      other = %{version | model_sha256: String.duplicate("f", 64)}

      {:ok, run} =
        Loop.prepare(
          Fixtures.run!(version),
          SlotModel,
          Fixtures.opts(model_version: version, binding: Fixtures.binding_for(other))
        )

      assert run.preparation_status == :preparation_failed
      assert run.stats["reason"] == "definition_drift"
      assert run.stats["label"] == "all"
    end

    test "no binding valid at the cutoff fails preparation", %{version: version} do
      {:ok, run} =
        Loop.prepare(
          Fixtures.run!(version),
          SlotModel,
          Fixtures.opts(model_version: version, binding: fn _ -> {:error, :not_found} end)
        )

      assert run.preparation_status == :preparation_failed
      assert run.stats["reason"] == "binding_unavailable"
    end

    test "a run that is not pending is returned unchanged", %{version: version} do
      run = Fixtures.prepared!(version)
      assert {:ok, ^run} = Loop.prepare(run, SlotModel, Fixtures.opts())
    end

    test "the payload envelope carries the golden digest through JSON" do
      sealed = AshPlanning.Snapshot.seal(Golden.golden_snapshot())
      payload = Jason.decode!(Jason.encode!(%{"snapshot" => AshPlanning.Snapshot.encode(sealed)}))

      assert {:ok, decoded} = AshPlanning.Snapshot.from_payload(payload)
      assert decoded.digest == Golden.digest()
      assert AshPlanning.Snapshot.seal(%{decoded | digest: nil}).digest == Golden.digest()
    end

    test "a tampered or unknown envelope is refused" do
      sealed = AshPlanning.Snapshot.seal(Golden.golden_snapshot())
      encoded = AshPlanning.Snapshot.encode(sealed)

      assert {:error, :snapshot_digest_mismatch} =
               AshPlanning.Snapshot.from_payload(%{
                 "snapshot" => %{encoded | "payload_hash" => "ff66"}
               })

      assert {:error, :snapshot_unreadable} =
               AshPlanning.Snapshot.from_payload(%{
                 "snapshot" => %{encoded | "purpose" => "planning.never_declared_anywhere_x9"}
               })

      assert {:error, :no_snapshot} = AshPlanning.Snapshot.from_payload(%{})
    end
  end

  describe "solve and check" do
    test "an optimal solve proposes every candidate, best first, each checked twice",
         %{a: a, b: b, version: version} do
      run = Fixtures.prepared!(version)

      first = %{"moves" => [%{"id" => a.id, "start" => 10}]}
      second = %{"moves" => [%{"id" => b.id, "start" => 14}, %{"id" => a.id, "start" => 2}]}

      assert {:ok, solved} = solve(run, version, %{fake_candidates: [first, second]})

      assert solved.solve_status == :optimal
      assert solved.complete? and solved.optimality == :optimal
      assert solved.lease_epoch == 1 and solved.lease_expires_at == nil

      assert [best, next] = Fixtures.candidates(run)
      assert Jason.decode!(best.assignments)["moved"] == 2
      assert Jason.decode!(next.assignments)["moved"] == 1
      assert best.check_status == :correct and next.check_status == :correct
      assert best.world == :operational

      results =
        CheckResult |> Ash.read!(authorize?: false) |> Enum.filter(&(&1.candidate_id == best.id))

      assert [
               %{
                 checker_status: :correct,
                 validator_status: :correct,
                 validator_reason: "validator_accepted"
               }
             ] =
               results
    end

    test "one lineage run event per solve, carrying only the snapshot digest facet",
         %{a: a, version: version} do
      AshOpenLineage.Transport.InMemory.clear()
      run = Fixtures.prepared!(version)

      assert {:ok, _} =
               solve(run, version, %{
                 fake_candidates: [%{"moves" => [%{"id" => a.id, "start" => 3}]}]
               })

      assert [event] = AshOpenLineage.Transport.InMemory.events()
      assert event["eventType"] == "COMPLETE"
      assert event["job"]["name"] == "solve_check"
      facet = event["run"]["facets"][AshOpenLineage.Event.snapshot_facet_name()]
      assert facet["digest"] == run.snapshot_digest
      refute inspect(event) =~ a.id
    end

    test "the independent validator's refusal makes the candidate incorrect",
         %{a: a, version: version} do
      run = Fixtures.prepared!(version)

      assert {:ok, _} =
               solve(run, version, %{
                 fake_candidates: [%{"moves" => [%{"id" => a.id, "start" => 200}]}]
               })

      assert [%{check_status: :incorrect} = candidate] = Fixtures.candidates(run)

      assert [%{validator_status: :incorrect, validator_reason: "start_outside_day"}] =
               CheckResult
               |> Ash.read!(authorize?: false)
               |> Enum.filter(&(&1.candidate_id == candidate.id))
    end

    test "a checker that proves the candidate wrong makes it incorrect", %{a: a, version: version} do
      run = Fixtures.prepared!(version)

      assert {:ok, _} =
               solve(
                 run,
                 version,
                 %{fake_candidates: [%{"moves" => [%{"id" => a.id, "start" => 3}]}]},
                 checker_data: %{fake_outcome: :infeasible}
               )

      assert [%{check_status: :incorrect}] = Fixtures.candidates(run)
    end

    test "checking again proposes nothing new", %{a: a, version: version} do
      run = Fixtures.prepared!(version)
      data = %{fake_candidates: [%{"moves" => [%{"id" => a.id, "start" => 3}]}]}
      {:ok, solved} = solve(run, version, data)
      {:ok, payload} = Loop.payload(solved, :problem_payload)
      {:ok, %{"candidates" => backend_candidates}} = Loop.payload(solved, :result_payload)

      assert :ok = Loop.check(solved, payload, backend_candidates, SlotModel, Fixtures.opts())
      assert length(Fixtures.candidates(run)) == 1

      assert length(
               Ash.read!(CheckResult, authorize?: false)
               |> Enum.filter(&(&1.candidate_id == hd(Fixtures.candidates(run)).id))
             ) == 1
    end

    test "an infeasible solve is complete, with no candidates", %{version: version} do
      run = Fixtures.prepared!(version)
      assert {:ok, solved} = solve(run, version, %{fake_outcome: :infeasible})
      assert solved.solve_status == :infeasible and solved.complete?
      assert Fixtures.candidates(run) == []
    end

    test "a timeout with no incumbent is unknown, never infeasible", %{version: version} do
      run = Fixtures.prepared!(version)
      assert {:ok, solved} = solve(run, version, %{fake_outcome: :unknown})
      assert solved.solve_status == :unknown and not solved.complete?
      assert solved.outcome_reason == :time_limit
    end

    test "a backend error is recorded on the solve axes, its message kept out of the row",
         %{version: version} do
      run = Fixtures.prepared!(version)
      assert {:ok, solved} = solve(run, version, %{fake_outcome: {:error, :invalid_model}})
      assert solved.solve_status == :invalid_model
      assert solved.stats["error_kind"] == "invalid_model"
      refute inspect(solved.stats) =~ "fake_error"
    end

    test "a model version whose hashes are not the running model's is refused before the lease" do
      version = Fixtures.model_version!(%{model_sha256: String.duplicate("e", 64)})
      run = Fixtures.prepared!(version)

      # the binding agrees with the version, so preparation passes; the files do not
      assert run.preparation_status == :prepared
      assert {:error, :model_hash_mismatch} = solve(run, version, %{})
      assert Fixtures.reload!(run).lease_epoch == 0
    end
  end

  test "axes: optimality only on a certificate" do
    assert %{solve_status: :feasible, optimality: :none, complete?: false} =
             Loop.axes(%AshPlanning.SolveResult{status: :feasible, outcome_reason: :time_limit})

    assert %{solve_status: :optimal, optimality: :optimal} =
             Loop.axes(%AshPlanning.SolveResult{
               status: :feasible,
               complete?: true,
               optimality: :proven
             })
  end
end
