defmodule AshPlanning.Test.Loop.Fixtures do
  @moduledoc false
  # Builds the loop's rows on the ETS hosts: slots, a published model version, a
  # binding selection that agrees with it, a requested run, and a run taken as far as an
  # approved candidate.

  alias AshPlanning.Loop
  alias AshPlanning.Test.Loop, as: Actors
  alias AshPlanning.Test.Loop.{Candidate, CheckResult, ModelVersion, Run, Slot, SlotModel}

  # The fixture model reads every slot, so each test starts with none.
  def reset! do
    Slot |> Ash.read!(authorize?: false) |> Enum.each(&Ash.destroy!(&1, authorize?: false))
  end

  def slot!(label, start) do
    Slot
    |> Ash.Changeset.for_create(:create, %{label: label, start: start})
    |> Ash.create!(authorize?: false)
  end

  def model_version!(overrides \\ %{}) do
    definition = SlotModel.definition()

    ModelVersion
    |> Ash.Changeset.for_create(
      :draft,
      Map.merge(
        %{
          key: definition.key,
          version: System.unique_integer([:positive]),
          model_sha256: definition.model_sha256,
          checker_sha256: definition.checker_sha256,
          validator_module: inspect(definition.validator),
          validator_sha256: definition.validator_sha256,
          backend_profile: definition.backend_profile,
          capabilities: definition.capabilities
        },
        overrides
      )
    )
    |> Ash.create!(authorize?: false)
    |> Ash.Changeset.for_update(:publish, %{})
    |> Ash.update!(authorize?: false)
  end

  def selection(version) do
    [
      %{
        "kind" => "mzn",
        "key" => version.key,
        "version" => "1",
        "content_hash" => version.model_sha256
      },
      %{
        "kind" => "mzn",
        "key" => version.key <> ".checker",
        "version" => "1",
        "content_hash" => version.checker_sha256
      },
      %{
        "kind" => "validator",
        "key" => version.validator_module,
        "version" => "1",
        "content_hash" => version.validator_sha256
      }
    ]
  end

  def binding_for(version), do: fn _cutoff -> {:ok, %{selection: selection(version)}} end

  def run!(version, attrs \\ %{}) do
    Run
    |> Ash.Changeset.for_create(
      :request,
      Map.merge(%{binding_id: Ecto.UUID.generate(), model_version_id: version.id}, attrs),
      actor: Actors.person()
    )
    |> Ash.create!(authorize?: false)
  end

  def opts(extra \\ []) do
    Keyword.merge(
      [actor: Actors.machinery(), candidate: Candidate, check_result: CheckResult],
      extra
    )
  end

  def prepared!(version, extra \\ []) do
    {:ok, run} =
      Loop.prepare(
        run!(version, Keyword.get(extra, :run, %{})),
        SlotModel,
        opts(model_version: version, binding: binding_for(version))
      )

    run
  end

  @doc "A solved run whose best candidate moves `moves` and is approved by `approver`."
  def approved!(moves, approver \\ Actors.person()) do
    version = model_version!()
    run = prepared!(version)

    {:ok, _solved} =
      Loop.solve(
        run,
        SlotModel,
        version,
        opts(
          backend: AshPlanning.Backend.Fake,
          backend_data: %{fake_candidates: [%{"moves" => moves}]}
        )
      )

    [candidate] = candidates(run)

    candidate
    |> Ash.Changeset.for_update(:approve, %{}, actor: approver)
    |> Ash.update!(authorize?: false)
  end

  def candidates(run) do
    run_id = run.id

    Candidate
    |> Ash.read!(authorize?: false)
    |> Enum.filter(&(&1.run_id == run_id))
    |> Enum.sort_by(& &1.index)
  end

  def apply(candidate, actor \\ Actors.person()) do
    candidate
    |> Ash.Changeset.for_update(:apply, %{}, actor: actor)
    |> Ash.update(authorize?: false)
  end

  def reload!(record), do: Ash.get!(record.__struct__, record.id, authorize?: false)
end
