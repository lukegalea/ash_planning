# AshPlanning

A constraint-solving **proposal kernel** for [Ash](https://ash-hq.org). A solver backend
turns a problem into candidate assignments; each candidate is verified by the model's
own checker and by an independent Elixir validator; only a person commits one.

Git-only, version 0.1.0 (not published to Hex).

```elixir
{:ash_planning, github: "lukegalea/ash_planning"}
```

Optional: `{:solverl, "~> 1.1"}` enables `AshPlanning.Backend.Solverl` (MiniZinc). Without
it the module is simply not compiled.

## What is in the package

| Module | Role |
|---|---|
| `AshPlanning.Backend` | Behaviour: `capabilities/0`, `start/2`, `await/2`, `status/1`, `cancel/1`. |
| `AshPlanning.Backend.Solverl` | MiniZinc via Solverl (optional dep). Governed (`prlimit`), decimal-exact. |
| `AshPlanning.Backend.Fake` | Deterministic scripted backend for tests. |
| `AshPlanning.{Problem, Candidate, SolveResult, Error, Violation}` | IR structs/shapes. |
| `AshPlanning.Validator` | Behaviour: `validate(problem, assignments) :: :ok \| {:error, [violation]}`. |
| `AshPlanning.Validators.{Intervals, Capacity, Deadlines}` | Generic pure validators. |
| `AshPlanning.Fragment.{ModelVersion, Binding, Run, Candidate, CheckResult}` | Pure `Spark.Dsl.Fragment` resource fragments. |
| `AshPlanning.Snapshot` | Accessors, verification and the payload envelope codec over `AshOpenLineage.Snapshot`. |
| `AshPlanning.Model` | Behaviour: what a model supplies to the loop; `use AshPlanning.Model` adds the `model :key do ... end` declaration (`AshPlanning.Model.Dsl`). |
| `AshPlanning.Loop` | The loop every host runs: `prepare/3`, `solve/4`, `check/5`, over the fragments' own actions. |
| `AshPlanning.Fence` | The one fence: a pinned snapshot against its inputs as they are now (status, version number, content hash; missing and added inputs). |
| `AshPlanning.Changes.ApplyCandidate` | The apply: the fence, the model's writes, and the settlement of a refused apply (`mark_stale`, then `reject`). |

The fragments declare attributes, actions, validations and identities only. Policies,
tenancy, encryption of sealed payloads, relationships and the data layer are the host's:

```elixir
defmodule MyApp.Planning.ModelVersion do
  use Ash.Resource,
    domain: MyApp.Planning,
    data_layer: AshPostgres.DataLayer,
    fragments: [AshPlanning.Fragment.ModelVersion]

  # + your policies, tenancy, table, relationships
end
```

## Verification

```
mix format --check-formatted
MIX_ENV=dev mix compile --warnings-as-errors
SHELL=/bin/sh mix test     # erlexec (via solverl) needs $SHELL
mix planning.boundary
```

`mix planning.boundary` fails if the dependency tree or compiled modules reference
`phoenix*`, `ash_phoenix*`, `ash_enterprise*` or `oban*`, or if `test/`/`priv/` fixtures
match a non-synthetic marker from `priv/boundary_markers.txt`.

## A model and the loop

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

See `usage-rules.md`, `docs/DSL.md` and `docs/REVERSAL.md`.

## Licence

ash_planning is source-available under the [Individual Use Licence 1.0](LICENSE). It is not open source.

- Anyone may read the source.
- An individual, acting for themselves, may use and modify it for personal study, evaluation, education or research.
- Any use by or for an organisation, including government and public bodies, needs a written licence. Ask at luke@ideaforge.org.
- Software that depends on ash_planning (ash_enterprise does) is covered too.

Versions released before 2026-12-03 remain under the MIT licence they were released with.
