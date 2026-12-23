# What is in the package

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
