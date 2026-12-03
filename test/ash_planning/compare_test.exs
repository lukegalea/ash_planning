defmodule AshPlanning.CompareTest do
  use ExUnit.Case, async: true

  alias AshPlanning.Compare

  defp snap(name, runs), do: elem(Compare.snapshot(name, runs), 1)

  describe "what is refused or left out" do
    test "no common key is no result" do
      assert {:error, :no_pairs} =
               Compare.paired(snap("a", [{1, {:ok, 1.0}}]), snap("b", [{2, {:ok, 1.0}}]))
    end

    test "an errored run is dropped from both sides' pairing and listed with its reason" do
      base = snap("base", [{1, {:ok, 1.0}}, {2, {:error, :timeout}}, {3, {:ok, 3.0}}])
      alt = snap("alt", [{1, {:ok, 2.0}}, {2, {:ok, 9.0}}, {3, {:ok, 5.0}}])

      assert {:ok, result} = Compare.paired(base, alt)
      assert result.pairs == 2
      assert result.mean_difference == 1.5

      assert result.dropped == [
               %{key: 2, side: :alt, reason: {:other_side_errored, :timeout}},
               %{key: 2, side: :base, reason: {:errored, :timeout}}
             ]
    end

    test "a key present on one side only is listed" do
      base = snap("base", [{1, {:ok, 1.0}}, {2, {:ok, 2.0}}, {3, {:ok, 3.0}}])
      alt = snap("alt", [{1, {:ok, 1.0}}, {2, {:ok, 2.0}}, {4, {:ok, 4.0}}])
      {:ok, result} = Compare.paired(base, alt)

      assert result.dropped == [
               %{key: 3, side: :base, reason: :missing_on_other_side},
               %{key: 4, side: :alt, reason: :missing_on_other_side}
             ]
    end

    test "a value that is not a number is an errored run" do
      snapshot = snap("a", [{1, {:ok, "7"}}, {2, {:ok, nil}}, {3, 3}])
      assert snapshot.values == %{3 => 3}
      assert snapshot.errored == %{1 => :not_a_number, 2 => :not_a_number}
    end

    test "a repeated key is refused" do
      assert {:error, {:duplicate_key, 1}} =
               Compare.snapshot("a", [{1, {:ok, 1.0}}, {1, {:ok, 2.0}}])
    end

    test "an unnamed scenario is refused" do
      assert {:error, {:invalid_scenario, ""}} = Compare.snapshot("", [])
      assert {:error, {:invalid_scenario, :a}} = Compare.snapshot(:a, [])
    end

    test "an unknown level is refused" do
      s = snap("a", [{1, 1.0}])
      assert {:error, {:invalid_level, 0.8}} = Compare.paired(s, s, level: 0.8)
    end

    test "one pair has a mean and no interval, with the reason" do
      {:ok, result} = Compare.paired(snap("a", [{1, 1.0}]), snap("b", [{1, 4.0}]))
      assert result.mean_difference == 3.0
      assert result.interval == nil
      assert result.interval_reason == :too_few_pairs
    end
  end

  describe "the paired difference" do
    test "mean and Student t interval on the differences" do
      base = snap("base", for(i <- 1..5, do: {i, {:ok, 10.0}}))
      alt = snap("alt", Enum.zip(1..5, [11.0, 12.0, 13.0, 14.0, 15.0]))

      {:ok, result} = Compare.paired(base, alt)
      assert result.pairs == 5
      assert result.mean_difference == 3.0

      # diffs 1..5: sd = sqrt(2.5), se = sqrt(0.5), t(0.975, 4) = 2.776
      half = 2.776 * :math.sqrt(0.5)
      assert %{level: 0.95, method: :student_t, low: low, high: high} = result.interval
      assert_in_delta low, 3.0 - half, 1.0e-9
      assert_in_delta high, 3.0 + half, 1.0e-9
      assert result.interval_reason == nil
    end

    test "a higher level gives a wider interval" do
      base = snap("a", for(i <- 1..6, do: {i, 0.0}))
      alt = snap("b", Enum.zip(1..6, [1.0, 3.0, 2.0, 5.0, 4.0, 1.0]))

      width = fn level ->
        {:ok, r} = Compare.paired(base, alt, level: level)
        r.interval.high - r.interval.low
      end

      assert width.(0.90) < width.(0.95)
      assert width.(0.95) < width.(0.99)
    end

    test "the order of the runs does not matter, and common keys are matched not positions" do
      base = snap("a", [{:x, 1.0}, {:y, 2.0}, {:z, 3.0}])
      alt = snap("b", [{:z, 4.0}, {:x, 2.0}, {:y, 3.0}])
      {:ok, result} = Compare.paired(base, alt)
      assert result.mean_difference == 1.0
      assert result.dropped == []
    end

    test "past 30 degrees of freedom the interval is no narrower than the normal one" do
      base = snap("a", for(i <- 1..50, do: {i, 0.0}))
      alt = snap("b", for(i <- 1..50, do: {i, rem(i, 2) * 1.0}))
      {:ok, r} = Compare.paired(base, alt)
      se = :math.sqrt(0.25 * 50 / 49 / 50)
      assert r.interval.high - r.mean_difference >= 1.96 * se
    end
  end

  describe "the SIMULATION label" do
    test "is on snapshots, results and their encodings, and is not an option" do
      base = snap("a", [{1, 1.0}, {2, 2.0}])
      alt = snap("b", [{1, 2.0}, {2, 4.0}, {3, 1.0}])
      {:ok, result} = Compare.paired(base, alt)

      assert Compare.label() == "SIMULATION"
      assert base.label == "SIMULATION"
      assert result.label == "SIMULATION"

      for encoded <- [Compare.encode(base), Compare.encode(result)] do
        assert encoded["label"] == "SIMULATION"
        assert encoded["operational"] == false
        assert {:ok, _} = Jason.encode(encoded)
      end
    end

    test "the encoding of a result with no interval still carries it" do
      {:ok, result} = Compare.paired(snap("a", [{1, 1.0}]), snap("b", [{1, 2.0}]))
      encoded = Compare.encode(result)
      assert encoded["label"] == "SIMULATION"
      assert encoded["interval"] == nil
      assert encoded["interval_reason"] == "too_few_pairs"
    end

    test "tuple keys and reasons encode as strings" do
      {:ok, base} = Compare.snapshot("a", [{{"v1", 0}, {:error, {:crashed, 1}}}])
      assert {:ok, _} = Jason.encode(Compare.encode(base))
    end
  end
end
