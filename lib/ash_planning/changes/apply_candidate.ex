defmodule AshPlanning.Changes.ApplyCandidate do
  @moduledoc """
  The apply half of the planning loop, for any `AshPlanning.Model`: a person commits an
  approved, checked candidate behind one fence, and a refused apply is settled the same
  way in every host.

      # in the host's Candidate resource (fragment `AshPlanning.Fragment.Candidate`)
      changes do
        change {AshPlanning.Changes.ApplyCandidate,
                models: [MyApp.Planning.WeeklyRoster],
                machinery_actor: {MyApp.Planning.Machinery, :actor, []}},
               on: [:update],
               where: action_is(:apply)
      end

  The host's Candidate declares `belongs_to :run` and its Run `belongs_to
  :model_version` (the relationships the fragments' plain id columns already imply).
  The actor on the changeset is the person applying; every write is made as them.

  ## Order of events

  The fragment's `apply` validations (approved, correct, current, operational) have
  passed. Inside the action's transaction, before the disposition is written:

    1. **The candidate.** Where the data layer can lock, the candidate row is read
       again `FOR UPDATE` and must still be approved and current: two applies of one
       candidate, or an apply racing a reject or a `mark_stale`, cannot both pass.
    2. **The fence.** The run's problem payload carries the snapshot envelope, its
       digest verified. The model's `current_inputs/2` reads the inputs again now
       (a host that must keep a source still until commit reads it `FOR SHARE` there),
       and `AshPlanning.Fence.check/2` compares them on status, version number and
       content hash. Any drift refuses the apply; nothing is written.
    3. **The writes.** The model's `apply_plan/3`, as the person, in this transaction.
       `{:error, {:refused, error}}` (a validation, an optimistic-lock conflict from a
       concurrent edit) refuses the apply and rolls every write back.
    4. **Settlement.** Drift and a write-time refusal both end the candidate
       `:rejected` AND `:stale`, after the rollback: `mark_stale` (machinery) first,
       then `reject` (the person). The order is forced by the fragment's guards:
       `mark_stale` is refused once a candidate is decided, while `reject` is allowed
       from `:approved` whatever its freshness. Settlement re-reads the candidate, so a
       concurrent decision is respected: a step that is no longer needed is skipped.
       The error is returned either way; never an approved-looking stale row.

  On success the returned candidate carries the model's outcome as metadata
  (`record.__metadata__[:planning_apply]`).

  ## Options

    * `:models` (required): the host's models; the run's model version key picks one.
    * `:machinery_actor` (required): `{module, function, args}` returning the actor
      `mark_stale` runs as.
    * `:unseal`: `{module, function, args}`, called as
      `apply(module, function, [record, field, tenant | args])`, for a host that seals
      `problem_payload`. Default: the attribute as stored.
  """

  use Ash.Resource.Change

  require Ash.Query
  require Logger

  alias AshPlanning.{Fence, Loop, Model}
  alias AshPlanning.Snapshot, as: PlanningSnapshot

  @impl true
  def init(opts) do
    cond do
      not (is_list(opts[:models]) and opts[:models] != []) ->
        {:error, "models must be a non-empty list of AshPlanning.Model modules"}

      not mfa?(opts[:machinery_actor]) ->
        {:error, "machinery_actor must be {module, function, args}"}

      not (is_nil(opts[:unseal]) or mfa?(opts[:unseal])) ->
        {:error, "unseal must be {module, function, args}"}

      true ->
        {:ok, opts}
    end
  end

  @impl true
  def change(changeset, opts, context) do
    changeset
    |> Ash.Changeset.before_action(&write(&1, opts, context))
    |> Ash.Changeset.after_action(&attach_outcome/2)
    |> Ash.Changeset.after_transaction(&settle(&1, &2, opts, context))
  end

  @impl true
  def atomic(_changeset, _opts, _context), do: {:not_atomic, "apply writes other resources"}

  # ── inside the transaction ─────────────────────────────────────────────────

  defp write(changeset, opts, context) do
    candidate = changeset.data
    tenant = changeset.tenant
    apply_context = %{actor: context.actor, tenant: tenant}

    with :ok <- still_applicable(changeset),
         {:ok, run} <- related(changeset.resource, :run, candidate.run_id, tenant),
         {:ok, version} <- related(run.__struct__, :model_version, run.model_version_id, tenant),
         {:ok, model} <- model(opts, version),
         {:ok, payload} <- Loop.payload(run, :problem_payload, unseal: unseal(opts, tenant)),
         {:ok, snapshot} <- PlanningSnapshot.from_payload(payload),
         {:ok, current} <- model.current_inputs(payload, apply_context),
         :ok <- Fence.check(snapshot, current),
         {:ok, outcome} <- model.apply_plan(candidate, payload, apply_context) do
      Ash.Changeset.set_context(changeset, %{planning_outcome: outcome})
    else
      {:moved, message} ->
        refuse(changeset, :disposition, message, :moved)

      {:drift, [first | _]} ->
        refuse(
          changeset,
          :freshness,
          "a source changed since the snapshot (#{first.key}); the candidate is stale",
          :drift
        )

      {:error, {:refused, error}} ->
        refuse(changeset, :assignments, "apply refused: #{reason_text(error)}", :refused)

      {:error, reason} ->
        refuse(changeset, :assignments, "cannot apply: #{reason_text(reason)}", :unreadable)
    end
  end

  # The candidate as committed now, locked where the data layer can, must still be what
  # the validations saw.
  defp still_applicable(changeset) do
    resource = changeset.resource
    id = changeset.data.id

    if Ash.DataLayer.data_layer_can?(resource, {:lock, :for_update}) do
      resource
      |> Ash.Query.filter(id == ^id)
      |> Ash.Query.lock(:for_update)
      |> Ash.read_one(tenant: changeset.tenant, authorize?: false)
      |> case do
        {:ok, %{disposition: :approved, freshness: :current}} ->
          :ok

        {:ok, _moved} ->
          {:moved, "the candidate was decided or went stale while it was being applied"}

        {:error, error} ->
          {:error, error}
      end
    else
      :ok
    end
  end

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

  defp model(opts, version) do
    case Model.for_key(opts[:models], version.key) do
      {:ok, model} -> {:ok, model}
      :error -> {:error, :model_unavailable}
    end
  end

  defp refuse(changeset, field, message, reason) do
    Ash.Changeset.add_error(
      changeset,
      Ash.Error.Changes.InvalidAttribute.exception(
        field: field,
        message: message,
        private_vars: [planning_apply: reason]
      )
    )
  end

  defp attach_outcome(changeset, candidate) do
    case changeset.context[:planning_outcome] do
      nil -> {:ok, candidate}
      outcome -> {:ok, Ash.Resource.put_metadata(candidate, :planning_apply, outcome)}
    end
  end

  # ── after the transaction ──────────────────────────────────────────────────

  defp settle(changeset, {:error, error} = result, opts, context) do
    if refusal(error) in [:drift, :refused] do
      settle_refusal(changeset.resource, changeset.data.id, changeset.tenant, opts, context)
    end

    result
  end

  defp settle(_changeset, result, _opts, _context), do: result

  defp refusal(%{errors: errors}) when is_list(errors), do: Enum.find_value(errors, &refusal/1)
  defp refusal(%{private_vars: vars}) when is_list(vars), do: Keyword.get(vars, :planning_apply)
  defp refusal(_other), do: nil

  # A refused apply ends `:rejected` AND `:stale`. The freshness mark goes first
  # (machinery), then the reject (the person). Each step reads the row as committed, so a
  # decision made meanwhile by someone else is left as it is.
  defp settle_refusal(resource, id, tenant, opts, context) do
    {module, function, args} = opts[:machinery_actor]
    machinery = apply(module, function, args)

    with {:ok, candidate} <- Ash.get(resource, id, tenant: tenant, authorize?: false),
         {:ok, candidate} <- mark_stale(candidate, machinery, tenant),
         {:ok, _settled} <- reject(candidate, context.actor, tenant) do
      :ok
    else
      {:error, error} ->
        Logger.error("planning apply settlement failed: #{reason_text(error)}")
    end
  end

  defp mark_stale(%{disposition: d, freshness: :current} = candidate, actor, tenant)
       when d in [:proposed, :approved],
       do: Loop.update(candidate, :mark_stale, [actor: actor, tenant: tenant], %{})

  defp mark_stale(candidate, _actor, _tenant), do: {:ok, candidate}

  defp reject(%{disposition: d} = candidate, actor, tenant) when d in [:proposed, :approved],
    do: Loop.update(candidate, :reject, [actor: actor, tenant: tenant], %{})

  defp reject(candidate, _actor, _tenant), do: {:ok, candidate}

  # ── helpers ────────────────────────────────────────────────────────────────

  defp unseal(opts, tenant) do
    case opts[:unseal] do
      nil ->
        fn record, field -> {:ok, Map.get(record, field)} end

      {module, function, args} ->
        fn record, field -> apply(module, function, [record, field, tenant | args]) end
    end
  end

  defp mfa?({module, function, args})
       when is_atom(module) and is_atom(function) and is_list(args),
       do: true

  defp mfa?(_other), do: false

  defp reason_text(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp reason_text(%Ash.Changeset{errors: errors}),
    do: Enum.map_join(errors, "; ", &reason_text/1)

  defp reason_text(%{__exception__: true} = error), do: Exception.message(error)
  defp reason_text({:unavailable, what}), do: "#{what} unavailable"
  defp reason_text({reason, _detail}) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_text(_other), do: "refused"
end
