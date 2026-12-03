defmodule AshPlanning.Test.Loop.Domain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshPlanning.Test.Loop.Slot
    resource AshPlanning.Test.Loop.ModelVersion
    resource AshPlanning.Test.Loop.Run
    resource AshPlanning.Test.Loop.Candidate
    resource AshPlanning.Test.Loop.CheckResult
  end
end

defmodule AshPlanning.Test.Loop.Slot do
  @moduledoc false
  # A synthetic operational row a plan reads and writes: a slot with a start and a
  # version number that every write bumps.
  use Ash.Resource,
    domain: AshPlanning.Test.Loop.Domain,
    data_layer: Ash.DataLayer.Ets,
    notifiers: [AshPlanning.Test.Loop.WriteLog]

  attributes do
    uuid_primary_key :id
    attribute :label, :string, allow_nil?: false, public?: true
    attribute :start, :integer, allow_nil?: false, public?: true
    attribute :version_number, :integer, allow_nil?: false, default: 1, public?: true
  end

  actions do
    defaults [:read, :destroy]

    create :create do
      accept [:label, :start]
    end

    update :move do
      accept [:start]
      require_atomic? false

      change fn changeset, _ ->
        Ash.Changeset.force_change_attribute(
          changeset,
          :version_number,
          changeset.data.version_number + 1
        )
      end
    end
  end
end

defmodule AshPlanning.Test.Loop.WriteLog do
  @moduledoc false
  # What a write recorded, as the audit log would: the resource, the key, the action and
  # its type, and each changed attribute's old and new value. A property test compares a
  # preview with this.
  use Ash.Notifier

  @impl true
  def notify(%Ash.Notifier.Notification{} = notification) do
    %{data: data, changeset: changeset} = notification

    changes =
      for {attribute, new} <- changeset.attributes,
          {:ok, old} = Map.fetch(changeset.data, attribute),
          old != new,
          into: %{},
          do: {attribute, {old, new}}

    AshPlanning.Test.Loop.record_write(%{
      resource: notification.resource,
      record_id: data.id,
      action_type: notification.action.type,
      action: notification.action.name,
      changes: changes
    })

    :ok
  end
end

defmodule AshPlanning.Test.Loop.ModelVersion do
  @moduledoc false
  use Ash.Resource,
    domain: AshPlanning.Test.Loop.Domain,
    data_layer: Ash.DataLayer.Ets,
    fragments: [AshPlanning.Fragment.ModelVersion]
end

defmodule AshPlanning.Test.Loop.Run do
  @moduledoc false
  use Ash.Resource,
    domain: AshPlanning.Test.Loop.Domain,
    data_layer: Ash.DataLayer.Ets,
    fragments: [AshPlanning.Fragment.Run]

  relationships do
    belongs_to :model_version, AshPlanning.Test.Loop.ModelVersion do
      define_attribute? false
      source_attribute :model_version_id
    end
  end
end

defmodule AshPlanning.Test.Loop.Candidate do
  @moduledoc false
  use Ash.Resource,
    domain: AshPlanning.Test.Loop.Domain,
    data_layer: Ash.DataLayer.Ets,
    fragments: [AshPlanning.Fragment.Candidate]

  relationships do
    belongs_to :run, AshPlanning.Test.Loop.Run do
      define_attribute? false
      source_attribute :run_id
    end
  end

  changes do
    change AshPlanning.Test.Loop.LogDecision, on: [:update]

    change {AshPlanning.Changes.ApplyCandidate,
            models: [AshPlanning.Test.Loop.SlotModel, AshPlanning.Test.Loop.DataSlotModel],
            machinery_actor: {AshPlanning.Test.Loop, :machinery, []}},
           on: [:update],
           where: action_is(:apply)
  end
end

defmodule AshPlanning.Test.Loop.CheckResult do
  @moduledoc false
  use Ash.Resource,
    domain: AshPlanning.Test.Loop.Domain,
    data_layer: Ash.DataLayer.Ets,
    fragments: [AshPlanning.Fragment.CheckResult]
end

defmodule AshPlanning.Test.Loop.LogDecision do
  @moduledoc false
  # Records `{action, actor id}` for every committed candidate update, in commit order,
  # so a test can read the settlement order.
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.after_action(changeset, fn changeset, result ->
      actor_id = context.actor && context.actor.id
      AshPlanning.Test.Loop.log({changeset.action.name, actor_id})
      {:ok, result}
    end)
  end

  @impl true
  def atomic(changeset, opts, context), do: {:ok, change(changeset, opts, context)}
end

defmodule AshPlanning.Test.Loop do
  @moduledoc false
  # Actors and the decision log for the loop tests.

  @machinery_id "00000000-0000-4000-8000-000000000001"

  def machinery, do: %{id: @machinery_id, kind: :machinery}
  def person(n \\ 2), do: %{id: "00000000-0000-4000-8000-00000000000#{n}", kind: :person}

  def start_log, do: Agent.start_link(fn -> [] end, name: __MODULE__.Log)

  def start_writes, do: Agent.start_link(fn -> [] end, name: __MODULE__.Writes)

  def record_write(write),
    do: if(Process.whereis(__MODULE__.Writes), do: Agent.update(__MODULE__.Writes, &[write | &1]))

  def writes, do: Agent.get(__MODULE__.Writes, &Enum.reverse/1)

  def log(entry) do
    if Process.whereis(__MODULE__.Log), do: Agent.update(__MODULE__.Log, &[entry | &1])
  end

  def decisions do
    if Process.whereis(__MODULE__.Log),
      do: Agent.get(__MODULE__.Log, &Enum.reverse/1),
      else: []
  end
end
