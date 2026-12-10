defmodule Anchor.Check.SourceTest do
  # `Anchor.Check.Source.ast/1` reads the AST Credo parsed when it loaded the
  # file (`Credo.SourceFile.ast/1`) for a `:valid` source file, and re-parses
  # every other one. These rows pin that the AST read is the one the re-parse
  # returns, for every fixture source in the suite, for each name in the
  # special-names table as a variable, a call and an attribute, and for a file
  # whose content changes under one path; and that a file Credo could not
  # parse, or a source file Credo never loaded, takes the re-parse path as
  # before.
  #
  # Sabotage record: ../../sabotage_records/source-20261210-athena_credo_checks_faster.md
  use ExUnit.Case, async: true

  alias Anchor.Check.Source
  alias Credo.SourceFile

  @fixture_sources Path.wildcard("test/fixtures/**/*.{ex,exs}")

  @special_names "test/fixtures/special_variable_names.txt"
                 |> File.read!()
                 |> String.split()

  # The re-parse `Source.ast/1` made for every file before it read Credo's
  # table: `Credo.Code.ast/2` over the source, named by the file.
  defp reparsed(source, filename) do
    {:ok, ast} = Credo.Code.ast(source, filename)
    ast
  end

  defp special_source(name) do
    """
    defmodule S do
      @#{name} Other.Mod
      def run(#{name}), do: #{name}
      def call, do: #{name}(1, 2)
    end
    """
  end

  test "the fixture set is not empty, so the equality rows below compare something" do
    assert length(@fixture_sources) > 10
  end

  test "a valid file's AST is the one its source parses to, for every fixture source" do
    mismatches =
      for path <- @fixture_sources,
          source = File.read!(path),
          source_file = SourceFile.parse(source, path),
          source_file.status == :valid,
          Source.ast(source_file) != {:ok, reparsed(source, path)},
          do: path

    assert mismatches == []
  end

  test "a valid file's AST is the one its source parses to, for every special name" do
    rows =
      for name <- @special_names do
        source = special_source(name)
        filename = "lib/special/#{name}.ex"
        source_file = SourceFile.parse(source, filename)
        {name, source_file.status, Source.ast(source_file), Credo.Code.ast(source, filename)}
      end

    valid = for {name, :valid, ast, {:ok, _} = reparsed} <- rows, do: {name, ast, reparsed}

    assert length(valid) > 20
    assert for({name, ast, reparsed} <- valid, ast != reparsed, do: name) == []
  end

  test "two contents under one path give each its own AST: the read is keyed by content" do
    first = SourceFile.parse("defmodule First do\n  def a, do: 1\nend\n", "lib/same.ex")
    second = SourceFile.parse("defmodule Second do\n  def b, do: 2\nend\n", "lib/same.ex")

    assert {:ok, first_ast} = Source.ast(first)
    assert {:ok, second_ast} = Source.ast(second)

    assert first_ast == reparsed("defmodule First do\n  def a, do: 1\nend\n", "lib/same.ex")
    assert second_ast == reparsed("defmodule Second do\n  def b, do: 2\nend\n", "lib/same.ex")
    refute first_ast == second_ast
  end

  # The read is Credo's table, not a parse: with the table's source entry for
  # one content replaced (through Credo's own service, for a content only this
  # test has), the AST read is still the one Credo parsed at load. A re-parse
  # would read the replaced source. The entry is put back after.
  test "a valid file's AST comes from Credo's table, not from a fresh parse" do
    source = "defmodule CachedOnly#{System.unique_integer([:positive])} do\nend\n"
    source_file = SourceFile.parse(source, "lib/cached_only.ex")

    Credo.Service.SourceFileSource.put(source_file, "defmodule Replaced do\nend\n")
    on_exit(fn -> Credo.Service.SourceFileSource.put(source_file, source) end)

    assert Source.ast(source_file) == {:ok, reparsed(source, "lib/cached_only.ex")}
  end

  # A source file not marked valid (built by hand, or copied with another
  # status) is parsed from its source, as before: same AST.
  test "a parseable source file not marked valid is re-parsed to the same AST" do
    source = "defmodule NotMarked do\n  def a, do: 1\nend\n"
    source_file = %{SourceFile.parse(source, "lib/not_marked.ex") | status: nil}

    assert Source.ast(source_file) == {:ok, reparsed(source, "lib/not_marked.ex")}
  end

  test "a file Credo could not parse is an error with the parser's line and message" do
    broken = SourceFile.parse("defmodule Broken do\n  def go(\nend\n", "lib/broken.ex")

    assert broken.status == :invalid
    assert {:error, {line, message}} = Source.ast(broken)
    assert is_integer(line)
    assert message =~ "end"
  end

  test "an empty valid file is its parsed AST, never an error and never a missing AST" do
    empty = SourceFile.parse("", "lib/empty.ex")

    assert empty.status == :valid
    assert Source.ast(empty) == {:ok, reparsed("", "lib/empty.ex")}
  end

  # A `:valid` source file Credo never loaded has no entry in its table. It
  # fails as loudly as the re-parse fails for it (neither has the source), and
  # never reads as a file with no AST.
  test "a valid source file Credo never loaded raises, as the re-parse does" do
    unloaded = %SourceFile{filename: "lib/unloaded.ex", hash: "not-loaded", status: :valid}
    reparse_only = %SourceFile{filename: "lib/unloaded.ex", hash: "not-loaded", status: nil}

    assert_raise RuntimeError, ~r/lib\/unloaded\.ex/, fn -> Source.ast(unloaded) end
    assert_raise RuntimeError, ~r/lib\/unloaded\.ex/, fn -> Source.ast(reparse_only) end
  end
end
