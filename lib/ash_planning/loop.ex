defmodule AshPlanning.Loop do
  @moduledoc """
  The planning loop every host runs, for any `AshPlanning.Model`:

    1. `prepare/3`: the model reads its inputs as of the run's knowledge cutoff; the
       loop pins the binding's definitions (which must agree with the model version's
       own hashes), seals the snapshot envelope and records the run's preparation
       axis through the fragment's `prepare` action.
    2. `solve/4`: the lease (`start`), the model-file hash check against the pinned
       model version, the backend, and the outcome on the run's solve axes
       (`record_result`, fenced by the lease epoch); then `check/5` for a run with an
       answer, and one OpenLineage run event carrying the snapshot digest facet.
    3. `check/5`: every backend candidate is proposed (`Candidate.propose`) and
       checked twice, by the MiniZinc checker and by the model's independent
       validator; the verdicts are recorded (`CheckResult.record`,
       `Candidate.record_check`).
    4. `preview/2`: what an apply would write now, as a pure `AshPlanning.EditSet`.
    5. apply: `AshPlanning.Changes.ApplyCandidate` on the host's `Candidate.apply`,
       behind the one fence (`AshPlanning.Fence`).

  The loop calls the fragments' own actions on the host's resources, as the actor the
  host passes (its machinery actor; never a person). Policies, tenancy, sealing and
  audit stay the host's: what a host seals on write it unseals for the loop with the
  `:unseal` option.

  ## Common options

    * `:actor`: the actor the loop's writes are made as (required).
    * `:tenant`: the tenant, passed to every read and write.
    * `:unseal`: `fn record, field -> {:ok, binary} | {:error, reason} end` for a host
      that seals `problem_payload`, `result_payload` or `assignments`. Default: the
      attribute as stored.
  """

  require Ash.Query
  require Logger

  alias AshOpenLineage.Snapshot
  alias AshOpenLineage.Snapshot.{CanonicalJSON, Definition, Input}
  alias AshPlanning.{Error, Model, Problem, SolveResult}
  alias AshPlanning.Snapshot, as: PlanningSnapshot

  @recordable_reasons [
    :time_limit,
    :solution_timeout,
    :fzn_timeout,
    :memory_limit,
    :resource_governor_unavailable,
    :model_missing,
    :backend_error
  ]

  # ── prepare ──────────────────────────────────────────────────────────────

  @doc """
  Prepares a `:pending` run; any other run is returned unchanged, so a retried job is
  idempotent.

  Options, beyond the common ones: `:model_version` (the run's pinned version,
  required), `:binding` (`fn cutoff -> {:ok, binding} | {:error, reason} end`, the
  binding valid as of the cutoff, required), `:cutoff` (default: the run's own, else
  now) and `:completeness` (the snapshot's declared scope, default
  `:authorized_subset`). The whole keyword list is passed to the model's `build/4`
  and `scope/1`, so a model's own options ride along.

  Outcomes on the run: `:prepared` (every input a `:value`), `:needs_input` (the
  unresolved inputs named with reason codes, the digest recorded, nothing solved) or
  `:preparation_failed` (the reason code in `stats["reason"]`).
  """
  @spec prepare(struct(), module(), keyword()) :: {:ok, struct()} | {:error, term()}
  def prepare(run, model, opts)

  def prepare(%{preparation_status: :pending} = run, model, opts) do
    cutoff = run.knowledge_cutoff || Keyword.get(opts, :cutoff) || DateTime.utc_now()

    run
    |> build(model, opts, cutoff)
    |> record_preparation(run, cutoff, model.scope(opts), opts)
  end

  def prepare(run, _model, _opts), do: {:ok, run}

  @doc """
  The binding's pinned definitions, checked against the model version: its model,
  checker and validator entries must carry the version's hashes, or the binding was
  reviewed against another model (`{:error, :definition_drift}`).
  """
  @spec definitions(map(), map()) :: {:ok, [Definition.t()]} | {:error, :definition_drift}
  def definitions(binding, model_version) do
    selected =
      for entry <- binding.selection || [],
          {:ok, kind} <- [existing_atom(get(entry, :kind))] do
        %Definition{
          kind: kind,
          key: to_string(get(entry, :key)),
          version: to_string(get(entry, :version)),
          content_hash: to_string(get(entry, :content_hash))
        }
      end

    expected = [
      {:mzn, model_version.key, model_version.model_sha256},
      {:mzn, model_version.key <> ".checker", model_version.checker_sha256},
      {:validator, model_version.validator_module, model_version.validator_sha256}
    ]

    agrees? =
      Enum.all?(expected, fn {kind, key, hash} ->
        Enum.any?(selected, &(&1.kind == kind and &1.key == key and &1.content_hash == hash))
      end)

    if agrees?, do: {:ok, selected}, else: {:error, :definition_drift}
  end

  defp build(run, model, opts, cutoff) do
    with {:ok, version} <- fetch_opt(opts, :model_version),
         {:ok, declared} <- model_definition(model, version),
         {:ok, binding_fun} <- fetch_opt(opts, :binding),
         {:ok, binding} <- binding(binding_fun, cutoff),
         {:ok, definitions} <- definitions(binding, version),
         {:ok, built} <- model.build(run, opts, cutoff, definitions) do
      assemble(run, declared, cutoff, built, definitions, opts)
    else
      {:error, reason} -> {:failed, reason}
    end
  end

  defp model_definition(model, version) do
    case Model.definition_for(model, version) do
      {:ok, definition} -> {:ok, definition}
      :error -> {:error, :model_unavailable}
    end
  end

  defp binding(fun, cutoff) when is_function(fun, 1) do
    case fun.(cutoff) do
      {:ok, binding} when not is_nil(binding) -> {:ok, binding}
      _ -> {:error, :binding_unavailable}
    end
  end

  defp assemble(run, declared, cutoff, built, definitions, opts) do
    unresolved = Enum.filter(built.inputs, &(&1.status != :value))
    stats = Map.put(built.stats || %{}, "inputs", length(built.inputs))

    # The binding's definitions first, then any the model resolved while building.
    definitions =
      Enum.uniq_by(
        definitions ++ Map.get(built, :definitions, []),
        &{&1.kind, &1.key, &1.version}
      )

    base = %Snapshot{
      id: run.id,
      purpose: declared.purpose_atom,
      effective_at: built.effective_at,
      knowledge_cutoff: cutoff,
      world: run.world,
      authority: %{
        tenant: tenant_id(opts[:tenant]),
        actor_id: run.requested_actor_id,
        completeness: Keyword.get(opts, :completeness, :authorized_subset)
      },
      inputs: built.inputs,
      definitions: definitions
    }

    cond do
      unresolved != [] ->
        {:needs_input, PlanningSnapshot.seal(base),
         Enum.map(unresolved, &unresolved_entry(&1, built.reasons || %{})), stats}

      is_nil(built.body) ->
        {:failed, :nothing_lowered}

      true ->
        snapshot = PlanningSnapshot.seal(%{base | payload_hash: hash(built.body)})
        payload = Map.put(built.body, "snapshot", PlanningSnapshot.encode(snapshot))
        {:prepared, snapshot, payload, stats}
    end
  end

  defp unresolved_entry(%Input{} = input, reasons) do
    %{
      "id" => input.key,
      "resource" => input.source && to_string(input.source.resource),
      "status" => Atom.to_string(input.status),
      "reason" => Map.get(reasons, input.key, Atom.to_string(input.status))
    }
  end

  defp record_preparation({:prepared, snapshot, payload, stats}, run, cutoff, _scope, opts) do
    update(run, :prepare, opts, %{
      preparation_status: :prepared,
      snapshot_digest: snapshot.digest,
      knowledge_cutoff: cutoff,
      problem_payload: Jason.encode!(payload),
      stats: stats
    })
  end

  defp record_preparation({:needs_input, snapshot, unresolved, stats}, run, cutoff, _scope, opts) do
    update(run, :prepare, opts, %{
      preparation_status: :needs_input,
      snapshot_digest: snapshot.digest,
      knowledge_cutoff: cutoff,
      unresolved_inputs: unresolved,
      stats: stats
    })
  end

  defp record_preparation({:failed, reason}, run, cutoff, scope, opts) do
    update(run, :prepare, opts, %{
      preparation_status: :preparation_failed,
      knowledge_cutoff: cutoff,
      stats: Map.put(scope, "reason", reason_code(reason))
    })
  end

  # ── solve ────────────────────────────────────────────────────────────────

  @doc """
  Solves a `:prepared` run synchronously and records what came back, then checks the
  candidates (`check/5`) when the run has an answer.

  Options, beyond the common ones: `:candidate` and `:check_result` (the host's
  resources, required), `:backend` (default `AshPlanning.Backend.Solverl`),
  `:backend_data` and `:checker_data` (extra problem data, or a function of the
  decoded payload to it; only meaningful to a scripted backend such as
  `AshPlanning.Backend.Fake`), `:await_timeout` (ms, default 120_000) and
  `:lineage_metadata` (transport metadata for the lineage event, default `%{}`).

  The model and checker files' SHA-256 must equal the pinned version's: a model edited
  after it was published is refused (`{:error, :model_hash_mismatch}`) before the lease
  is taken. When checking fails after the result is recorded, the error
  (`{:error, {:candidate, index, reason}}`) is returned and the lineage event is a FAIL;
  `check/5` is idempotent and can be run again over the recorded result.
  """
  @spec solve(struct(), module(), map(), keyword()) :: {:ok, struct()} | {:error, term()}
  def solve(run, model, model_version, opts) do
    opts = Keyword.put_new(opts, :model_version, model_version)
    backend = Keyword.get(opts, :backend, AshPlanning.Backend.Solverl)
    timeout = Keyword.get(opts, :await_timeout, 120_000)

    with {:ok, payload} <- payload(run, :problem_payload, opts),
         {:ok, problem} <- problem(model, model_version, payload, opts),
         {:ok, started} <-
           update(run, :start, opts, %{
             backend: %{"name" => inspect(backend)},
             session_pid: inspect(self())
           }) do
      outcome =
        with {:ok, session} <- backend.start(problem, []) do
          backend.await(session, timeout)
        end

      finish(started, outcome, payload, model, opts)
    end
  end

  defp problem(model, version, payload, opts) do
    with {:ok, definition} <- model_definition(model, version) do
      definition_problem(definition, version, payload, opts)
    end
  end

  defp definition_problem(definition, version, payload, opts) do
    if version.model_sha256 == sha256_file(definition.model_path) and
         version.checker_sha256 == sha256_file(definition.checker_path) do
      profile = version.backend_profile || %{}

      {:ok,
       %Problem{
         model_path: definition.model_path,
         checker_path: definition.checker_path,
         data: Map.merge(payload["data"] || %{}, extra(opts, :backend_data, payload)),
         limits: limits(profile),
         solver: profile["solver"] || "gecode"
       }}
    else
      {:error, :model_hash_mismatch}
    end
  end

  defp finish(run, {:ok, %SolveResult{} = result}, payload, model, opts) do
    candidates = candidates(result)

    attrs =
      result
      |> axes()
      |> Map.merge(%{
        epoch: run.lease_epoch,
        result_payload:
          Jason.encode!(%{"candidates" => Enum.map(candidates, &encode_candidate/1)}),
        stats:
          Map.merge(
            run.stats || %{},
            Map.new(result.stats, fn {k, v} -> {to_string(k), stat(v)} end)
          )
      })

    with {:ok, recorded} <- update(run, :record_result, opts, attrs) do
      outcome =
        if recorded.solve_status in [:optimal, :feasible],
          do: check(recorded, payload, candidates, model, opts),
          else: :no_answer

      emit_lineage(recorded, payload, if(outcome == :ok, do: :complete, else: :fail), opts)

      case outcome do
        {:error, _} = error -> error
        _ -> {:ok, recorded}
      end
    end
  end

  defp finish(run, {:error, %Error{} = error}, payload, _model, opts) do
    # The backend's message can quote the model's own diagnostics: it goes to the log
    # for an operator, never into a column.
    Logger.warning("planning run #{run.id} failed: #{error.kind}: #{error.message}")

    reason =
      case error.kind do
        :resource_governor_unavailable -> :resource_governor_unavailable
        :resource_exhausted -> :memory_limit
        _ -> :backend_error
      end

    emit_lineage(run, payload, :fail, opts)

    update(run, :record_result, opts, %{
      solve_status: if(error.kind == :invalid_model, do: :invalid_model, else: :backend_failed),
      complete?: false,
      optimality: :none,
      outcome_reason: reason,
      epoch: run.lease_epoch,
      stats: Map.put(run.stats || %{}, "error_kind", Atom.to_string(error.kind))
    })
  end

  @doc """
  The run's solve axes for a backend result. `:optimal` only on the backend's
  optimality certificate; a timeout with an incumbent is `:feasible` and incomplete;
  without one, `:unknown`.
  """
  @spec axes(SolveResult.t()) :: map()
  def axes(%SolveResult{status: :infeasible}),
    do: %{solve_status: :infeasible, complete?: true, optimality: :none}

  def axes(%SolveResult{status: :unknown} = r),
    do: %{solve_status: :unknown, complete?: false, optimality: :none, outcome_reason: reason(r)}

  def axes(%SolveResult{status: :feasible, complete?: true, optimality: :proven}),
    do: %{solve_status: :optimal, complete?: true, optimality: :optimal}

  def axes(%SolveResult{status: :feasible, complete?: complete?} = r),
    do: %{
      solve_status: :feasible,
      complete?: complete?,
      optimality: :none,
      outcome_reason: reason(r)
    }

  defp reason(%SolveResult{outcome_reason: reason}) when reason in @recordable_reasons, do: reason
  defp reason(_result), do: nil

  defp candidates(%SolveResult{payload: %{candidates: list}}) when is_list(list), do: list
  defp candidates(_result), do: []

  defp encode_candidate(candidate) do
    %{
      "index" => candidate[:index],
      "data" => candidate[:data],
      "objective" => candidate[:objective] && Decimal.to_string(candidate[:objective]),
      "checker_output" => candidate[:checker_output],
      "checker_ok" => candidate[:checker_ok?]
    }
  end

  # One OpenLineage run per solve/check job (`planning` / `solve_check`), carrying only
  # the snapshot digest facet. Observational: a transport problem is logged and never
  # undoes a recorded result.
  defp emit_lineage(run, payload, type, opts) do
    with {:ok, snapshot} <- PlanningSnapshot.from_payload(payload) do
      event =
        [
          event_type: type,
          job_namespace: "planning",
          job_name: "solve_check",
          inputs: [],
          outputs: [],
          producer_name: "planning.solve_check",
          run_id: AshOpenLineage.run_id(run.id, "planning", "solve_check"),
          correlation_id: run.id
        ]
        |> Kernel.++(if type == :fail, do: [error_message: "solve_check_failed"], else: [])
        |> AshOpenLineage.Event.run_event()
        |> put_in(
          ["run", "facets", AshOpenLineage.Event.snapshot_facet_name()],
          AshOpenLineage.Event.snapshot_facet(snapshot)
        )

      AshOpenLineage.Transport.dispatch(
        AshOpenLineage.transport(),
        event,
        Keyword.get(opts, :lineage_metadata, %{})
      )
    end
  rescue
    error -> Logger.warning("planning lineage emit failed: #{Exception.message(error)}")
  catch
    :exit, reason -> Logger.warning("planning lineage emit failed: #{inspect(reason)}")
  end

  # ── check ────────────────────────────────────────────────────────────────

  @doc """
  Turns a solved run's backend candidates into checked candidate rows.

  For every candidate (best first, indexed from 0): `propose` (the model's `decode/2`,
  `summarize/3` and `obligations/1`), then two verdicts: the MiniZinc checker's (the
  one the backend recorded while solving, else the checker model run through the same
  backend: proven unsatisfiable is `:incorrect`, no answer `:checker_failed`) and the
  model's independent `validate/2` (a raise is `:validator_failed`). A create-only
  `CheckResult` records both; `record_check` records the combination: `:correct` only
  when both are.

  Idempotent per `(run_id, index)`: a candidate already proposed is not proposed again,
  and one already checked is left alone.

  Options: the common ones, `:candidate` and `:check_result` (required), `:backend`
  and `:checker_data` as for `solve/4`, and `:model_version` (the run's pinned
  version: the checker model run when the backend recorded no verdict is that
  version's, `AshPlanning.Model.definition_for/2`).
  """
  @spec check(struct(), map(), [map()], module(), keyword()) :: :ok | {:error, term()}
  def check(run, payload, backend_candidates, model, opts) do
    backend_candidates
    |> Enum.sort_by(&(fetch(&1, :index) || 0), :desc)
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {candidate, position}, :ok ->
      case check_candidate(model, run, payload, candidate, position, opts) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp check_candidate(model, run, payload, candidate, position, opts) do
    data = stringify(fetch(candidate, :data) || %{})

    with {:ok, assignments} <- model.decode(payload, data),
         assignments = model.summarize(assignments, payload, candidate),
         {:ok, row} <- propose(model, run, position, assignments, opts) do
      if row.check_status == :unchecked,
        do: verify(model, payload, row, candidate, assignments, data, opts),
        else: :ok
    else
      {:error, reason} -> {:error, {:candidate, position, reason}}
    end
  end

  defp propose(model, run, position, assignments, opts) do
    resource = Keyword.fetch!(opts, :candidate)
    run_id = run.id

    resource
    |> Ash.Query.filter(run_id == ^run_id and index == ^position)
    |> Ash.read_one(actor: opts[:actor], tenant: opts[:tenant])
    |> case do
      {:ok, nil} ->
        resource
        |> Ash.Changeset.for_create(
          :propose,
          %{
            run_id: run_id,
            index: position,
            assignments: Jason.encode!(assignments),
            unresolved_obligations: model.obligations(assignments)
          },
          actor: opts[:actor],
          tenant: opts[:tenant]
        )
        |> Ash.create()

      other ->
        other
    end
  end

  defp verify(model, payload, row, candidate, assignments, data, opts) do
    {checker_status, checker_reason} = checker_verdict(model, candidate, payload, data, opts)
    {validator_status, validator_reason, details} = validator_verdict(model, payload, assignments)

    with {:ok, _result} <-
           opts
           |> Keyword.fetch!(:check_result)
           |> Ash.Changeset.for_create(
             :record,
             %{
               candidate_id: row.id,
               checker_status: checker_status,
               checker_reason: checker_reason,
               validator_status: validator_status,
               validator_reason: validator_reason,
               checker_output_digest: digest(fetch(candidate, :checker_output)),
               violation_details: Jason.encode!(details)
             },
             actor: opts[:actor],
             tenant: opts[:tenant]
           )
           |> Ash.create(),
         {:ok, _checked} <-
           update(row, :record_check, opts, %{
             check_status: combine(checker_status, validator_status)
           }) do
      :ok
    end
  end

  defp checker_verdict(model, candidate, payload, data, opts) do
    case fetch(candidate, :checker_ok?) do
      true -> {:correct, "checker_accepted"}
      false -> {:incorrect, "checker_rejected"}
      nil -> run_checker(model, payload, data, opts)
    end
  end

  defp run_checker(model, payload, data, opts) do
    case Model.definition_for(model, opts[:model_version]) do
      {:ok, definition} -> run_definition_checker(definition, payload, data, opts)
      :error -> {:checker_failed, "checker_error"}
    end
  end

  defp run_definition_checker(definition, payload, data, opts) do
    backend = Keyword.get(opts, :backend, AshPlanning.Backend.Solverl)

    problem = %Problem{
      model_path: definition.checker_path,
      data:
        (payload["data"] || %{})
        |> Map.merge(data)
        |> Map.merge(extra(opts, :checker_data, payload)),
      limits: %{time_limit_ms: 30_000, memory_bytes: 1_000_000_000}
    }

    with {:ok, session} <- backend.start(problem, []),
         {:ok, %SolveResult{status: status}} <- backend.await(session, 60_000) do
      case status do
        :feasible -> {:correct, "checker_accepted"}
        :infeasible -> {:incorrect, "checker_unsatisfiable"}
        :unknown -> {:checker_failed, "checker_no_answer"}
      end
    else
      _ -> {:checker_failed, "checker_error"}
    end
  end

  defp validator_verdict(model, payload, assignments) do
    case model.validate(payload, assignments) do
      :ok ->
        {:correct, "validator_accepted", []}

      {:error, [%{code: code} | _] = violations} ->
        {:incorrect, Atom.to_string(code), Enum.map(violations, &violation_json/1)}
    end
  rescue
    error -> {:validator_failed, "validator_raised", [%{"error" => inspect(error.__struct__)}]}
  end

  defp violation_json(%{code: code, subject: subject, detail: detail}),
    do: %{"code" => Atom.to_string(code), "subject" => subject, "detail" => stringify(detail)}

  defp combine(:correct, :correct), do: :correct
  defp combine(:checker_failed, _), do: :checker_failed
  defp combine(_, :validator_failed), do: :validator_failed
  defp combine(_, _), do: :incorrect

  # ── payloads ─────────────────────────────────────────────────────────────

  @doc """
  A record's JSON payload field (`:problem_payload`, `:result_payload`,
  `:assignments`) decoded, through the host's `:unseal` when it seals that field.
  Numbers come back as integers or `Decimal`, never floats.
  """
  @spec payload(struct(), atom(), keyword()) :: {:ok, term()} | {:error, term()}
  def payload(record, field, opts \\ []) do
    unseal = Keyword.get(opts, :unseal, fn record, field -> {:ok, Map.get(record, field)} end)

    case unseal.(record, field) do
      {:ok, binary} when is_binary(binary) ->
        case Jason.decode(binary, floats: :decimals) do
          {:ok, decoded} -> {:ok, decoded}
          {:error, _} -> {:error, {:unreadable, field}}
        end

      {:ok, _empty} ->
        {:error, :empty}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ── target and preview ───────────────────────────────────────────────────

  @doc """
  What a candidate's plan is about, read back: its run's model (picked from `:models` by
  the model version's key), the run's problem payload and the snapshot sealed in it,
  its digest verified. Shared by the apply and the preview.

  Options: `:models` as the second argument, `:tenant` and `:unseal` as in the common
  options. Reads as the system: these are the loop's own rows.
  """
  @spec target(struct(), [module()], keyword()) ::
          {:ok, %{model: module(), payload: map(), snapshot: Snapshot.t()}} | {:error, term()}
  def target(candidate, models, opts) do
    tenant = opts[:tenant]

    with {:ok, run} <- related(candidate.__struct__, :run, candidate.run_id, tenant),
         {:ok, version} <- related(run.__struct__, :model_version, run.model_version_id, tenant),
         {:ok, model} <- Model.for_version(models, version) |> model_result(),
         {:ok, payload} <- payload(run, :problem_payload, opts),
         {:ok, snapshot} <- PlanningSnapshot.from_payload(payload) do
      {:ok, %{model: model, payload: payload, snapshot: snapshot}}
    end
  end

  defp model_result({:ok, model}), do: {:ok, model}
  defp model_result(:error), do: {:error, :model_unavailable}

  defp related(resource, relationship, id, tenant) do
    case Ash.Resource.Info.relationship(resource, relationship) do
      %{destination: destination} ->
        case Ash.get(destination, id, tenant: tenant, authorize?: false) do
          {:ok, record} -> {:ok, record}
          {:error, _} -> {:error, {:unavailable, relationship}}
        end

      nil ->
        {:error, {:unavailable, relationship}}
    end
  end

  @doc """
  What applying a candidate would write, now, as an `AshPlanning.EditSet`. Pure: it
  reads and writes nothing, calls no action, and leaves the candidate and the sources as
  they are; the same records give the same set.

  It follows the apply's own path up to the writes: the model, the sealed payload, the
  fence against the inputs as they are now (`{:error, {:drift, entries}}` when the plan
  would be refused as stale), then the model's `edits/3` as the viewer. A candidate that
  is no longer open (`:rejected`, `:applied`, `:superseded`) has nothing to preview
  (`{:error, :decided}`), and a model without `edits/3` has no preview
  (`{:error, :no_preview}`): never an empty set.

  Options: `:models` (required), `:actor` (the viewer; the model reads as them),
  `:tenant` and `:unseal`.
  """
  @spec preview(struct(), keyword()) :: {:ok, AshPlanning.EditSet.t()} | {:error, term()}
  def preview(candidate, opts) do
    context = %{actor: opts[:actor], tenant: opts[:tenant]}

    with :ok <- open(candidate),
         {:ok, models} <- fetch_opt(opts, :models),
         {:ok, %{model: model, payload: payload, snapshot: snapshot}} <-
           target(candidate, models, opts),
         :ok <- previewable(model),
         {:ok, current} <- model.current_inputs(payload, context),
         :ok <- fence(snapshot, current),
         {:ok, edits} <- model.edits(candidate, payload, context) do
      AshPlanning.EditSet.new(edits)
    end
  end

  defp open(%{disposition: disposition}) when disposition in [:proposed, :approved], do: :ok
  defp open(_candidate), do: {:error, :decided}

  defp previewable(model) do
    Code.ensure_loaded(model)
    if function_exported?(model, :edits, 3), do: :ok, else: {:error, :no_preview}
  end

  defp fence(snapshot, current) do
    case AshPlanning.Fence.check(snapshot, current) do
      :ok -> :ok
      {:drift, entries} -> {:error, {:drift, entries}}
    end
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  @doc false
  def update(record, action, opts, params) do
    record
    |> Ash.Changeset.for_update(action, params, actor: opts[:actor], tenant: opts[:tenant])
    |> Ash.update()
  end

  defp fetch_opt(opts, key) do
    case Keyword.fetch(opts, key) do
      {:ok, value} when not is_nil(value) -> {:ok, value}
      _ -> {:error, {:unavailable, key}}
    end
  end

  defp extra(opts, key, payload) do
    case Keyword.get(opts, key) do
      nil -> %{}
      fun when is_function(fun, 1) -> fun.(payload)
      %{} = data -> data
    end
  end

  defp limits(profile) do
    %{
      time_limit_ms: profile["time_limit_ms"],
      solution_timeout_ms: profile["solution_timeout_ms"],
      memory_bytes: profile["memory_bytes"]
    }
    |> Map.reject(fn {_k, v} -> is_nil(v) end)
  end

  defp sha256_file(path) do
    case File.read(path) do
      {:ok, binary} -> :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)
      {:error, _} -> nil
    end
  end

  defp hash(term),
    do: :crypto.hash(:sha256, CanonicalJSON.encode!(term)) |> Base.encode16(case: :lower)

  defp digest(output) when is_binary(output),
    do: :crypto.hash(:sha256, output) |> Base.encode16(case: :lower)

  defp digest(_other), do: nil

  defp reason_code(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_code({:unavailable, what}), do: "#{what}_unavailable"
  defp reason_code({reason, _detail}) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_code(_other), do: "unknown"

  defp tenant_id(nil), do: nil
  defp tenant_id(tenant) when is_binary(tenant), do: tenant
  defp tenant_id(tenant), do: to_string(tenant)

  defp stat(v) when is_atom(v) or is_number(v) or is_binary(v), do: v
  defp stat(v), do: inspect(v)

  defp get(map, key), do: Map.get(map, key, Map.get(map, Atom.to_string(key)))

  defp fetch(%{} = map, key), do: Map.get(map, key, Map.get(map, Atom.to_string(key)))

  defp existing_atom(name) when is_binary(name) do
    {:ok, String.to_existing_atom(name)}
  rescue
    ArgumentError -> :error
  end

  defp existing_atom(name) when is_atom(name) and not is_nil(name), do: {:ok, name}
  defp existing_atom(_other), do: :error

  # JSON-shaped: string keys, Decimals as strings.
  defp stringify(%Decimal{} = d), do: Decimal.to_string(d)

  defp stringify(%{} = map) when not is_struct(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)

  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(other), do: other
end
