defmodule AshPlanning.Compare do
  @moduledoc """
  Paired comparison of two scenarios run on common random numbers.

  A scenario snapshot holds one number per run, keyed by the run's identity (for
  example `{subject, replication_id}`). `paired/3` matches the two snapshots by key,
  takes the difference per pair and reports the mean difference with a confidence
  interval. Runs that cannot be paired are listed, never silently left out: a key
  present on one side only, a run that errored, and a value that is not a finite number.

  Everything here is a simulation. Every snapshot, result and encoding carries the label
  `#{inspect("SIMULATION")}` and `"operational" => false`, and the label is not an option:
  a scenario number is not an operational number and must not reach an operational report.

  The pairing is only as good as the runs: the caller must draw both scenarios from the
  same random numbers per key (see `AshDiscreteBusinessEvents.Simulation.Outcome`). This
  module pairs by key; it cannot tell whether the draws matched.

  The interval is a Student t interval on the paired differences, at level 0.90, 0.95
  (default) or 0.99. With fewer than two pairs there is no interval and the result says
  why (`interval: nil`, `interval_reason: :too_few_pairs`). Past 30 pairs the critical
  value is taken from the next lower tabulated degrees of freedom, which keeps the
  interval slightly wide rather than narrow.

  ## Example

      {:ok, base} = Compare.snapshot("base", [{{"v1", 0}, {:ok, 12.0}}, {{"v1", 1}, {:ok, 9.0}}])
      {:ok, alt} = Compare.snapshot("reminders", [{{"v1", 0}, {:ok, 10.0}}, {{"v1", 1}, {:ok, 9.5}}])
      {:ok, result} = Compare.paired(base, alt)
      result.mean_difference
  """

  alias AshPlanning.Compare.{Result, Snapshot}

  @label "SIMULATION"
  @levels [0.90, 0.95, 0.99]

  @doc "The label every output carries."
  @spec label() :: String.t()
  def label, do: @label

  @doc """
  A scenario snapshot named `scenario` from `runs`, a list or map of
  `key => {:ok, number} | {:error, reason}`. A bare number counts as `{:ok, number}`.

  A key may appear once: a repeated key is an error, because a paired difference over
  two draws of one key is not a pair.
  """
  @spec snapshot(String.t(), [{term(), term()}] | map()) ::
          {:ok, Snapshot.t()} | {:error, {:invalid_scenario, term()} | {:duplicate_key, term()}}
  def snapshot(scenario, runs) when is_binary(scenario) and scenario != "" do
    runs = Enum.to_list(runs)

    with :ok <- unique_keys(runs) do
      {values, errored} =
        Enum.reduce(runs, {%{}, %{}}, fn {key, run}, {values, errored} ->
          case run do
            {:ok, value} when is_number(value) -> {Map.put(values, key, value), errored}
            value when is_number(value) -> {Map.put(values, key, value), errored}
            {:error, reason} -> {values, Map.put(errored, key, reason)}
            _other -> {values, Map.put(errored, key, :not_a_number)}
          end
        end)

      {:ok, %Snapshot{scenario: scenario, values: values, errored: errored}}
    end
  end

  def snapshot(scenario, _runs), do: {:error, {:invalid_scenario, scenario}}

  @doc """
  The paired difference `alt - base` over the keys both snapshots hold as numbers.

  Options: `:level` (0.90, 0.95 or 0.99; default 0.95). Returns
  `{:error, :no_pairs}` when no key pairs up, so an empty comparison is never presented
  as a result.
  """
  @spec paired(Snapshot.t(), Snapshot.t(), keyword()) ::
          {:ok, Result.t()} | {:error, :no_pairs | {:invalid_level, term()}}
  def paired(%Snapshot{} = base, %Snapshot{} = alt, opts \\ []) do
    level = Keyword.get(opts, :level, 0.95)

    with :ok <- check_level(level) do
      keys =
        base.values |> Map.keys() |> Enum.filter(&Map.has_key?(alt.values, &1)) |> Enum.sort()

      case keys do
        [] ->
          {:error, :no_pairs}

        _ ->
          diffs = Enum.map(keys, &(alt.values[&1] - base.values[&1]))
          {:ok, build(base, alt, keys, diffs, level)}
      end
    end
  end

  @doc "A result or snapshot as JSON-shaped data: string keys, the label and `operational: false`."
  @spec encode(Result.t() | Snapshot.t()) :: map()
  def encode(%Snapshot{} = snapshot) do
    %{
      "label" => @label,
      "operational" => false,
      "scenario" => snapshot.scenario,
      "runs" => snapshot.values |> Enum.sort() |> Enum.map(fn {k, v} -> [key(k), v] end),
      "errored" => snapshot.errored |> Enum.sort() |> Enum.map(fn {k, r} -> [key(k), key(r)] end)
    }
  end

  def encode(%Result{} = result) do
    %{
      "label" => @label,
      "operational" => false,
      "base" => result.base,
      "alt" => result.alt,
      "pairs" => result.pairs,
      "mean_difference" => result.mean_difference,
      "interval" => result.interval && encode_interval(result.interval),
      "interval_reason" => result.interval_reason && Atom.to_string(result.interval_reason),
      "dropped" => Enum.map(result.dropped, &[key(&1.key), key(&1.reason)])
    }
  end

  defp encode_interval(%{level: level, low: low, high: high, method: method}),
    do: %{"level" => level, "low" => low, "high" => high, "method" => Atom.to_string(method)}

  defp key(term) when is_binary(term) or is_number(term) or is_boolean(term) or is_nil(term),
    do: term

  defp key(term), do: inspect(term)

  defp unique_keys(runs) do
    runs
    |> Enum.map(&elem(&1, 0))
    |> Enum.frequencies()
    |> Enum.find(fn {_key, count} -> count > 1 end)
    |> case do
      nil -> :ok
      {key, _} -> {:error, {:duplicate_key, key}}
    end
  end

  defp check_level(level) when level in @levels, do: :ok
  defp check_level(level), do: {:error, {:invalid_level, level}}

  defp build(base, alt, keys, diffs, level) do
    n = length(diffs)
    mean = Enum.sum(diffs) / n
    {interval, reason} = interval(diffs, n, mean, level)

    %Result{
      base: base.scenario,
      alt: alt.scenario,
      pairs: n,
      mean_difference: mean,
      interval: interval,
      interval_reason: reason,
      dropped: dropped(base, alt, keys)
    }
  end

  defp interval(_diffs, n, _mean, _level) when n < 2, do: {nil, :too_few_pairs}

  defp interval(diffs, n, mean, level) do
    variance = Enum.reduce(diffs, 0.0, fn d, acc -> acc + (d - mean) * (d - mean) end) / (n - 1)
    half = AshPlanning.Compare.Critical.t(level, n - 1) * :math.sqrt(variance / n)
    {%{level: level, low: mean - half, high: mean + half, method: :student_t}, nil}
  end

  defp dropped(base, alt, paired_keys) do
    paired = MapSet.new(paired_keys)

    for {side, snap} <- [base: base, alt: alt],
        {key, reason} <- missing(snap, side, base, alt),
        not MapSet.member?(paired, key) do
      %{key: key, side: side, reason: reason}
    end
    |> Enum.sort_by(&{&1.key, &1.side})
  end

  # Every key the pairing did not use, with why: the run errored here, or the other side has no number for it.
  defp missing(snap, side, base, alt) do
    other = if side == :base, do: alt, else: base
    own = Map.keys(snap.values) ++ Map.keys(snap.errored)

    for key <- Enum.uniq(own) do
      cond do
        Map.has_key?(snap.errored, key) -> {key, {:errored, snap.errored[key]}}
        Map.has_key?(other.errored, key) -> {key, {:other_side_errored, other.errored[key]}}
        true -> {key, :missing_on_other_side}
      end
    end
  end
end
