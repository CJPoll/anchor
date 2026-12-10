defmodule Anchor.Domain.RuleCoverageTest do
  # DND-1290: which rules checked nothing in a run, decided from facts the run
  # already has. Pure Domain; the Manager wiring is tested in
  # `Anchor.Managers.LintTest`.
  #
  # Sabotage record: ../../sabotage_records/rule_coverage-20260929-dnd_1290_empty_relation_list.md
  use ExUnit.Case, async: true

  alias Anchor.Domain.RuleCoverage

  @lib_a %{filename: "lib/a.ex", module_names: ["Elixir.App.A"], uses: []}
  @lib_b %{filename: "lib/b.ex", module_names: ["Elixir.App.B"], uses: [App.Base]}
  @unparsed %{filename: "lib/broken.ex", module_names: [], uses: [], parsed?: false}

  defp paths_rule(globs, extra \\ %{}),
    do: Map.merge(%{type: :must_use_module, paths: globs, recursive: false}, extra)

  describe "below_floor/2" do
    test "a rule selecting no file is below the default floor, with its count" do
      rule = paths_rule(["test/*.ex"])

      assert RuleCoverage.below_floor([rule], [@lib_a, @lib_b]) == [{rule, 0}]
    end

    test "a rule selecting at least its floor is not reported" do
      assert RuleCoverage.below_floor([paths_rule(["lib/*.ex"])], [@lib_a, @lib_b]) == []
    end

    test "min_files raises the floor" do
      rule = paths_rule(["lib/*.ex"], %{min_files: 3})

      assert RuleCoverage.below_floor([rule], [@lib_a, @lib_b]) == [{rule, 2}]
    end

    test "no files at all leaves every rule below its floor" do
      rule = paths_rule(["lib/*.ex"])

      assert RuleCoverage.below_floor([rule], []) == [{rule, 0}]
    end

    test "an unparseable file counts toward a paths rule only when its path matches" do
      assert RuleCoverage.below_floor([paths_rule(["lib/*.ex"])], [@unparsed]) == []

      rule = paths_rule(["test/*.ex"])
      assert RuleCoverage.below_floor([rule], [@unparsed]) == [{rule, 0}]
    end

    test "an unparseable file may be what a module-selector rule selects" do
      pattern_rule = %{type: :must_use_module, pattern: "App.Nope"}
      uses_rule = %{type: :must_use_module, uses_module: "App.Nope"}

      assert RuleCoverage.below_floor([pattern_rule, uses_rule], [@unparsed]) == []
    end

    # One selector per rule counts every file of the run (its globs compiled
    # once). Each rule's floor is set far above any count here, so every rule
    # is reported and the table pins each rule's count; then the floors that
    # decide which rules are reported: at zero, at the floor, just below it.
    test "several rules over several files: each rule's selected-file count" do
      files = [
        @lib_a,
        @lib_b,
        @unparsed,
        %{filename: "lib/web/c.ex", module_names: ["Elixir.App.Web.C"], uses: []},
        %{filename: "test/c_test.exs", module_names: ["Elixir.App.CTest"], uses: [App.Base]}
      ]

      high = %{min_files: 100}

      rows = [
        {paths_rule(["lib/*.ex"], high), 3},
        {paths_rule(["lib/**/*.ex"], Map.put(high, :recursive, true)), 4},
        {paths_rule(["lib/**/*.ex"], high), 1},
        {paths_rule(["lib/*.ex", "test/*.exs"], high), 4},
        {paths_rule(["lib/(old/*.ex"], high), 0},
        {paths_rule(["nothing/**"], Map.put(high, :recursive, true)), 0},
        {Map.merge(%{type: :must_use_module, pattern: "App.Web.*"}, high), 2},
        {Map.merge(%{type: :must_use_module, uses_module: "App.Base"}, high), 3}
      ]

      rules = Enum.map(rows, &elem(&1, 0))

      assert RuleCoverage.below_floor(rules, files) == rows
    end

    test "a rule at its floor is not reported; one just below it and one at zero are" do
      files = [@lib_a, @lib_b]
      at_floor = paths_rule(["lib/*.ex"], %{min_files: 2})
      just_below = paths_rule(["lib/*.ex"], %{min_files: 3})
      zero = paths_rule(["test/*.ex"], %{min_files: 1})

      assert RuleCoverage.below_floor([at_floor, just_below, zero], files) ==
               [{just_below, 2}, {zero, 0}]
    end

    test "a module-selector rule is counted by the parsed files it matches" do
      rule = %{type: :must_use_module, uses_module: "App.Base", min_files: 2}

      assert RuleCoverage.below_floor([rule], [@lib_a, @lib_b]) == [{rule, 1}]
    end
  end

  # DND-1269: an allowed caller no selected file defines is dead config that a
  # later module of that name would silently revive, so it is reported.
  # Sabotage record: ../../sabotage_records/rule_coverage-20260929-dnd_1269_allowed_callers.md
  describe "missing_allowed_callers/2" do
    @adapter %{
      filename: "lib/adapter.ex",
      module_names: ["Elixir.App.Adapter"],
      uses: [],
      defined_modules: [App.Adapter, String.Chars.App.Adapter]
    }
    @other %{
      filename: "lib/other.ex",
      module_names: ["Elixir.App.Other"],
      uses: [],
      defined_modules: [App.Other]
    }
    @test_file %{
      filename: "test/gone.ex",
      module_names: ["Elixir.App.Gone"],
      uses: [],
      defined_modules: [App.Gone]
    }

    defp dep_rule(allowed, globs \\ ["lib/*.ex"]) do
      %{type: :no_direct_dependency, paths: globs, recursive: false, allowed_callers: allowed}
    end

    test "a caller a selected file defines is not reported" do
      rule = dep_rule([App.Adapter])
      assert RuleCoverage.missing_allowed_callers([rule], [@adapter, @other]) == []
    end

    test "a caller no file defines is reported, with every missing entry in order" do
      rule = dep_rule([App.Renamed, App.Adapter, App.AlsoGone])

      assert RuleCoverage.missing_allowed_callers([rule], [@adapter, @other]) ==
               [{rule, [App.Renamed, App.AlsoGone]}]
    end

    test "a caller defined only in a file the rule does not select is reported" do
      rule = dep_rule([App.Gone])

      assert RuleCoverage.missing_allowed_callers([rule], [@adapter, @test_file]) ==
               [{rule, [App.Gone]}]
    end

    test "a defimpl module counts as defined" do
      rule = dep_rule([String.Chars.App.Adapter])
      assert RuleCoverage.missing_allowed_callers([rule], [@adapter]) == []
    end

    test "a rule with no allowed callers is never reported" do
      assert RuleCoverage.missing_allowed_callers([dep_rule([]), %{type: :x}], [@adapter]) == []
    end

    test "a rule that selects no file is left to the floor report" do
      assert RuleCoverage.missing_allowed_callers([dep_rule([App.Gone], ["x/*.ex"])], [@adapter]) ==
               []
    end

    test "a rule that may select an unparsed file is not reported (the parse failure is)" do
      rule = dep_rule([App.Gone])
      assert RuleCoverage.missing_allowed_callers([rule], [@adapter, @unparsed]) == []
    end
  end

  describe "min_files/1" do
    test "is the rule's min_files, or the default of 1" do
      assert RuleCoverage.min_files(%{min_files: 4}) == 4
      assert RuleCoverage.min_files(%{min_files: nil}) == 1
      assert RuleCoverage.min_files(%{}) == 1
      assert RuleCoverage.default_min_files() == 1
    end
  end

  describe "unchecked/2" do
    test "names the rules whose type is not enabled" do
      flow = %{type: :single_control_flow}
      dep = %{type: :no_direct_dependency}

      assert RuleCoverage.unchecked([flow, dep], [:no_direct_dependency]) == [flow]
      assert RuleCoverage.unchecked([flow, dep], []) == [flow, dep]
    end
  end

  # DND-5437: a graph-engine rule is run by `mix anchor.graph`, never by Credo,
  # so Credo's "no enabled check reads it" report must skip it. The engine
  # lookup is injected, standing in for a test-only schema with a graph type.
  # Sabotage record: ../../sabotage_records/rule_coverage-20261103-dnd_5437.md
  describe "unchecked/3" do
    @engines %{g: :graph, a: :ast}

    defp engine_of(type), do: Map.fetch!(@engines, type)

    test "a graph-engine rule is never reported unchecked" do
      assert RuleCoverage.unchecked([%{type: :g}], [], &engine_of/1) == []
    end

    test "positive control: an AST rule with no enabled check is reported" do
      assert RuleCoverage.unchecked([%{type: :a}], [], &engine_of/1) == [%{type: :a}]
    end

    test "an AST rule with an enabled check is not reported" do
      assert RuleCoverage.unchecked([%{type: :a}], [:a], &engine_of/1) == []
    end

    test "only the AST rule of a mixed list is reported, in order" do
      rules = [%{type: :g}, %{type: :a}, %{type: :g}]

      assert RuleCoverage.unchecked(rules, [], &engine_of/1) == [%{type: :a}]
    end

    test "unchecked/2 looks the engine up in RuleSchema" do
      assert RuleCoverage.unchecked([%{type: :single_control_flow}], []) ==
               [%{type: :single_control_flow}]
    end
  end

  # DND-5440 (DND-5437's Pass-2): a graph-engine rule's floor is min_modules,
  # judged by mix anchor.graph, so Credo's file floor and allowed-caller
  # reports skip it. The engine lookup is injected, standing in for a
  # test-only schema with a graph type.
  # Sabotage record: ../../sabotage_records/rule_coverage-20261103-dnd_5440_graph_runner.md
  describe "below_floor/3 and missing_allowed_callers/3 skip graph rules" do
    @graph_engines %{g: :graph, must_use_module: :ast, no_direct_dependency: :ast}

    defp graph_engine_of(type), do: Map.fetch!(@graph_engines, type)

    test "a graph rule with a floor it cannot meet is not reported" do
      graph_rule = %{type: :g, paths: ["nowhere/*.ex"], min_files: 5}
      assert RuleCoverage.below_floor([graph_rule], [@lib_a], &graph_engine_of/1) == []
    end

    test "positive control: an AST rule's floor still fires beside it" do
      graph_rule = %{type: :g, paths: ["nowhere/*.ex"]}
      ast_rule = paths_rule(["nowhere/*.ex"])

      assert RuleCoverage.below_floor([graph_rule, ast_rule], [@lib_a], &graph_engine_of/1) ==
               [{ast_rule, 0}]
    end

    test "a graph rule's allowed callers are not reported; an AST rule's still are" do
      graph_rule = %{type: :g, paths: ["lib/*.ex"], recursive: false, allowed_callers: [App.Gone]}

      ast_rule = %{
        type: :no_direct_dependency,
        paths: ["lib/*.ex"],
        recursive: false,
        allowed_callers: [App.Gone]
      }

      facts = [Map.put(@lib_a, :defined_modules, [App.A])]

      assert RuleCoverage.missing_allowed_callers(
               [graph_rule, ast_rule],
               facts,
               &graph_engine_of/1
             ) ==
               [{ast_rule, [App.Gone]}]
    end
  end
end
