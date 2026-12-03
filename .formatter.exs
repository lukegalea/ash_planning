# The `model :key do ... end` declaration (AshPlanning.Model.Dsl), without parens.
locals_without_parens = [
  model: 1,
  model: 2,
  purpose: 1,
  model_file: 1,
  checker_file: 1,
  validator: 1,
  validator_file: 1,
  decision: 1,
  capabilities: 1,
  backend: 1,
  backend_profile: 1
]

[
  import_deps: [:ash, :spark],
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
