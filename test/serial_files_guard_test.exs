defmodule AshPlanning.SerialFilesGuardTest do
  # The checks are ScopedEnv.Guard.Case's (plain file reads, no database). Every list only
  # shrinks: make a file async, or move its write to ScopedEnv.Test, then delete its line.
  use ScopedEnv.Guard.Case,
    # Serial test files when the guard went in.
    serial_seed: ~w(
      test/ash_planning/apply_candidate_test.exs
      test/ash_planning/data_model_test.exs
      test/ash_planning/fragment_host_test.exs
      test/ash_planning/loop_test.exs
      test/ash_planning/preview_test.exs
    )
end
