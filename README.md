# AshPlanning

<!-- package-card:overview:start -->

Constraint solving for Ash that only proposes: a solver suggests assignments, two checkers verify them, and a person commits one.

- **Status:** early. Version 0.1.0, git only. Source-available, not open source.
- **On the [spectrum](https://github.com/lukegalea/ash_enterprise/blob/main/docs/manifesto/08-models-observe-declarations-decide.md#the-spectrum):** a rule, a decision table or a constraint. Declared constraints and independent validators decide whether a plan is correct. A solver only proposes, and a person commits.
- **Where it fits:** [the domain map](https://github.com/lukegalea/ash_enterprise/blob/main/docs/DOMAIN-MAP.md).

<!-- package-card:overview:end -->

## The idea in thirty seconds

A solver backend turns a problem into candidate assignments. Each candidate is checked twice: by the model's own
MiniZinc checker and by an independent Elixir validator. Your own records do not change until an approved candidate
is applied, and your policies keep approving and applying for people.

```elixir
defmodule MyApp.Planning.WeeklyRoster do
  use AshPlanning.Model, otp_app: :my_app

  model :weekly_roster do
    purpose :"planning.weekly_roster"
    model_file "priv/planning/weekly_roster.mzn"
    checker_file "priv/planning/weekly_roster.mzc.mzn"
    validator MyApp.Planning.RosterValidator
    validator_file "lib/my_app/planning/roster_validator.ex"
    capabilities [:integer_variables, :no_overlap]
    backend AshPlanning.Backend.Solverl
  end

  # scope/1, build/4, decode/2, summarize/3, obligations/1, validate/2,
  # current_inputs/2, apply_plan/3, and optionally edits/3 for a preview
end
```

The three files are hashed at compile time; a capability the declared backend lacks is a
compile error. The host then runs `AshPlanning.Loop.prepare/3` and `solve/4` as its
machinery actor, and mounts the apply on its Candidate:

```elixir
changes do
  change {AshPlanning.Changes.ApplyCandidate,
          models: [MyApp.Planning.WeeklyRoster],
          machinery_actor: {MyApp.Planning.Machinery, :actor, []}},
         on: [:update],
         where: action_is(:apply)
end
```

`AshPlanning.Loop.preview/2` returns what an apply would write now as an
`AshPlanning.EditSet` (resource, record id, action, and each attribute's old and new
value), without writing anything.

`AshPlanning.Compare` compares two scenarios run on common random numbers. A snapshot
holds one number per run key; `Compare.paired/3` matches the keys, reports the mean
difference with a Student t interval, and lists every run it dropped (errored, or present
on one side only). Every snapshot, result and encoding carries the label `SIMULATION` and
`"operational" => false`.

## Installation

Not on Hex, and there is no tagged release. As a git dependency:

```elixir
{:ash_planning, github: "lukegalea/ash_planning"},
# optional: the MiniZinc backend
{:solverl, "~> 1.1"}
```

It needs Elixir 1.20 or later; CI runs Elixir 1.20.4 on OTP 27.3.4. It also brings in
[`ash_open_lineage`](https://github.com/lukegalea/ash_open_lineage), which provides the snapshot envelope each run
is pinned to. An application that pins another `ash_open_lineage` commit needs `override: true` on its own entry.

Without `solverl`, `AshPlanning.Backend.Solverl` is not compiled. With it you also need MiniZinc and `prlimit` on the
machine, and `SHELL` set when you run it from a test. Set `config :ash, default_string_length_count: ...`, which the
fragments' string constraints require.

The fragments declare attributes, actions, validations and identities only. Policies, tenancy, encryption of sealed
payloads, relationships and the data layer are yours:

```elixir
defmodule MyApp.Planning.ModelVersion do
  use Ash.Resource,
    domain: MyApp.Planning,
    data_layer: AshPostgres.DataLayer,
    fragments: [AshPlanning.Fragment.ModelVersion]

  # + your policies, tenancy, table, relationships
end
```

## Works with

<!-- package-card:works-with:start -->

| With | You get | How it arrives | Where they join |
|---|---|---|---|
| `ash_open_lineage` | Each run is pinned to a snapshot of the definitions and inputs it was solved from. | required dependency | [code](lib/ash_planning/snapshot.ex) |
| `solverl` | A backend that solves your MiniZinc model under time and memory limits. | optional dependency | [code](lib/ash_planning/backend/solverl.ex) |
| `ash_paper` | A record over time of which schema, layout and theme each document kind used. | joined by the host, or by the other package | [code](lib/ash_planning/fragment/binding.ex) |
| `ash_discrete_business_events` | Compare two simulated scenarios run on the same random numbers. | joined by the host, or by the other package | [code](lib/ash_planning/compare.ex) |

<!-- package-card:works-with:end -->

## What it adds

<!-- package-card:surfaces:start -->

| Surface | Kind |
|---|---|
| [`use AshPlanning.Model`](lib/ash_planning/model/dsl.ex) | DSL: the model file, checker, validator and capabilities |
| [`AshPlanning.Fragment.*`](lib/ash_planning/fragment/candidate.ex) | five resource fragments: model version, binding, run, candidate, check result |
| [`AshPlanning.Backend`, `AshPlanning.Validator`](lib/ash_planning/backend.ex) | behaviours: the solver, and the independent check |
| [`AshPlanning.Loop`](lib/ash_planning/loop.ex) | functions: prepare, solve, check and preview |
| [`AshPlanning.Changes.ApplyCandidate`](lib/ash_planning/changes/apply_candidate.ex) | change: applies an approved candidate only if its inputs have not moved |
| [`AshPlanning.Compare`](lib/ash_planning/compare.ex) | paired comparison of two scenarios, labelled as simulation |
| [`mix planning.boundary`](lib/mix/tasks/planning.boundary.ex) | checks the package's dependency boundary |

<!-- package-card:surfaces:end -->

## See it working

<!-- package-card:journeys:start -->

A worked example that CI runs: [`test/ash_planning/loop_test.exs`](test/ash_planning/loop_test.exs).

<!-- package-card:journeys:end -->

## What it does not do

<!-- package-card:limits:start -->

- The licence does not allow organisations or production use without a written licence.
- It ships no policies. Keeping approve and apply for people is yours, as are tenancy, sealing, relationships and the data layer.
- It runs no jobs and has no screens. Your application calls the loop.
- Of the agreed capability combinators, only the declaration and its capability check are built. Models are raw MiniZinc with hand-written validators.
- The MiniZinc backend needs MiniZinc and `prlimit`, and refuses to run without `prlimit`.
- Scenario comparisons are simulation only, and every result says so.

<!-- package-card:limits:end -->

## Guides

- [What is in the package](docs/MODULES.md): every public module and its role.
- [Usage rules](usage-rules.md): the rules to follow when you wire it into a host.
- [The DSL shape](docs/DSL.md): what `model :key do ... end` builds today and what is only agreed.
- [Reversing it](docs/REVERSAL.md): how to take the package out again.

## Development

```
mix format --check-formatted
MIX_ENV=dev mix compile --warnings-as-errors
SHELL=/bin/sh mix test     # erlexec (via solverl) needs $SHELL
mix planning.boundary
```

`mix planning.boundary` fails if the dependency tree or compiled modules reference `phoenix*`, `ash_phoenix*`,
`ash_enterprise*` or `oban*`, or if `test/` or `priv/` fixtures match a marker from `priv/boundary_markers.txt`.

## Licence

ash_planning is source-available under the [Individual Use Licence 1.0](LICENSE). It is not open source.

- Anyone may read the source.
- An individual, acting for themselves, may use and modify it for personal study, evaluation, education or research.
- Any use by or for an organisation, including government and public bodies, needs a written licence. Ask at luke@ideaforge.org.
- It does not allow production use, or running it on data about real people other than yourself.
- Software that depends on ash_planning (ash_enterprise does) is covered too.

Versions released before 2026-12-03 remain under the MIT licence they were released with.
