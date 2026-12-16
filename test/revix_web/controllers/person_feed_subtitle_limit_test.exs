defmodule RevixWeb.PersonFeedSubtitleLimitTest do
  # Changes the global person config.
  use RevixWeb.ConnCase, async: false

  import Revix.PeopleFixtures

  setup do
    original = Application.get_env(:revix, :person)
    Application.put_env(:revix, :person, Keyword.put(original, :summary_max_length, 9))
    on_exit(fn -> Application.put_env(:revix, :person, original) end)
  end

  test "the subtitle follows the configured summary limit", %{conn: conn} do
    person =
      person_fixture()
      |> Ecto.Changeset.change(summary: "alpha beta gamma delta")
      |> Revix.Repo.update!()

    body = conn |> get("/people/#{person.id}/feed.atom") |> response(200)
    [subtitle] = Regex.run(~r{<subtitle>(.*)</subtitle>}, body, capture: :all_but_first)

    assert subtitle =~ "alpha"
    refute subtitle =~ "delta"
  end
end
