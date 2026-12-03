defmodule AshPlanning.EditSet do
  @moduledoc """
  What a plan would write, as data: a list of record edits. Never applied; applying runs
  the model's `apply_plan/3`, which re-authorizes and rechecks its preconditions.

  An edit has the fields the audit log records for a write, plus the old value:

    * `resource`: the Ash resource written (its module name);
    * `record_id`: the primary key, `nil` for a create whose key is assigned when it runs;
    * `action_type`: `:create`, `:update` or `:destroy`;
    * `action`: the action that makes the write;
    * `changes`: per attribute, `%{"old" => _, "new" => _}`. A create has no `"old"`, and a
      destroy has no changes.

  Plain data, JSON-encodable (`encode/1`). An empty set means a preview ran and computed
  no edits; a model with no preview returns `{:error, :no_preview}` instead, never an
  empty set.
  """

  @type edit :: %{
          resource: String.t(),
          record_id: String.t() | nil,
          action_type: :create | :update | :destroy,
          action: String.t(),
          changes: %{optional(String.t()) => %{optional(String.t()) => term()}}
        }

  @type t :: %__MODULE__{edits: [edit()]}

  @enforce_keys [:edits]
  defstruct [:edits]

  @action_types [:create, :update, :destroy]

  @doc """
  The edit set for `edits`, each given with `:resource` (a module or a string),
  `:record_id`, `:action_type`, `:action` and `:changes` (attribute name to `{old, new}`
  for an update, to the new value for a create). Normalised to the plain shape and put in
  a stable order, so one input gives one set.
  """
  @spec new([map()]) :: {:ok, t()} | {:error, {:invalid_edit, map()}}
  def new(edits) when is_list(edits) do
    edits
    |> Enum.reduce_while([], fn edit, acc ->
      case normalise(edit) do
        {:ok, normal} -> {:cont, [normal | acc]}
        :error -> {:halt, {:error, {:invalid_edit, edit}}}
      end
    end)
    |> case do
      {:error, _} = error ->
        error

      normal ->
        {:ok, %__MODULE__{edits: Enum.sort_by(normal, &{&1.resource, &1.record_id, &1.action})}}
    end
  end

  @doc "The set as JSON-shaped data (string keys and values)."
  @spec encode(t()) :: [map()]
  def encode(%__MODULE__{edits: edits}) do
    for edit <- edits do
      %{
        "resource" => edit.resource,
        "record_id" => edit.record_id,
        "action_type" => Atom.to_string(edit.action_type),
        "action" => edit.action,
        "changes" => edit.changes
      }
    end
  end

  defp normalise(%{action_type: type} = edit) when type in @action_types do
    with {:ok, resource} <- name(Map.get(edit, :resource)),
         {:ok, action} <- name(Map.get(edit, :action)),
         {:ok, changes} <- changes(type, Map.get(edit, :changes, %{})) do
      {:ok,
       %{
         resource: resource,
         record_id: id(Map.get(edit, :record_id)),
         action_type: type,
         action: action,
         changes: changes
       }}
    end
  end

  defp normalise(_other), do: :error

  defp name(name) when is_binary(name), do: {:ok, name}
  defp name(name) when is_atom(name) and not is_nil(name), do: {:ok, inspect_name(name)}
  defp name(_other), do: :error

  defp inspect_name(name) do
    case Atom.to_string(name) do
      "Elixir." <> rest -> rest
      other -> other
    end
  end

  defp id(nil), do: nil
  defp id(id), do: to_string(id)

  defp changes(:destroy, changes) when changes in [%{}, []], do: {:ok, %{}}
  defp changes(:destroy, _changes), do: :error

  defp changes(type, changes) when is_map(changes) or is_list(changes) do
    Enum.reduce_while(changes, {:ok, %{}}, fn
      {attribute, {old, new}}, {:ok, acc} when type == :update ->
        {:cont, {:ok, Map.put(acc, to_string(attribute), %{"old" => old, "new" => new})}}

      {attribute, new}, {:ok, acc} when type == :create ->
        {:cont, {:ok, Map.put(acc, to_string(attribute), %{"new" => new})}}

      _other, _acc ->
        {:halt, :error}
    end)
  end

  defp changes(_type, _changes), do: :error
end
