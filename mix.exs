defmodule AshPlanning.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/lukegalea/ash_planning"

  def project do
    [
      app: :ash_planning,
      version: @version,
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description:
        "Constraint solving for Ash that only proposes: a solver suggests assignments, two " <>
          "checkers verify them, and a person commits one.",
      package: [
        licenses: ["LicenseRef-Individual-Use-1.0"],
        links: %{"GitHub" => @source_url},
        files: ~w(lib priv/boundary_markers.txt docs usage-rules.md README.md LICENSE mix.exs)
      ],
      source_url: @source_url
    ]
  end

  def application, do: [extra_applications: [:logger]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      # Test-only: the static checks behind test/serial_files_guard_test.exs.
      {:scoped_env, github: "lukegalea/scoped_env", tag: "v0.2.0", only: :test, runtime: false},
      {:ash, "~> 3.39"},
      {:ash_open_lineage, github: "lukegalea/ash_open_lineage"},
      {:solverl, "~> 1.1", optional: true},
      {:jason, "~> 1.4"},
      {:decimal, "~> 2.1 or ~> 3.0"},
      {:sourceror, "~> 1.7", only: [:dev, :test], runtime: false}
    ]
  end
end
