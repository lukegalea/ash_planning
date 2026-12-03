defmodule AshPlanning.Snapshot do
  @moduledoc """
  Consumption helpers over `AshOpenLineage.Snapshot`, used by snapshot builders and
  check pipelines. The snapshot carries references and hashes only; these helpers read
  and verify, they never fetch resource payloads.
  """

  alias AshOpenLineage.Snapshot
  alias AshOpenLineage.Snapshot.{Definition, Input}

  @worlds %{"operational" => :operational, "scenario" => :scenario}

  @doc "Returns the snapshot with its digest computed."
  @spec seal(Snapshot.t()) :: Snapshot.t()
  def seal(%Snapshot{} = snapshot), do: Snapshot.put_digest(snapshot)

  @doc "The stored digest (nil if unsealed)."
  @spec digest(Snapshot.t()) :: String.t() | nil
  def digest(%Snapshot{digest: digest}), do: digest

  @doc "True when the stored digest equals the recomputed one."
  @spec verify(Snapshot.t()) :: boolean()
  def verify(%Snapshot{digest: digest} = snapshot) when is_binary(digest),
    do: Snapshot.put_digest(snapshot).digest == digest

  def verify(%Snapshot{}), do: false

  @doc "All pinned definitions, optionally of one `kind`."
  @spec definitions(Snapshot.t(), atom() | nil) :: [Definition.t()]
  def definitions(%Snapshot{definitions: defs}, kind \\ nil) do
    Enum.filter(defs || [], &(is_nil(kind) or &1.kind == kind))
  end

  @doc "The pinned definition for `(kind, key)`, or nil."
  @spec definition(Snapshot.t(), atom(), String.t()) :: Definition.t() | nil
  def definition(%Snapshot{} = snapshot, kind, key),
    do: Enum.find(definitions(snapshot, kind), &(&1.key == key))

  @doc "All inputs, optionally filtered by `:role` and/or `:status`."
  @spec inputs(Snapshot.t(), keyword()) :: [Input.t()]
  def inputs(%Snapshot{inputs: inputs}, filters \\ []) do
    role = Keyword.get(filters, :role)
    status = Keyword.get(filters, :status)

    Enum.filter(inputs || [], fn i ->
      (is_nil(role) or i.role == role) and (is_nil(status) or i.status == status)
    end)
  end

  @doc "Inputs that are not `:value` — what a builder surfaces as needing input."
  @spec unresolved_inputs(Snapshot.t()) :: [Input.t()]
  def unresolved_inputs(%Snapshot{inputs: inputs}),
    do: Enum.reject(inputs || [], &(&1.status == :value))

  @doc "True when every input is a resolved `:value`."
  @spec complete?(Snapshot.t()) :: boolean()
  def complete?(%Snapshot{} = snapshot), do: unresolved_inputs(snapshot) == []

  @doc "`{resource, id, version_number}` source references of resolved inputs (apply-time drift check)."
  @spec sources(Snapshot.t()) :: [map()]
  def sources(%Snapshot{inputs: inputs}),
    do: for(%Input{source: %{} = s} <- inputs || [], do: s)

  @doc """
  The envelope as a JSON-ready map with string keys, digest included. This is what a
  problem payload carries under `"snapshot"`: references and hashes only.
  """
  @spec encode(Snapshot.t()) :: map()
  def encode(%Snapshot{} = s) do
    %{
      "id" => s.id,
      "purpose" => Atom.to_string(s.purpose),
      "effective_at" => DateTime.to_iso8601(s.effective_at),
      "knowledge_cutoff" => DateTime.to_iso8601(s.knowledge_cutoff),
      "world" => Atom.to_string(s.world),
      "authority" => %{
        "tenant" => s.authority.tenant,
        "actor_id" => s.authority.actor_id,
        "completeness" => Atom.to_string(s.authority.completeness)
      },
      "inputs" => Enum.map(s.inputs || [], &encode_input/1),
      "definitions" => Enum.map(s.definitions || [], &encode_definition/1),
      "payload_hash" => s.payload_hash,
      "digest" => s.digest
    }
  end

  @doc """
  Reads an `encode/1` map back. Atoms (purpose, roles, statuses, kinds, completeness)
  are only ever looked up, never created: an envelope naming one the running code does
  not know is `{:error, :snapshot_unreadable}`. The digest is carried, not checked; see
  `from_payload/1`.
  """
  @spec decode(map()) :: {:ok, Snapshot.t()} | {:error, :snapshot_unreadable}
  def decode(%{} = map) do
    with {:ok, purpose} <- existing_atom(map["purpose"]),
         {:ok, world} <- Map.fetch(@worlds, map["world"]),
         {:ok, completeness} <- existing_atom(get_in(map, ["authority", "completeness"])),
         {:ok, effective_at, _} <- DateTime.from_iso8601(to_string(map["effective_at"])),
         {:ok, cutoff, _} <- DateTime.from_iso8601(to_string(map["knowledge_cutoff"])),
         {:ok, inputs} <- decode_list(map["inputs"], &decode_input/1),
         {:ok, definitions} <- decode_list(map["definitions"], &decode_definition/1) do
      {:ok,
       %Snapshot{
         id: map["id"],
         purpose: purpose,
         effective_at: effective_at,
         knowledge_cutoff: cutoff,
         world: world,
         authority: %{
           tenant: get_in(map, ["authority", "tenant"]),
           actor_id: get_in(map, ["authority", "actor_id"]),
           completeness: completeness
         },
         inputs: inputs,
         definitions: definitions,
         payload_hash: map["payload_hash"],
         digest: map["digest"]
       }}
    else
      _ -> {:error, :snapshot_unreadable}
    end
  end

  def decode(_other), do: {:error, :snapshot_unreadable}

  @doc """
  The envelope a problem payload carries under `"snapshot"`, decoded and its digest
  **verified**. `{:error, :no_snapshot}`, `{:error, :snapshot_unreadable}` or
  `{:error, :snapshot_digest_mismatch}` otherwise.
  """
  @spec from_payload(map()) :: {:ok, Snapshot.t()} | {:error, atom()}
  def from_payload(%{"snapshot" => %{} = map}) do
    with {:ok, snapshot} <- decode(map) do
      if verify(snapshot), do: {:ok, snapshot}, else: {:error, :snapshot_digest_mismatch}
    end
  end

  def from_payload(_payload), do: {:error, :no_snapshot}

  defp encode_input(%Input{} = i) do
    %{
      "key" => i.key,
      "role" => Atom.to_string(i.role),
      "status" => Atom.to_string(i.status),
      "source" =>
        i.source &&
          %{
            "resource" => to_string(i.source.resource),
            "id" => i.source.id,
            "version_number" => i.source.version_number
          },
      "content_hash" => i.content_hash
    }
  end

  defp encode_definition(%Definition{} = d) do
    %{
      "kind" => Atom.to_string(d.kind),
      "key" => d.key,
      "version" => d.version,
      "content_hash" => d.content_hash
    }
  end

  defp decode_input(%{} = i) do
    with {:ok, role} <- existing_atom(i["role"]),
         {:ok, status} <- existing_atom(i["status"]) do
      source =
        case i["source"] do
          %{"resource" => r, "id" => id, "version_number" => v} ->
            %{resource: r, id: id, version_number: v}

          _ ->
            nil
        end

      {:ok,
       %Input{
         key: i["key"],
         role: role,
         status: status,
         source: source,
         content_hash: i["content_hash"]
       }}
    end
  end

  defp decode_input(_other), do: :error

  defp decode_definition(%{} = d) do
    with {:ok, kind} <- existing_atom(d["kind"]) do
      {:ok,
       %Definition{
         kind: kind,
         key: d["key"],
         version: d["version"],
         content_hash: d["content_hash"]
       }}
    end
  end

  defp decode_definition(_other), do: :error

  defp decode_list(list, fun) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, decoded} -> {:cont, {:ok, [decoded | acc]}}
        _ -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      :error -> :error
    end
  end

  defp decode_list(_other, _fun), do: :error

  defp existing_atom(name) when is_binary(name) do
    {:ok, String.to_existing_atom(name)}
  rescue
    ArgumentError -> :error
  end

  defp existing_atom(_other), do: :error
end
