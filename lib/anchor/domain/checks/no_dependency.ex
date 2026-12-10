defmodule Anchor.Domain.Checks.NoDependency do
  @moduledoc """
  Pure detection for the "no forbidden direct dependency" check — the **Domain**
  bucket (ADR 001).

  Given an already-acquired AST and the rules already selected for the file (the
  Manager does rule selection; the Framework edge acquires the AST), this returns
  the `%Anchor.Domain.Violation{}` list the check reports. Every function here is
  side-effect-free: same AST and rules in, same violations out. There is **zero
  `Credo.*`** and no IO — mapping a `%Violation{}` onto a `Credo.Issue` is the
  Framework's job (`Anchor.Check.Base`), and acquiring the AST is
  `Anchor.Check.Source`'s.

  This is the first `Anchor.Domain.Checks.*` module; later per-check extractions
  (T6.x) mirror its shape: a pure `detect_violations/N` that takes the bare AST
  plus the pre-selected rules and returns `[%Anchor.Domain.Violation{}]`.

  ## What it detects

  For each rule, every forbidden module the file depends on in the rule's `match`
  mode (per `Anchor.Domain.DependencyAnalyzer.attributed_dependency_lines/2`,
  which resolves aliases and imports) yields one violation **per line
  it is referenced on**, in source order. Every site is reported at its own
  line, so a line-level Credo disable excuses exactly the line under it and never
  a later reference to the same module. Several references on one line are one
  violation; the line is `nil` only when the AST carries no line (Credo then
  defaults it).

  A `forbidden_modules` entry may be an Elixir alias (`MyApp.Repo`) or a bare
  Erlang/OTP atom (`:telemetry`); the latter matches a bare-atom remote call.

  ## Forbidden functions (DND-1267)

  A rule's `forbidden_functions` (`%Anchor.Domain.FunctionRef{}`s) is checked
  against every function the file calls or captures
  (`DependencyAnalyzer.function_references/1`), whatever the rule's `match`:
  one violation per rule per function reached, at every line it is called on. A call site
  whose module or function the source cannot show is reported once, however
  many rules apply, when it could reach a forbidden function of any of them.

  An `alias`/`import`/`require` whose target cannot be resolved statically
  (`DependencyAnalyzer.unresolved_directives/1`) hides every reference made
  through it, so it is reported too — **once per file**, when at least one rule
  applies, never once per rule.

  ## Allowed callers (DND-1269)

  A rule's `allowed_callers` exempts the listed modules from **every** relation
  of that rule: `forbidden_modules`, `forbidden_patterns`,
  `forbidden_functions`, and a dynamic call that could reach one of its
  forbidden functions. The exemption is per defining module, never per file:
  each dependency and call is attributed to the module whose body it is in
  (`DependencyAnalyzer.attributed_dependency_lines/2`,
  `attributed_function_references/1`), so a file holding an allowed module and
  another module cannot launder the other's calls. Code the source cannot place
  in a module (top level, a `quote`, a non-literal `defmodule`, a `defimpl`
  for a list) is never exempt. A module-level dependency is reported at every
  line a module that is not exempt reaches it.

  It exempts nothing else. The exemption is per rule: another rule that does
  not list the module still reports it. An unresolvable directive is reported
  for the file whatever the rules say, because it hides references from every
  rule. A rule with no `allowed_callers` reads exactly the file-wide sets it
  read before.

  ## Same-context scoping (Gap F)

  A rule may set `same_context: true` to scope its `forbidden_patterns` matches
  to the checked file's own context (its first `context_depth` namespace
  segments) — reporting a pattern match only when the dependency shares that
  context. Exact `forbidden_modules` matches are never scoped, a
  fewer-than-`context_depth` or `nil` context is the deny-side (nothing
  reported), and `same_context: false`/absent reports every match exactly as
  before. `detect_violations/3` carries the full semantics; the `/2` back-compat
  entry point passes `file_context: nil` (no scoping).
  """

  use Anchor.Domain.Detector

  @doc "The rule type this detector reads (DND-8063)."
  @impl Anchor.Domain.Detector
  def rule_type, do: :no_direct_dependency

  @doc "Detects one file's `%Anchor.Domain.Detector.Input{}` (DND-8063)."
  @impl Anchor.Domain.Detector
  def detect(%Anchor.Domain.Detector.Input{} = input),
    do: detect_violations(input.ast, input.rules, file_context(input.module_names))

  alias Anchor.Domain.AllowedCallers
  alias Anchor.Domain.DependencyAnalyzer
  alias Anchor.Domain.FunctionRef
  alias Anchor.Domain.GlobPattern
  alias Anchor.Domain.RuleShapes
  alias Anchor.Domain.Violation

  @behaviour Anchor.Domain.RuleShape

  @impl Anchor.Domain.RuleShape
  def shape(rule) do
    forbidden =
      Enum.map(Map.get(rule, :forbidden_modules) || [], &inspect/1) ++
        (Map.get(rule, :forbidden_patterns) || []) ++
        Enum.map(Map.get(rule, :forbidden_functions) || [], &FunctionRef.to_string/1)

    "do not reference #{Enum.join(forbidden, ", ")} from a module this rule selects; reach " <>
      "it through a module the rule allows"
  end

  @doc """
  Returns the `%Violation{}` list for `ast` against the already-selected `rules`.

  Back-compat entry point: delegates to `detect_violations/3` with
  `file_context: nil`, i.e. no `same_context` scoping — identical to the
  behavior before Gap F (DND-150).
  """
  @spec detect_violations(Macro.t(), [map()]) :: [Violation.t()]
  def detect_violations(ast, rules), do: detect_violations(ast, rules, nil)

  @doc """
  Returns the `%Violation{}` list for `ast` against the already-selected `rules`,
  scoping `forbidden_patterns` matches to the checked file's own context when a
  rule sets `same_context: true` (Gap F, DND-150).

  `file_context` is the checked file's own context — the list of leading
  namespace segments of its defining module (e.g. `["WaltUi", "Contacts"]`) — or
  `nil` when the file has no derivable module name. It is compared segment-for-
  segment against each dependency's own context, truncated to the rule's
  `context_depth`.

  Scoping rules (only when a rule's `same_context` is `true`):

    * A `forbidden_patterns` match is reported **iff** the dependency's context
      equals the file's context (both truncated to `context_depth`).
    * A dependency (or the file) with fewer than `context_depth` namespace
      segments has no derivable context → treated as **not** same-context → not
      reported.
    * `file_context: nil` under a `same_context` rule reports nothing for that
      rule's pattern matches — the deny-side default: with no file context to
      compare, a scoped match cannot be confirmed same-context.

  Exact `forbidden_modules` matches are **never** scoped — they always report,
  regardless of `same_context`. When `same_context` is `false`/absent, every
  pattern match is reported exactly as before (hard back-compat guarantee).
  """
  @spec detect_violations(Macro.t(), [map()], [String.t()] | nil) :: [Violation.t()]
  def detect_violations(_ast, [], _file_context), do: []

  def detect_violations(ast, rules, file_context) do
    dependencies_by_mode =
      rules
      |> Enum.map(&rule_mode/1)
      |> Enum.uniq()
      |> Map.new(&{&1, dependencies_for(ast, &1)})

    rules
    |> Enum.flat_map(fn rule ->
      dependencies = rule_dependencies(rule, Map.fetch!(dependencies_by_mode, rule_mode(rule)))
      forbidden_modules = rule.forbidden_modules || []

      forbidden_pattern? =
        GlobPattern.module_pattern_matcher(Map.get(rule, :forbidden_patterns, []) || [])

      same_context = Map.get(rule, :same_context, false)
      context_depth = Map.get(rule, :context_depth, 2)

      dependencies
      |> Enum.filter(fn {dependency, _line} ->
        forbidden?(
          dependency,
          forbidden_modules,
          forbidden_pattern?,
          same_context,
          context_depth,
          file_context
        )
      end)
      |> Enum.map(&RuleShapes.with_shape(build_violation(&1), shape(rule)))
    end)
    |> Enum.concat(function_violations(ast, rules))
    |> Enum.concat(unresolved_violations(ast))
  end

  # DND-1267: `forbidden_functions`. Every function the file calls or captures
  # (`DependencyAnalyzer.function_references/1`) that a rule's token names is
  # one violation per rule per call line. A function is reached only by a
  # call, so the rule's `match` mode does not apply here.
  #
  # A call site whose module or function cannot be resolved is reported once
  # (not once per rule) when it could reach a forbidden function of any
  # applicable rule, so no rule reads green over a call it could not check.
  # One that could not (`m.fetch(x)` when only `user_info` is forbidden) is not.
  #
  # DND-1269: a rule's allowed callers are exempt from both, for that rule only.
  defp function_violations(ast, rules) do
    if Enum.all?(rules, &(forbidden_functions(&1) == [])) do
      []
    else
      references = DependencyAnalyzer.attributed_function_references(ast)

      Enum.flat_map(rules, &rule_forbidden_calls(&1, references)) ++
        Enum.flat_map(references.dynamic, &dynamic_violation(&1, reachable_refs(&1, rules)))
    end
  end

  defp rule_forbidden_calls(rule, references) do
    references
    |> then(&rule_call_sites(rule, &1))
    |> forbidden_calls(forbidden_functions(rule))
    |> Enum.map(&RuleShapes.with_shape(&1, shape(rule)))
  end

  defp forbidden_functions(rule), do: Map.get(rule, :forbidden_functions) || []

  defp allowed_callers(rule), do: Map.get(rule, :allowed_callers) || []

  # The `{module, [line]}` sites from `dependencies_for/2`, less the entries an
  # allowed caller owns (none, for a rule with no allowed callers): one
  # `{module, line}` per reference line, so each site is its own violation.
  defp rule_dependencies(rule, %{by_owner_sites: by_owner}), do: rule_sites(rule, by_owner)

  defp rule_call_sites(rule, %{by_owner_sites: by_owner}), do: rule_sites(rule, by_owner)

  defp rule_sites(rule, by_owner) do
    by_owner
    |> not_exempt_sites(allowed_callers(rule))
    |> Enum.flat_map(&expand_sites/1)
  end

  defp expand_sites({key, lines}), do: Enum.map(lines, &{key, &1})

  # `[{owner, key, [line]}]` less the entries an allowed caller owns, as
  # `[{key, [line]}]`, sorted: the lines of the owners that are not exempt,
  # merged per key.
  defp not_exempt_sites(by_owner, allowed) do
    by_owner
    |> Enum.reject(fn {owner, _key, _lines} -> AllowedCallers.allows?(allowed, owner) end)
    |> Enum.group_by(fn {_owner, key, _lines} -> key end, fn {_owner, _key, lines} -> lines end)
    |> Enum.map(fn {key, lines} ->
      {key, lines |> List.flatten() |> Enum.uniq() |> sort_lines()}
    end)
    |> Enum.sort()
  end

  # Integer lines ascending, then `nil`; `nil` is kept only when no site has a line.
  defp sort_lines(lines) do
    case lines |> Enum.reject(&is_nil/1) |> Enum.sort() do
      [] -> [nil]
      numbered -> numbered
    end
  end

  # The forbidden functions a dynamic call site could reach, from the rules
  # that do not exempt the module it is in.
  defp reachable_refs(site, rules) do
    rules
    |> Enum.reject(&AllowedCallers.allows?(allowed_callers(&1), site.owner))
    |> Enum.flat_map(&forbidden_functions/1)
    |> Enum.uniq()
  end

  defp forbidden_calls(_calls, []), do: []

  defp forbidden_calls(calls, refs) do
    for {{module, function, arity}, line} <- calls,
        Enum.any?(refs, &FunctionRef.matches?(&1, module, function, arity)) do
      called = FunctionRef.format(module, function, arity)

      %Violation{
        message: "Module calls forbidden function #{called}#{unknown_arity(arity)}",
        line: line,
        trigger: called
      }
    end
  end

  defp unknown_arity(:any), do: " (arity unknown)"
  defp unknown_arity(_arity), do: ""

  defp dynamic_violation(site, refs) do
    case Enum.filter(refs, &FunctionRef.may_reach?(&1, site.module, site.function, site.arity)) do
      [] ->
        []

      reachable ->
        names = Enum.map_join(reachable, ", ", &FunctionRef.to_string/1)

        [
          %Violation{
            message:
              "Anchor cannot statically resolve the module or function of this call, so it " <>
                "cannot rule out a call to a forbidden function (#{names}). Fix: call it " <>
                "through a literal module and function name (e.g. `MyApp.Mod.fun(x)`, " <>
                "`apply(MyApp.Mod, :fun, [x])`) so the rule can check it; if it can never " <>
                "reach #{names}, disable this check for the line with a Credo comment.",
            line: site.line,
            trigger: site.function && Atom.to_string(site.function)
          }
        ]
    end
  end

  defp rule_mode(rule), do: if(Map.get(rule, :match) == :call, do: :call, else: :reference)

  # Gap A': the dependency set a rule consults, as `{module, [line]}`
  # with every line the module is referenced on. `:call` mode looks at
  # call-position dependencies only (honoring the router carve-out); `:reference`
  # (default) at every referenced module. Both resolve aliases and imports
  # (DND-1266). Computed once per mode per file, not once per rule.
  defp dependencies_for(ast, mode), do: DependencyAnalyzer.attributed_dependency_lines(ast, mode)

  # DND-1266: a directive whose target cannot be resolved statically hides every
  # reference made through it. It is reported once per file (the caller has at
  # least one applicable rule), so no rule can read green over code it could not
  # check, and N rules do not produce N copies of the same issue.
  defp unresolved_violations(ast) do
    ast
    |> DependencyAnalyzer.unresolved_directives()
    |> Enum.map(fn {directive, line} ->
      %Violation{
        message:
          "Anchor cannot statically resolve the target of this `#{directive}`, so references " <>
            "made through it cannot be checked for forbidden dependencies. " <>
            "Fix: name the module literally (e.g. `#{directive} MyApp.Foo`).",
        line: line,
        trigger: Atom.to_string(directive)
      }
    end)
  end

  # A dependency is forbidden when it is an exact `forbidden_modules` entry (Gap
  # B lets that be a bare Erlang atom) OR its module name matches a
  # `forbidden_patterns` glob (Gap A) that is in-scope for this rule (Gap F). A
  # module matched by both is filtered once, so it is reported once.
  #
  # Exact `forbidden_modules` matches are NEVER scoped by `same_context` — they
  # name absolute IO modules (`Repo`, `:telemetry`) for which a same-subdomain
  # qualifier is meaningless. Only `forbidden_patterns` matches are scoped.
  defp forbidden?(
         dependency,
         forbidden_modules,
         forbidden_pattern?,
         same_context,
         context_depth,
         file_context
       ) do
    dependency in forbidden_modules or
      pattern_forbidden?(
        dependency,
        forbidden_pattern?,
        same_context,
        context_depth,
        file_context
      )
  end

  # `forbidden_pattern?` is the rule's `forbidden_patterns` compiled once per
  # rule (`GlobPattern.module_pattern_matcher/1`), not once per dependency.
  defp pattern_forbidden?(
         dependency,
         forbidden_pattern?,
         same_context,
         context_depth,
         file_context
       ) do
    forbidden_pattern?.(to_string(dependency)) and
      in_scope?(dependency, same_context, context_depth, file_context)
  end

  # Gap F scoping gate. `same_context: false`/absent => every pattern match is in
  # scope (report it), preserving pre-Gap-F behavior exactly. When `true`, a
  # match is in scope only if the dependency and the file share a context: both
  # module names must have at least `context_depth` segments and their first
  # `context_depth` segments must be equal. A `nil` file context (no derivable
  # module name) is the deny-side default — nothing to compare, so not in scope.
  defp in_scope?(_dependency, false, _context_depth, _file_context), do: true

  defp in_scope?(dependency, true, context_depth, file_context) do
    file_ctx = context_prefix(file_context, context_depth)
    dep_ctx = context_prefix(dependency_segments(dependency), context_depth)

    not is_nil(file_ctx) and not is_nil(dep_ctx) and file_ctx == dep_ctx
  end

  # The first `context_depth` segments of a segment list, or `nil` when there are
  # fewer than `context_depth` of them (no derivable context). A `nil` input
  # (absent file context) stays `nil`.
  defp context_prefix(nil, _context_depth), do: nil

  defp context_prefix(segments, context_depth) do
    if length(segments) >= context_depth, do: Enum.take(segments, context_depth), else: nil
  end

  # A dependency's own namespace segments, as bare strings (`["WaltUi",
  # "Contacts", ...]`). A bare Erlang/OTP atom (`:telemetry`) has no Elixir
  # namespace, so it yields `[]` and never derives a context — `Module.split/1`
  # would raise on it, so it is never called for one.
  defp dependency_segments(dependency) do
    if elixir_module?(dependency), do: Module.split(dependency), else: []
  end

  # `line` is one reference site of the dependency, as the analyzer
  # resolved it — so an aliased or imported reference points at the line that
  # reaches the module, not at a literal spelling of its full name.
  defp build_violation({forbidden_module, line}) do
    %Violation{
      message: "Module has forbidden direct dependency on #{inspect(forbidden_module)}",
      line: line,
      trigger: inspect(forbidden_module)
    }
  end

  defp elixir_module?(module), do: match?("Elixir." <> _, Atom.to_string(module))

  # The file's own context (Gap F, DND-150): the namespace segments of its
  # first defining module, as bare strings (a leading `Elixir.` dropped, so
  # real and test-supplied names both work). `nil` when the file defines no
  # module. Moved here from the Credo check with DND-8063.
  defp file_context([]), do: nil
  defp file_context([module_name | _rest]), do: name_segments(module_name)

  defp name_segments(module_name) do
    case String.split(module_name, ".") do
      ["Elixir" | rest] -> rest
      segments -> segments
    end
  end
end
