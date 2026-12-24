# MUTATE_TESTS="test/a_test.exs test/b" limits runs to those files and folders, which
# skips the slow whole-suite baseline. Other tests may still kill a survivor.
setup = ["ecto.create --quiet", "ecto.migrate --quiet"]

# `location:` matches exact files only, and a run that matches none still passes.
test_files = fn path ->
  [file | _line] = String.split(path, ":")

  files =
    if File.dir?(file),
      do: Path.wildcard(Path.join(file, "**/*_test.exs")),
      else: Enum.filter([path], fn _ -> File.regular?(file) end)

  if files == [], do: raise("MUTATE_TESTS: no tests at #{path}")
  files
end

test_alias =
  case String.split(System.get_env("MUTATE_TESTS", "")) do
    [] ->
      setup ++ ["test"]

    files ->
      locations =
        files |> Enum.flat_map(test_files) |> Enum.map_join(&" --include location:#{&1}")

      setup ++ ["test --exclude test" <> locations]
  end

[
  mutators:
    [:builtins, {Mutare.Ecto, repo: Revix.Repo}] ++
      Mutare.Plug.all() ++
      Mutare.Phoenix.all() ++
      Mutare.Phoenix.LiveView.all() ++
      Mutare.Oban.all() ++
      Mutare.Swoosh.all(),
  extensions: [Mutare.Phoenix, Mutare.Gettext],
  exclude: ["lib/revix_web/maintenance/**"],
  test_alias: test_alias,
  # Each worker gets its own database: revix_test1..4.
  partition_env: "MIX_TEST_PARTITION",
  workers: 4
]
