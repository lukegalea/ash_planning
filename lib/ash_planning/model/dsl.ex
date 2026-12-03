defmodule AshPlanning.Model.Dsl do
  @moduledoc """
  The `model :key do ... end` declaration of an `AshPlanning.Model`.

      defmodule MyApp.Planning.WeeklyRoster do
        use AshPlanning.Model, otp_app: :my_app

        model :weekly_roster do
          purpose :"planning.weekly_roster"
          model_file "priv/planning/weekly_roster.mzn"
          checker_file "priv/planning/weekly_roster.mzc.mzn"
          validator MyApp.Planning.RosterValidator
          validator_file "lib/my_app/planning/roster_validator.ex"
          decision "staffing.policy"
          capabilities [:integer_variables, :no_overlap, :time_windows]
          backend AshPlanning.Backend.Solverl
          backend_profile %{"solver" => "gecode", "time_limit_ms" => 60_000}
        end

        # the rest of the AshPlanning.Model callbacks
      end

  One declaration gives the model's `definition/0`. The model, checker and validator
  files are read and hashed **at compile time** and declared `@external_resource`, so
  a model version's hashes are those of the code that is running: editing any of the
  three recompiles the module and is a new version to publish and bind.

  `capabilities` is checked against the nine v1 keys
  (`AshPlanning.Backend.capability_keys/0`) and, when `backend` is declared, against
  that backend's `capabilities/0`, so a model the backend cannot solve fails to
  compile rather than at solve time. So does a file that cannot be read.

  The model itself is the reviewed `.mzn` document. There is no compiler from this
  declaration to MiniZinc; see `docs/DSL.md`.
  """

  defmodule Declaration do
    @moduledoc "The `model` entity's target."
    defstruct [
      :key,
      :purpose,
      :model_file,
      :checker_file,
      :validator,
      :validator_file,
      :decision,
      :backend,
      capabilities: [],
      backend_profile: %{},
      __spark_metadata__: nil
    ]

    @type t :: %__MODULE__{
            key: atom(),
            purpose: atom(),
            model_file: String.t(),
            checker_file: String.t(),
            validator: module(),
            validator_file: String.t(),
            decision: String.t() | nil,
            backend: module() | nil,
            capabilities: [atom()],
            backend_profile: map()
          }
  end

  @model %Spark.Dsl.Entity{
    name: :model,
    describe: "The planning model: its reviewed artifacts, validator, capabilities and limits.",
    target: Declaration,
    args: [:key],
    schema: [
      key: [
        type: :atom,
        required: true,
        doc: "The model's key, stable across versions (`ModelVersion.key`)."
      ],
      purpose: [
        type: :atom,
        required: true,
        doc:
          "The dotted purpose the model is bound and sealed under, e.g. `:\"planning.weekly_roster\"`."
      ],
      model_file: [
        type: :string,
        required: true,
        doc: "The reviewed MiniZinc model, relative to the application root."
      ],
      checker_file: [
        type: :string,
        required: true,
        doc: "Its solution checker, relative to the application root."
      ],
      validator: [
        type: :atom,
        required: true,
        doc: "The independent Elixir validator (`AshPlanning.Validator`)."
      ],
      validator_file: [
        type: :string,
        required: true,
        doc: "The validator's source file, relative to the application root; it is hashed."
      ],
      decision: [
        type: :string,
        doc: "The key of the parameter decision the binding pins, when the model has one."
      ],
      capabilities: [
        type: {:list, :atom},
        default: [],
        doc: "The hard requirements the model makes of a backend, from the nine v1 keys."
      ],
      backend: [
        type: :atom,
        doc: "The `AshPlanning.Backend` the capabilities are checked against at compile time."
      ],
      backend_profile: [
        type: {:map, :string, :any},
        default: %{},
        doc: "The solver and limits a solve runs under. Structural values only."
      ]
    ]
  }

  @section %Spark.Dsl.Section{
    name: :planning,
    top_level?: true,
    describe: "The model declaration.",
    entities: [@model]
  }

  use Spark.Dsl.Extension,
    sections: [@section],
    transformers: [AshPlanning.Model.Dsl.Transformer]
end

defmodule AshPlanning.Model.Dsl.Transformer do
  @moduledoc false
  # Checks the capabilities, hashes the three reviewed files at compile time, declares
  # them `@external_resource` and persists the declaration as `:planning_model`. Each
  # refusal is a compile error.

  use Spark.Dsl.Transformer

  alias AshPlanning.Backend
  alias AshPlanning.Model.Dsl.Declaration
  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  @impl true
  def transform(dsl) do
    module = Transformer.get_persisted(dsl, :module)

    case Transformer.get_entities(dsl, [:planning]) do
      [%Declaration{} = declaration] ->
        root = File.cwd!()

        with :ok <- capabilities(declaration, module),
             {:ok, model} <- hash(root, declaration.model_file, :model_file, module),
             {:ok, checker} <- hash(root, declaration.checker_file, :checker_file, module),
             {:ok, validator} <-
               hash(root, declaration.validator_file, :validator_file, module) do
          sources = [model.source, checker.source, validator.source]

          dsl =
            dsl
            |> Transformer.persist(:planning_model, %{
              declaration: declaration,
              model_sha256: model.sha256,
              checker_sha256: checker.sha256,
              validator_sha256: validator.sha256
            })
            |> Transformer.eval(
              [],
              quote do
                for path <- unquote(sources),
                    do: Module.put_attribute(__MODULE__, :external_resource, path)
              end
            )

          {:ok, dsl}
        end

      [] ->
        {:error,
         DslError.exception(module: module, path: [:model], message: "declare one `model :key`")}

      _many ->
        {:error,
         DslError.exception(
           module: module,
           path: [:model],
           message: "a planning model module declares exactly one `model :key`"
         )}
    end
  end

  defp hash(root, relative, option, module) do
    source = Path.expand(relative, root)

    case File.read(source) do
      {:ok, binary} ->
        {:ok,
         %{source: source, sha256: :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)}}

      {:error, reason} ->
        {:error,
         DslError.exception(
           module: module,
           path: [:model, option],
           message: "#{option} #{inspect(relative)} cannot be read: #{:file.format_error(reason)}"
         )}
    end
  end

  defp capabilities(declaration, module) do
    unknown = declaration.capabilities -- Backend.capability_keys()

    cond do
      unknown != [] ->
        error(module, "capabilities #{inspect(unknown)} are not v1 capability keys")

      is_nil(declaration.backend) ->
        :ok

      not backend?(declaration.backend) ->
        error(
          module,
          "backend #{inspect(declaration.backend)} is not an available AshPlanning.Backend"
        )

      true ->
        offered = declaration.backend.capabilities()
        missing = Enum.reject(declaration.capabilities, &(Map.get(offered, &1) == true))

        if missing == [],
          do: :ok,
          else:
            error(
              module,
              "backend #{inspect(declaration.backend)} lacks capabilities #{inspect(missing)}"
            )
    end
  end

  defp backend?(backend) do
    match?({:module, _}, Code.ensure_compiled(backend)) and
      function_exported?(backend, :capabilities, 0)
  end

  defp error(module, message),
    do:
      {:error,
       DslError.exception(module: module, path: [:model, :capabilities], message: message)}
end
