defmodule AshPlanning.FenceTest do
  use ExUnit.Case, async: true

  alias AshOpenLineage.Snapshot.Input
  alias AshPlanning.Fence
  alias AshPlanning.Test.Golden

  defp input(key, role, version, hash, status \\ :value) do
    %Input{
      key: key,
      role: role,
      status: status,
      source: %{resource: "Row", id: key, version_number: version},
      content_hash: hash
    }
  end

  defp pinned(inputs), do: %{Golden.golden_snapshot() | inputs: inputs}

  test "the pin holds when every input reads the same" do
    inputs = [input("a", :demand, 1, "h1"), input("b", :parameter, 3, "h2")]
    assert :ok = Fence.check(pinned(inputs), inputs)
  end

  test "a moved version number is drift, even when the content hash did not move" do
    snapshot = pinned([input("a", :demand, 1, "h1")])

    assert {:drift, [%{key: "a", role: :demand, reason: :changed} = d]} =
             Fence.check(snapshot, [input("a", :demand, 2, "h1")])

    assert d.pinned.version_number == 1 and d.current.version_number == 2
  end

  test "a moved content hash is drift, even when the version number did not move" do
    snapshot = pinned([input("a", :demand, 1, "h1")])

    assert {:drift, [%{key: "a", reason: :changed}]} =
             Fence.check(snapshot, [input("a", :demand, 1, "h9")])
  end

  test "a status change is drift" do
    snapshot = pinned([input("a", :demand, 1, "h1")])

    assert {:drift, [%{key: "a", reason: :changed}]} =
             Fence.check(snapshot, [input("a", :demand, 1, "h1", :invalid)])
  end

  test "a pinned input that is gone is missing; one that appeared in scope is added" do
    snapshot = pinned([input("a", :demand, 1, "h1"), input("b", :demand, 1, "h2")])

    assert {:drift, drift} =
             Fence.check(snapshot, [input("b", :demand, 1, "h2"), input("c", :demand, 1, "h3")])

    assert [%{key: "a", reason: :missing, current: nil}, %{key: "c", reason: :added, pinned: nil}] =
             drift
  end

  test "inputs are matched by role and key: the same key under two roles does not collide" do
    inputs = [input("policy", :parameter, 1, "p"), input("policy", :constraint, 1, "c")]
    assert :ok = Fence.check(pinned(inputs), Enum.reverse(inputs))

    assert {:drift, [%{key: "policy", role: :constraint, reason: :changed}]} =
             Fence.check(pinned(inputs), [
               input("policy", :parameter, 1, "p"),
               input("policy", :constraint, 1, "moved")
             ])
  end

  test "drift is reported in the pinned order, then additions sorted" do
    snapshot = pinned([input("z", :demand, 1, "h"), input("a", :demand, 1, "h")])

    assert {:drift, drift} =
             Fence.check(snapshot, [
               input("a", :demand, 2, "h"),
               input("z", :demand, 2, "h"),
               input("y", :demand, 1, "h"),
               input("x", :demand, 1, "h")
             ])

    assert Enum.map(drift, &{&1.key, &1.reason}) ==
             [{"z", :changed}, {"a", :changed}, {"x", :added}, {"y", :added}]
  end

  test "the golden snapshot's own inputs hold against themselves" do
    snapshot = Golden.golden_snapshot()
    assert :ok = Fence.check(snapshot, snapshot.inputs)
  end
end
