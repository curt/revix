# MUTATE_TESTS="test/a_test.exs test/b_test.exs" limits runs to those files, which
# skips the slow whole-suite baseline. Other tests may still kill a survivor.
setup = ["ecto.create --quiet", "ecto.migrate --quiet"]

test_alias =
  case String.split(System.get_env("MUTATE_TESTS", "")) do
    [] ->
      setup ++ ["test"]

    files ->
      setup ++ ["test --exclude test" <> Enum.map_join(files, &" --include location:#{&1}")]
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
