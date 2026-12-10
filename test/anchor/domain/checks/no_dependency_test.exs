defmodule Anchor.Domain.Checks.NoDependencyTest do
  # Pure Domain detection for the `no_direct_dependency` check:
  # (bare AST, already-selected rules) in, `[%Violation{}]` out. No Credo types,
  # no IO. Rule SELECTION is the Manager's job; the Framework mapping to
  # `Credo.Issue` is Base's job and is exercised via `Anchor.Check.NoDependency`
  # in test/anchor/check/no_dependency_test.exs.
  #
  # This suite covers Gap A (`forbidden_patterns`) and Gap A' (`match` mode) added
  # in DND-142; the pre-existing exact-`forbidden_modules` behavior and the
  # Gap-B Erlang-atom path are exercised end-to-end in the Framework suite.
  #
  # Matrix: docs/phase-d-gap-test-matrix.md
  #   "lib/anchor/domain/checks/no_dependency.ex -> detect_violations/2 -> #1-10".
  #
  # Sabotage record:
  #   ../../../sabotage_records/no_dependency-20260913-dnd_142_gap_a_forbidden_patterns_match.md
  use ExUnit.Case, async: true

  alias Anchor.Domain.Checks.NoDependency
  alias Anchor.Domain.Violation

  defp ast(source), do: Code.string_to_quoted!(source)

  defp detect(source, rule), do: NoDependency.detect_violations(ast(source), [rule])

  describe "detect_violations/2 — forbidden_patterns and match (Gap A + A')" do
    # Matrix row 1 — Happy Path: a pattern flags a matching dependency.
    test "forbidden_patterns flags a matching dependency" do
      source = """
      defmodule W do
        def f do
          WaltUi.Contacts.Adapters.Repositories.Repository.all(q)
        end
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.Adapters.*"], match: :reference}

      assert [%Violation{} = violation] = detect(source, rule)

      assert violation.message ==
               "Module has forbidden direct dependency on WaltUi.Contacts.Adapters.Repositories.Repository" <>
                 ". Fix: do not reference *.Adapters.* from a module this rule selects; reach it through a module the rule allows"

      assert violation.trigger == "WaltUi.Contacts.Adapters.Repositories.Repository"
      assert violation.line == 3
    end

    # Matrix row 2 — Positive Control: a Domain-only file passes the pattern rule.
    test "a Domain-only file passes the pattern rule" do
      source = """
      defmodule W do
        def f, do: WaltUi.Contacts.Domain.Foo.call(q)
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.Adapters.*"], match: :reference}

      assert detect(source, rule) == []
    end

    # Matrix row 3 — Validation: the pattern is dot-bounded (no substring match).
    test "the pattern is dot-bounded — AdaptersHelper does not match *.Adapters.*" do
      source = """
      defmodule W do
        def f, do: Foo.AdaptersHelper.call(q)
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.Adapters.*"], match: :reference}

      assert detect(source, rule) == []
    end

    # Matrix row 4 — Happy Path: forbidden_modules and forbidden_patterns both fire.
    test "forbidden_modules and forbidden_patterns both fire" do
      source = """
      defmodule W do
        def f, do: MyApp.Repo.all(q)
        def g, do: X.Adapters.Y.call(q)
      end
      """

      rule = %{
        forbidden_modules: [MyApp.Repo],
        forbidden_patterns: ["*.Adapters.*"],
        match: :reference
      }

      violations = detect(source, rule)

      assert length(violations) == 2

      triggers = violations |> Enum.map(& &1.trigger) |> MapSet.new()
      assert triggers == MapSet.new(["MyApp.Repo", "X.Adapters.Y"])
    end

    # Matrix row 5 — Control Flow Decisioning: a pattern-matched module is
    # reported at every line that references it, so a disable covers one line.
    test "a pattern-matched module referenced twice is reported at each reference line" do
      source = """
      defmodule W do
        def f, do: X.Adapters.Y.a(q)
        def g, do: :noop
        def h, do: X.Adapters.Y.b(q)
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.Adapters.*"], match: :reference}

      assert [
               %Violation{trigger: "X.Adapters.Y", line: 2},
               %Violation{trigger: "X.Adapters.Y", line: 4}
             ] =
               detect(source, rule)
    end

    # Matrix row 6 — Happy Path: match: :reference (default) flags an inert
    # reference (an alias held as a map value, never called).
    test "match: :reference flags an inert alias held as a map value" do
      source = """
      defmodule W do
        @config %{a: Foo.Adapters.L}
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.Adapters.*"], match: :reference}

      assert [%Violation{} = violation] = detect(source, rule)
      assert violation.trigger == "Foo.Adapters.L"
      assert violation.line == 2
    end

    # Matrix row 7 — Validation (router carve-out): match: :call passes the same
    # inert map value.
    test "match: :call passes an inert alias held as a map value" do
      source = """
      defmodule W do
        @config %{a: Foo.Adapters.L}
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.Adapters.*"], match: :call}

      assert detect(source, rule) == []
    end

    # Matrix row 8 — Happy Path: match: :call flags a real call.
    test "match: :call flags a real call on the forbidden pattern" do
      source = """
      defmodule W do
        def f, do: Foo.Adapters.L.enrich(x)
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.Adapters.*"], match: :call}

      assert [%Violation{} = violation] = detect(source, rule)
      assert violation.trigger == "Foo.Adapters.L"
      assert violation.line == 2
    end

    # Matrix row 9 — Happy Path (B): an Erlang-atom forbidden_modules entry flags
    # a bare-atom remote call.
    test "an Erlang-atom forbidden_modules entry flags a remote atom call" do
      source = """
      defmodule W do
        def f, do: :telemetry.execute(a, b, c)
      end
      """

      rule = %{forbidden_modules: [:telemetry], forbidden_patterns: [], match: :reference}

      assert [%Violation{} = violation] = detect(source, rule)
      assert violation.trigger == ":telemetry"
      assert violation.line == 2
    end

    # Matrix row 10 — Positive Control: a clean file under both selectors passes.
    test "a clean file passes under both selectors" do
      source = """
      defmodule W do
        def f, do: Enum.map([1], & &1)
      end
      """

      rule = %{
        forbidden_modules: [MyApp.Repo],
        forbidden_patterns: ["*.Adapters.*"],
        match: :reference
      }

      assert detect(source, rule) == []
    end
  end

  # Gap F (DND-150): `same_context` scoping of `forbidden_patterns` matches.
  # Matrix: docs/gap-f-same-context-test-matrix.md
  #   "lib/anchor/domain/checks/no_dependency.ex -> detect_violations/3 -> #1-10".
  #
  # Sabotage record:
  #   ../../../sabotage_records/no_dependency-20260913-dnd_150_a2_same_context_detection.md
  describe "detect_violations/3 — same_context scoping (Gap F)" do
    defp detect3(source, rule, file_context),
      do: NoDependency.detect_violations(ast(source), [rule], file_context)

    # Matrix row 1 — Happy Path: a same-context dep is flagged.
    test "flags a forbidden_patterns match that shares the file's context" do
      source = """
      defmodule W do
        def f, do: WaltUi.Contacts.Managers.Highlights.run(x)
      end
      """

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*.Managers.*"],
        match: :call,
        same_context: true,
        context_depth: 2
      }

      assert [%Violation{} = violation] = detect3(source, rule, ["WaltUi", "Contacts"])
      assert violation.trigger == "WaltUi.Contacts.Managers.Highlights"
      assert violation.line == 2
    end

    # Matrix row 2 — Control Flow: a cross-context dep is allowed.
    test "does not flag a forbidden_patterns match in a different context" do
      source = """
      defmodule W do
        def f, do: WaltUi.Search.Managers.Index.run(x)
      end
      """

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*.Managers.*"],
        match: :call,
        same_context: true,
        context_depth: 2
      }

      assert detect3(source, rule, ["WaltUi", "Contacts"]) == []
    end

    # Matrix row 3 — Control Flow: same_context: false flags every pattern match.
    test "same_context: false flags a cross-context pattern match (regression guard)" do
      source = """
      defmodule W do
        def f, do: WaltUi.Search.Managers.Index.run(x)
      end
      """

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*.Managers.*"],
        match: :call,
        same_context: false,
        context_depth: 2
      }

      assert [%Violation{trigger: "WaltUi.Search.Managers.Index"}] =
               detect3(source, rule, ["WaltUi", "Contacts"])
    end

    # Matrix row 4 — Control Flow: absent same_context is identical to /2.
    test "absent same_context is identical to detect_violations/2" do
      source = """
      defmodule W do
        def f, do: WaltUi.Search.Managers.Index.run(x)
        def g, do: WaltUi.Billing.Managers.Ledger.run(x)
      end
      """

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*.Managers.*"],
        match: :call
      }

      violations = detect3(source, rule, ["WaltUi", "Contacts"])
      assert length(violations) == 2
      assert violations == NoDependency.detect_violations(ast(source), [rule])
    end

    # Matrix row 5 — Error Handling: exact forbidden_modules ignores scoping.
    test "an exact forbidden_modules match is reported even under same_context" do
      source = """
      defmodule W do
        def f, do: WaltUi.Repo.all(q)
      end
      """

      rule = %{
        forbidden_modules: [WaltUi.Repo],
        forbidden_patterns: [],
        same_context: true,
        context_depth: 2
      }

      assert [%Violation{trigger: "WaltUi.Repo"}] = detect3(source, rule, ["WaltUi", "Contacts"])
    end

    # Matrix row 6 — Validation: a dep with fewer than context_depth segments.
    # The file context is deliberately the SAME single segment as the dep
    # (`["SomeMod"]`), so the ONLY thing keeping this at 0 is the fewer-than-depth
    # guard (`context_prefix/2` returning nil for a segment list shorter than
    # context_depth). If that guard were removed both sides would truncate to
    # `["SomeMod"]`, compare equal, and wrongly report — so this row is a
    # non-vacuous test of that branch, not merely a different-context case.
    test "does not flag a pattern match when neither side has context_depth segments" do
      source = """
      defmodule W do
        def f, do: SomeMod.run(x)
      end
      """

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*SomeMod"],
        match: :call,
        same_context: true,
        context_depth: 2
      }

      assert detect3(source, rule, ["SomeMod"]) == []
    end

    # Matrix row 7 — Validation: nil file_context under a same_context rule.
    test "nil file_context reports nothing for a scoped pattern match (deny-side default)" do
      source = """
      defmodule W do
        def f, do: WaltUi.Contacts.Managers.Highlights.run(x)
      end
      """

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*.Managers.*"],
        match: :call,
        same_context: true,
        context_depth: 2
      }

      assert detect3(source, rule, nil) == []
    end

    # Matrix row 8 — Control Flow: mixed deps, only the same-context one reported.
    test "reports only the same-context dep among mixed deps" do
      source = """
      defmodule W do
        def f, do: WaltUi.Contacts.Managers.A.run(x)
        def g, do: WaltUi.Search.Managers.B.run(x)
      end
      """

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*.Managers.*"],
        match: :call,
        same_context: true,
        context_depth: 2
      }

      assert [%Violation{} = violation] = detect3(source, rule, ["WaltUi", "Contacts"])
      assert violation.trigger == "WaltUi.Contacts.Managers.A"
      assert violation.line == 2
    end

    # Matrix row 9 — Control Flow: a deeper context_depth narrows context.
    test "context_depth: 3 treats sibling depth-3 contexts as different" do
      source = """
      defmodule W do
        def f, do: WaltUi.Integrations.Managers.X.run(x)
      end
      """

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*.Managers.*"],
        match: :call,
        same_context: true,
        context_depth: 3
      }

      assert detect3(source, rule, ["WaltUi", "Integrations", "Processors"]) == []
    end

    # Matrix row 10 — Happy Path: line + trigger preserved on a same-context match.
    test "preserves the dep's first-reference line and inspect/1 trigger" do
      source = """
      defmodule W do
        def f, do: :noop
        def g, do: WaltUi.Contacts.Managers.Highlights.run(x)
      end
      """

      dep = WaltUi.Contacts.Managers.Highlights

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*.Managers.*"],
        match: :call,
        same_context: true,
        context_depth: 2
      }

      assert [%Violation{} = violation] = detect3(source, rule, ["WaltUi", "Contacts"])
      assert violation.line == 3
      assert violation.trigger == inspect(dep)
    end
  end

  # DND-1292: a `forbidden_patterns` glob is `*` plus literals. A `?` used to
  # make the character before it optional, so `*.Webs?.*` also forbade `.Web.`.
  # Sabotage record: ../../../sabotage_records/glob_pattern-20260929-dnd_1292_glob_escape.md
  describe "detect_violations/2 — forbidden_patterns metacharacters (DND-1292)" do
    test "positive control: the same source is flagged by the plain `*.Web.*`" do
      source = """
      defmodule W do
        def f, do: App.Web.Foo.call(q)
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.Web.*"], match: :reference}

      assert [%Violation{trigger: "App.Web.Foo"}] = detect(source, rule)
    end

    test "a `?` in a forbidden pattern is a literal" do
      source = """
      defmodule W do
        def f, do: App.Web.Foo.call(q)
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.Webs?.*"], match: :reference}

      assert detect(source, rule) == []
    end

    test "a `+` in a forbidden pattern is a literal" do
      source = """
      defmodule W do
        def f, do: App.Web.Foo.call(q)
      end
      """

      rule = %{forbidden_modules: [], forbidden_patterns: ["*.We+b.*"], match: :reference}

      assert detect(source, rule) == []
    end
  end

  # Several modules in one file, each its own owner: the sites read in source
  # order whichever owner is named first, with or without allowed callers.
  describe "detect_violations/2 — site order" do
    @two_modules """
    defmodule App.Two do
      def a, do: Sample.Repo.all(Q)
    end

    defmodule App.One do
      def b, do: Sample.Repo.all(Q)
    end
    """

    test "violations are in ascending line order across owners, with allowed callers" do
      rule = %{
        forbidden_modules: [Sample.Repo],
        forbidden_patterns: [],
        match: :call,
        allowed_callers: [App.Allowed]
      }

      assert Enum.map(detect(@two_modules, rule), & &1.line) == [2, 6]
    end
  end

  # An AST built without positions has no line to report at: each dependency is
  # one violation with `line: nil`, however many times it is referenced, with or
  # without allowed callers.
  describe "detect_violations/2 — an AST that carries no line" do
    defp without_lines(ast) do
      Macro.prewalk(ast, fn
        {form, meta, args} when is_list(meta) -> {form, Keyword.delete(meta, :line), args}
        other -> other
      end)
    end

    @unlined """
    defmodule App.One do
      def a, do: Sample.Repo.all(Q)
      def b, do: Sample.Repo.one(Q)
    end
    """

    test "a forbidden module referenced twice is one violation, at no line" do
      rule = %{forbidden_modules: [Sample.Repo], forbidden_patterns: [], match: :call}

      assert [%Violation{line: nil}] =
               NoDependency.detect_violations(without_lines(ast(@unlined)), [rule])
    end

    test "the same holds for a rule with allowed callers" do
      rule = %{
        forbidden_modules: [Sample.Repo],
        forbidden_patterns: [],
        match: :call,
        allowed_callers: [App.Allowed]
      }

      assert [%Violation{line: nil}] =
               NoDependency.detect_violations(without_lines(ast(@unlined)), [rule])
    end
  end

  # A file no rule selected is not analysed at all: the once-per-file report
  # of an unresolvable directive belongs to a file some rule checks.
  #
  # Sabotage record: ../../../sabotage_records/no_dependency-20261210-athena_credo_checks_faster.md
  describe "detect_violations/3 — no rules" do
    @unresolved """
    defmodule MyApp.Thing do
      alias @target, as: T
      def run, do: T.go()
    end
    """

    test "with no rules, even an unresolvable alias is not reported" do
      assert NoDependency.detect_violations(ast(@unresolved), [], nil) == []
    end

    test "with a rule, the same file reports the unresolvable alias" do
      rule = %{forbidden_modules: [Sample.Repo], forbidden_patterns: []}

      assert [%Violation{trigger: "alias"}] =
               NoDependency.detect_violations(ast(@unresolved), [rule], nil)
    end
  end

  # A rule's `forbidden_patterns` are compiled into one matcher per rule; a
  # dependency any one of them matches is forbidden, not only the first.
  #
  # Sabotage record: ../../../sabotage_records/no_dependency-20261210-athena_credo_checks_faster.md
  describe "detect_violations/2 — several forbidden patterns" do
    test "a dependency matched by any one of a rule's forbidden patterns is reported" do
      source = """
      defmodule MyApp.Thing do
        def f, do: MyApp.Infra.Repo.all(q)
      end
      """

      rule = %{
        forbidden_modules: [],
        forbidden_patterns: ["*.Web.*", "*.Infra.*", "*.Other.*"],
        match: :reference
      }

      assert [%Violation{trigger: "MyApp.Infra.Repo", line: 2}] = detect(source, rule)
      assert detect(source, %{rule | forbidden_patterns: ["*.Web.*", "*.Other.*"]}) == []
    end
  end
end
