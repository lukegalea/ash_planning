defmodule AshPlanning.Compare.Critical do
  @moduledoc false
  # Two-sided Student t critical values. Past 30 degrees of freedom the value of the next
  # lower tabulated row is used, which errs wide.

  @rows %{
    0.90 =>
      {[
         6.314,
         2.920,
         2.353,
         2.132,
         2.015,
         1.943,
         1.895,
         1.860,
         1.833,
         1.812,
         1.796,
         1.782,
         1.771,
         1.761,
         1.753,
         1.746,
         1.740,
         1.734,
         1.729,
         1.725,
         1.721,
         1.717,
         1.714,
         1.711,
         1.708,
         1.706,
         1.703,
         1.701,
         1.699,
         1.697
       ], [{40, 1.684}, {60, 1.671}, {120, 1.658}]},
    0.95 =>
      {[
         12.706,
         4.303,
         3.182,
         2.776,
         2.571,
         2.447,
         2.365,
         2.306,
         2.262,
         2.228,
         2.201,
         2.179,
         2.160,
         2.145,
         2.131,
         2.120,
         2.110,
         2.101,
         2.093,
         2.086,
         2.080,
         2.074,
         2.069,
         2.064,
         2.060,
         2.056,
         2.052,
         2.048,
         2.045,
         2.042
       ], [{40, 2.021}, {60, 2.000}, {120, 1.980}]},
    0.99 =>
      {[
         63.657,
         9.925,
         5.841,
         4.604,
         4.032,
         3.707,
         3.499,
         3.355,
         3.250,
         3.169,
         3.106,
         3.055,
         3.012,
         2.977,
         2.947,
         2.921,
         2.898,
         2.878,
         2.861,
         2.845,
         2.831,
         2.819,
         2.807,
         2.797,
         2.787,
         2.779,
         2.771,
         2.763,
         2.756,
         2.750
       ], [{40, 2.704}, {60, 2.660}, {120, 2.617}]}
  }

  @spec t(float(), pos_integer()) :: float()
  def t(level, df) when df <= 30 do
    {low, _} = Map.fetch!(@rows, level)
    Enum.at(low, df - 1)
  end

  def t(level, df) do
    {low, high} = Map.fetch!(@rows, level)

    case high |> Enum.filter(fn {d, _} -> d <= df end) |> List.last() do
      nil -> List.last(low)
      {_, value} -> value
    end
  end
end
