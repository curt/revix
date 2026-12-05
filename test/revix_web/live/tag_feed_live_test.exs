defmodule RevixWeb.TagFeedLiveTest do
  # Changes the shared :home page size.
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.TagsFixtures

  setup do
    Application.put_env(:revix, :home, activity_limit: 2)
    on_exit(fn -> Application.put_env(:revix, :home, activity_limit: 50) end)

    author = person_fixture()
    tag = tag_fixture(%{author_uri: author.uri, name: "Hiking"})

    for day <- 1..3 do
      checkin =
        checkin_fixture(%{
          author_uri: author.uri,
          starts_at_utc: DateTime.new!(Date.new!(2026, 1, day), ~T[12:00:00])
        })

      entry_tag_fixture(checkin, tag)
    end

    %{tag: tag, path: "/tags/#{tag.id}/hiking"}
  end

  defp entry_count(html),
    do:
      html |> LazyHTML.from_document() |> LazyHTML.query("#tag-entries .h-entry") |> Enum.count()

  test "signed-out visitors see a capped list with no infinite scroll", %{conn: conn, path: path} do
    html = conn |> get(path) |> html_response(200)
    assert entry_count(html) == 2
    refute html =~ "activity-feed-sentinel"
  end

  test "signed-in people load more as they scroll", %{path: path} do
    conn = log_in_person(build_conn(), person_fixture())
    {:ok, view, html} = live(conn, path)

    assert entry_count(html) == 2
    assert has_element?(view, "#activity-feed-sentinel")

    html = render_hook(view, "load_more", %{})

    assert entry_count(html) == 3
    refute has_element?(view, "#activity-feed-sentinel")
  end

  test "a tag gone by the time the page connects sends you home", %{conn: conn} do
    conn = log_in_person(conn, person_fixture())
    session = %{"tag_id" => Revix.Ecto.Base58Id.autogenerate()}

    assert {:error, {:live_redirect, %{to: "/"}}} =
             live_isolated(conn, RevixWeb.TagFeedLive, session: session)
  end
end
