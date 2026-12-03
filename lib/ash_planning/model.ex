defmodule AshPlanning.Model do
  @moduledoc """
  What a planning model is to the planning loop (`AshPlanning.Loop`).

  A host runs every model through one loop: prepare a snapshot, solve, check, apply.
  The loop owns what must be the same for every model: the pinned definitions, the
  snapshot envelope and its digest, the honest outcome axes, the two independent
  verdicts, the one fence and the settlement of a refused apply. Each model supplies
  what is its own, and this behaviour is the whole list:

    * `definition/0`: the declaration (key, purpose, the reviewed artifacts and their
      hashes, the validator, the parameter decision, capabilities and limits). Written
      by the `model :key do ... end` declaration (`AshPlanning.Model.Dsl`) when the
      module `use`s this one;
    * `scope/1`: what a plan is about, as the structural stats a run records;
    * `build/4`: read the model's inputs as of the cutoff and lower them: the
      snapshot's inputs, the reasons for any unresolved one, and the problem payload
      (`body`, whose `"data"` is the MiniZinc data and whose other keys are the
      model's own);
    * `decode/2`, `summarize/3`, `obligations/1`, `validate/2`: read a model answer
      back to domain-level assignments, summarise it for a reader, name what it
      leaves unresolved (ids and reason codes, never values), and check it
      independently of the model;
    * `current_inputs/2` and `apply_plan/3`: the inputs as they are now, for the
      fence, and the writes of `Candidate.apply`. Both get the apply's `context`
      (`%{actor: actor, tenant: tenant}`); the writes are made as that actor;
    * `edits/3` (optional): the same writes as a pure `AshPlanning.EditSet`, for
      `AshPlanning.Loop.preview/2`. It reads as the context's actor and writes nothing;
      where it can, `apply_plan/3` writes what it computed, so the two cannot drift.

  ## Declaring a model

      defmodule MyApp.Planning.WeeklyRoster do
        use AshPlanning.Model, otp_app: :my_app

        model :weekly_roster do
          purpose :"planning.weekly_roster"
          model_file "priv/planning/weekly_roster.mzn"
          checker_file "priv/planning/weekly_roster.mzc.mzn"
          validator MyApp.Planning.RosterValidator
          validator_file "lib/my_app/planning/roster_validator.ex"
          capabilities [:integer_variables, :no_overlap]
        end

        @impl true
        def build(run, opts, cutoff, definitions), do: ...
        # ...
      end

  A module may also implement the behaviour by hand (`@behaviour AshPlanning.Model`),
  `definition/0` included.
  """

  alias AshOpenLineage.Snapshot.{Definition, Input}

  @typedoc """
  The declaration `definition/0` returns. Paths are absolute, resolved in the running
  application; hashes are lowercase hex SHA-256.
  """
  @type definition :: %{
          key: String.t(),
          purpose: String.t(),
          purpose_atom: atom(),
          model_path: Path.t(),
          checker_path: Path.t(),
          model_sha256: String.t(),
          checker_sha256: String.t(),
          validator: module(),
          validator_sha256: String.t(),
          decision_key: String.t() | nil,
          capabilities: [atom()],
          backend_profile: map()
        }

  @typedoc "What `build/4` returns: the inputs, the reasons for any unresolved one, the payload body."
  @type built :: %{
          effective_at: DateTime.t(),
          inputs: [Input.t()],
          reasons: %{optional(String.t()) => String.t()},
          body: map() | nil,
          stats: map()
        }

  @typedoc "The context `current_inputs/2` and `apply_plan/3` run in."
  @type context :: %{actor: term(), tenant: term()}

  @callback definition() :: definition()
  @callback scope(keyword()) :: map()
  @callback build(struct(), keyword(), DateTime.t(), [Definition.t()]) ::
              {:ok, built()} | {:error, term()}
  @callback decode(payload :: map(), answer :: map()) :: {:ok, term()} | {:error, term()}
  @callback summarize(assignments :: term(), payload :: map(), candidate :: map()) :: term()
  @callback obligations(assignments :: term()) :: [map()]
  @callback validate(payload :: map(), assignments :: term()) ::
              :ok | {:error, [AshPlanning.Violation.t()]}
  @callback current_inputs(payload :: map(), context()) :: {:ok, [Input.t()]} | {:error, term()}
  @callback apply_plan(candidate :: struct(), payload :: map(), context()) ::
              {:ok, map()} | {:error, {:refused, term()}} | {:error, term()}
  @callback edits(candidate :: struct(), payload :: map(), context()) ::
              {:ok, [map()]} | {:error, term()}

  @optional_callbacks edits: 3

  use Spark.Dsl,
    default_extensions: [extensions: [AshPlanning.Model.Dsl]],
    opt_schema: [
      otp_app: [
        type: :atom,
        required: true,
        doc: "The application whose directory the model's files are resolved in at runtime."
      ]
    ]

  @impl Spark.Dsl
  def handle_opts(_opts) do
    quote do
      @behaviour AshPlanning.Model
    end
  end

  @impl Spark.Dsl
  def handle_before_compile(_opts) do
    quote do
      @impl AshPlanning.Model
      def definition, do: AshPlanning.Model.declared_definition(__MODULE__)
    end
  end

  @doc false
  @spec declared_definition(module()) :: definition()
  def declared_definition(module) do
    %{declaration: declaration} =
      persisted = Spark.Dsl.Extension.get_persisted(module, :planning_model)

    otp_app = Spark.Dsl.Extension.get_persisted(module, :otp_app)
    key = Atom.to_string(declaration.key)

    %{
      key: key,
      purpose: Atom.to_string(declaration.purpose),
      purpose_atom: declaration.purpose,
      model_path: Application.app_dir(otp_app, declaration.model_file),
      checker_path: Application.app_dir(otp_app, declaration.checker_file),
      model_sha256: persisted.model_sha256,
      checker_sha256: persisted.checker_sha256,
      validator: declaration.validator,
      validator_sha256: persisted.validator_sha256,
      decision_key: declaration.decision,
      capabilities: declaration.capabilities,
      backend_profile: declaration.backend_profile
    }
  end

  @doc ~S[The model in `models` declared under `key` (`"weekly_roster"`).]
  @spec for_key([module()], String.t()) :: {:ok, module()} | :error
  def for_key(models, key) when is_list(models) do
    case Enum.find(models, &(&1.definition().key == key)) do
      nil -> :error
      model -> {:ok, model}
    end
  end
end
