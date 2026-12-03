# AshPlanning usage rules

- Planning **proposes**; people commit. Never apply a candidate from machinery. Apply,
  approve and reject are host actions behind human-only policies — the package ships none.
- Fragments are pure shape. Add policies, multitenancy, ownership, audit, relationships,
  the data layer and sealing of `problem_payload`/`result_payload`/`assignments`/
  `violation_details` in the **host** resource. Fragments never reference host modules.
- Hosts must set `config :ash, default_string_length_count: ...` (fragments use string
  length constraints). Data layers without native identity checks (ETS) need
  `pre_check_with` — a host concern.
- Honest outcomes: `:infeasible` only when UNSAT is proven; a timeout with an incumbent is
  `:feasible` + `complete?: false`; without one, `:unknown`. `optimality: :proven` only with
  a solver certificate — a checker is never one.
- Numbers are `Decimal`, never `Float`. Violations carry structural values only.
- Validators (`AshPlanning.Validator`) must be written independently of the model; do not
  share lowering code between model and validator. Intervals are half-open `[start, end)`.
- Look a binding up by `AshPlanning.Fragment.Binding.selector(model_key, purpose)`: it is
  the exact string `:bind` stores. Never spell the selector JSON in host code.
- Snapshots carry references and hashes only. Verify with `AshPlanning.Snapshot.verify/1`;
  the cross-host golden digest is asserted in this package's tests.
- Solverl is optional. Guard calls with `Code.ensure_loaded?(AshPlanning.Backend.Solverl)`.
  The Solverl backend refuses to run without `prlimit` (`:resource_governor_unavailable`)
  and never kills by process name.
- Fixtures in `test/` and `priv/` are synthetic. `mix planning.boundary` enforces it.
- A model is `use AshPlanning.Model, otp_app: ...` plus `model :key do ... end` and the
  behaviour's callbacks. Run every model through `AshPlanning.Loop` (`prepare/3`,
  `solve/4`, `check/5`) as the host's machinery actor; do not copy the loop into a host.
- `build/4`'s `body` is the problem payload: `"data"` is the MiniZinc data, every other
  key is the model's own. `validate/2` receives the whole payload.
- Apply through `AshPlanning.Changes.ApplyCandidate` on the host's `Candidate.apply`. Its
  fence is `AshPlanning.Fence`: `current_inputs/2` must return the inputs as they are now,
  built the same way `build/4` built them, and a host whose writes must not race a
  concurrent edit reads its sources `FOR SHARE` there. `apply_plan/3` returns
  `{:error, {:refused, error}}` for a write-time refusal, so the apply is settled
  (`mark_stale`, then `reject`).
- A host that seals `problem_payload`, `result_payload` or `assignments` passes `:unseal`
  to the loop and the change. The package never decrypts anything itself.

