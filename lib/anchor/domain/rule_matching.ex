defmodule Anchor.Domain.RuleMatching do
  @moduledoc """
  Pure rule-selection predicates: does a parsed rule apply to a given file?

  Domain bucket (ADR 001): these functions operate only on a parsed rule map and
  a set of **already-derived facts** about the file. They never read source,
  never parse an AST, and never call Credo. Deriving the facts (running the AST
  through `Anchor.DependencyAnalyzer`, reading `source_file.filename`) is the
  caller's job — `Anchor.Check.Base` does it and hands the results in.

  A rule selects a file by exactly one of three selectors, tried in order:

    1. `paths` — a list of globs matched against the filename (recursive `**`
       semantics when `recursive` is true, single-`*` semantics otherwise).
    2. `pattern` — a module-name glob matched against any of the file's module
       names.
    3. `uses_module` — the file `use`s the named module.

  A rule carrying none of these selects nothing (deny by default). A config
  cannot load such a rule: `Anchor.Domain.RuleSchema` rejects it (DND-1286),
  so it never reads green. Nor can it load a rule carrying two, since only the
  first would be read (DND-1290). These selector fields are the ones
  `Anchor.Domain.RuleSchema` requires; a new selector must be added to both.
  """

  alias Anchor.Domain.GlobPattern

  @typedoc """
  Facts about a source file, derived by the caller before selection.

    * `:filename` — the file's path, as a string.
    * `:module_names` — the module names the file defines, as strings. A file
      with several modules is selectable if ANY of them matches a module
      `pattern` rule.
    * `:uses` — the modules the file `use`s, as module atoms.
  """
  @type facts :: %{
          :filename => String.t(),
          :module_names => [String.t()],
          :uses => [module()],
          optional(any()) => any()
        }

  @doc """
  Returns `true` when the rule's `type` equals `rule_type`.

  This is the first, cheap gate: a check only considers rules declared for it.
  """
  @spec rule_matches_type?(map(), atom()) :: boolean()
  def rule_matches_type?(rule, rule_type), do: rule.type == rule_type

  @doc """
  Returns `true` when `rule` selects the file described by `facts`.

  Selection is by `paths`, then module `pattern`, then `uses_module`; a rule
  with none of those selectors returns `false` (deny by default).
  """
  #
  # Clause precedence (in `selector/1`) is deliberate: `paths` first, then
  # module `pattern`, then `uses_module`, then deny-by-default. The first clause is guarded on a
  # NON-EMPTY `paths` list (`is_list(paths) and paths != []`) so that an
  # absent/empty `paths` falls through to the `pattern`/`uses_module` selectors
  # instead of shadowing them (Gap D fix, DND-140). Previously
  # `Anchor.Config.parse_rule/1` stamped EVERY parsed rule with `paths: []`, and
  # this clause matched it (`is_list([])`) and returned `false` via
  # `Enum.any?([], …)`, so a Config-parsed `pattern`/`uses_module` rule never
  # reached its own clause. `parse_rule/1` now surfaces an absent `paths` as
  # `nil`, and this guard additionally treats an explicit `[]` as "no path
  # selector", so both channels select correctly.
  @spec rule_matches_file?(map(), facts()) :: boolean()
  def rule_matches_file?(rule, facts), do: selector(rule).(facts)

  @doc """
  The predicate `rule_matches_file?(rule, facts)` is, for any `facts`: the
  rule's selector, with its globs compiled once, when the predicate is made.

  A caller that tests one rule against many files (a check's rules over every
  file of a run, a rule's selection floor) builds it once and calls it per
  file, so no glob is compiled per file. `rule_matches_file?/2` is this
  predicate applied once: there is one selection, never two that could
  disagree.
  """
  @spec selector(map()) :: (facts() -> boolean())
  def selector(%{paths: paths, recursive: recursive}) when is_list(paths) and paths != [] do
    matches? = GlobPattern.path_matcher(paths, recursive)
    fn %{filename: filename} -> matches?.(filename) end
  end

  def selector(%{pattern: pattern}) when is_binary(pattern) do
    matches? = GlobPattern.module_pattern_matcher([pattern])
    fn %{module_names: module_names} -> Enum.any?(module_names, matches?) end
  end

  def selector(%{uses_module: uses_module}) when is_binary(uses_module) do
    module = Module.concat([uses_module])
    fn %{uses: uses} -> module in uses end
  end

  def selector(_rule), do: fn _facts -> false end
end
