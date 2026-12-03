defmodule AshPlanning.ModelTest do
  use ExUnit.Case, async: true

  alias AshPlanning.Test.Loop.SlotModel

  defp sha256(relative),
    do: :crypto.hash(:sha256, File.read!(relative)) |> Base.encode16(case: :lower)

  test "the declaration is the model's definition, its files hashed at compile time" do
    definition = SlotModel.definition()

    assert definition.key == "slots"
    assert definition.purpose == "planning.personal_week"
    assert definition.purpose_atom == :"planning.personal_week"
    assert definition.model_sha256 == sha256("priv/test/slots.mzn")
    assert definition.checker_sha256 == sha256("priv/test/slots.mzc.mzn")
    assert definition.validator == AshPlanning.Test.Loop.SlotValidator
    assert definition.validator_sha256 == sha256("test/support/loop/slot_validator.ex")
    assert definition.capabilities == [:integer_variables]
    assert definition.decision_key == nil
    assert definition.backend_profile == %{"solver" => "gecode", "time_limit_ms" => 1_000}
    assert definition.model_path == Application.app_dir(:ash_planning, "priv/test/slots.mzn")
    assert File.exists?(definition.model_path)
    assert File.exists?(definition.checker_path)
  end

  test "a declared model implements the behaviour" do
    behaviours = SlotModel.module_info(:attributes) |> Keyword.get_values(:behaviour)
    assert [AshPlanning.Model] in behaviours
  end

  test "for_key finds a model by its key, and only a declared one" do
    assert {:ok, SlotModel} = AshPlanning.Model.for_key([SlotModel], "slots")
    assert :error = AshPlanning.Model.for_key([SlotModel], "nothing")
  end

  describe "refused at compile time" do
    defp compile(name, body) do
      Code.compile_string("""
      defmodule AshPlanning.ModelTest.#{name} do
        use AshPlanning.Model, otp_app: :ash_planning

        model :broken do
          purpose :"planning.broken"
          model_file "priv/test/slots.mzn"
          checker_file "priv/test/slots.mzc.mzn"
          validator AshPlanning.Test.Loop.SlotValidator
          validator_file "test/support/loop/slot_validator.ex"
          #{body}
        end
      end
      """)
    end

    test "a capability outside the v1 keys" do
      assert_raise Spark.Error.DslError, ~r/not v1 capability keys/, fn ->
        compile("UnknownCapability", "capabilities [:teleport]")
      end
    end

    test "a capability the declared backend lacks" do
      assert_raise Spark.Error.DslError, ~r/lacks capabilities \[:routing\]/, fn ->
        compile(
          "MissingCapability",
          "capabilities [:integer_variables, :routing]\nbackend AshPlanning.ModelTest.NoRouting"
        )
      end
    end

    test "a backend that is not one" do
      assert_raise Spark.Error.DslError, ~r/not an available AshPlanning.Backend/, fn ->
        compile("NotABackend", "backend AshPlanning.ModelTest.Nowhere")
      end
    end

    test "a model file that cannot be read" do
      assert_raise Spark.Error.DslError, ~r/model_file .* cannot be read/, fn ->
        Code.compile_string("""
        defmodule AshPlanning.ModelTest.MissingFile do
          use AshPlanning.Model, otp_app: :ash_planning

          model :broken do
            purpose :"planning.broken"
            model_file "priv/test/absent.mzn"
            checker_file "priv/test/slots.mzc.mzn"
            validator AshPlanning.Test.Loop.SlotValidator
            validator_file "test/support/loop/slot_validator.ex"
          end
        end
        """)
      end
    end
  end
end

defmodule AshPlanning.ModelTest.NoRouting do
  @moduledoc false
  def capabilities, do: %{integer_variables: true, routing: false}
end
