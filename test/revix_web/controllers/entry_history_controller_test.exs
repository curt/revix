defmodule RevixWeb.EntryHistoryControllerTest do
  use RevixWeb.ConnCase

  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.TagsFixtures

  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryRevisions
  alias Revix.Repo

  defp edit(entry, changes) do
    {:ok, entry} = entry |> Ecto.Changeset.change(changes) |> Repo.update()
    {:ok, _} = EntryRevisions.record(entry)
    entry
  end

  describe "GET /entries/:id/history" do
    test "shows each revision newest first, with what changed and a way back", %{conn: conn} do
      place = place_fixture(%{name: "Corner Café"})
      friend = person_fixture()
      {:ok, friend} = Revix.People.update_person_display_name(friend, %{display_name: "Jo"})
      checkin = checkin_fixture(%{place_uri: place.uri, content_html: "<p>First words</p>"})
      {:ok, _} = EntryRevisions.record(checkin)

      entry_tag_fixture(checkin, tag_fixture(%{name: "coffee"}))
      Repo.insert!(%EntryPerson{entry_uri: checkin.uri, person_uri: friend.uri})
      edit(checkin, content_html: "<p>Second words</p>")

      html = conn |> get(~p"/entries/#{checkin.id}/history") |> html_response(200)

      assert html =~ "First words"
      assert html =~ "Second words"
      assert :binary.match(html, "Second words") < :binary.match(html, "First words")
      assert html =~ "Revision 2"
      assert html =~ "Revision 1"
      assert html =~ "Changed text, tags, companions"
      assert html =~ "coffee"
      assert html =~ "Jo"
      assert html =~ "Corner Café"
      assert html =~ ~s(href="#{checkin.url}")
    end

    test "shows a post's title per revision", %{conn: conn} do
      post = post_fixture(%{name: "Old title"})
      {:ok, _} = EntryRevisions.record(post)
      edit(post, name: "New title")

      html = conn |> get(~p"/entries/#{post.id}/history") |> html_response(200)

      assert html =~ "Old title"
      assert html =~ "New title"
      assert html =~ "Changed title"
    end

    test "labels the first revision, names a check-in, and falls back to usernames", %{
      conn: conn
    } do
      friend = person_fixture()
      friend |> Ecto.Changeset.change(display_name: nil, username: "jo_u") |> Repo.update!()
      checkin = checkin_fixture()
      Repo.insert!(%EntryPerson{entry_uri: checkin.uri, person_uri: friend.uri})
      {:ok, _} = EntryRevisions.record(checkin)

      html = conn |> get(~p"/entries/#{checkin.id}/history") |> html_response(200)

      assert html =~ "Original"
      assert html =~ "Back to the check-in"
      assert html =~ "with jo_u"
    end

    test "shows a post's places, and no companions line without companions", %{conn: conn} do
      post = post_fixture()
      place = place_fixture(%{name: "Old Mill"})
      Repo.insert!(%Revix.EntryPlaces.EntryPlace{entry_uri: post.uri, place_uri: place.uri})
      {:ok, _} = EntryRevisions.record(post)

      html = conn |> get(~p"/entries/#{post.id}/history") |> html_response(200)

      assert html =~ "at Old Mill"
      refute html =~ "with "
    end

    test "times a check-in's revisions in its start zone, a post's in its publish zone", %{
      conn: conn
    } do
      checkin = checkin_fixture(%{starts_tz: "Asia/Tokyo", published_tz: "America/New_York"})
      {:ok, rev} = EntryRevisions.record(checkin)
      post = post_fixture(%{published_tz: "Asia/Tokyo"})
      {:ok, post_rev} = EntryRevisions.record(post)

      assert conn |> get(~p"/entries/#{checkin.id}/history") |> html_response(200) =~
               tokyo(rev.inserted_at)

      assert build_conn() |> get(~p"/entries/#{post.id}/history") |> html_response(200) =~
               tokyo(post_rev.inserted_at)
    end

    test "is 404 for an entry the viewer can't see", %{conn: conn} do
      draft = draft_post_fixture()

      Repo.insert!(%Revix.EntryRevisions.EntryRevision{
        entry_id: draft.id,
        number: 1,
        snapshot: %{}
      })

      assert conn |> get(~p"/entries/#{draft.id}/history") |> response(404)
    end

    test "is 404 for an entry without revisions", %{conn: conn} do
      assert conn |> get(~p"/entries/#{post_fixture().id}/history") |> response(404)
    end

    test "is 404 for a tombstoned entry", %{conn: conn} do
      post = post_fixture()
      {:ok, _} = EntryRevisions.record(post)
      post |> Ecto.Changeset.change(tombstoned_at: DateTime.utc_now(:second)) |> Repo.update!()

      assert conn |> get(~p"/entries/#{post.id}/history") |> response(404)
    end

    test "is 404 for an unknown or malformed id", %{conn: conn} do
      assert conn |> get(~p"/entries/AAAAAAAAAAA/history") |> response(404)
      assert conn |> get(~p"/entries/nope/history") |> response(404)
    end
  end

  describe "edited link on show pages" do
    test "a checkin links to its history only once edited", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      {:ok, _} = EntryRevisions.record(checkin)
      history = ~s(href="/entries/#{checkin.id}/history")

      refute conn |> get(checkin_path(checkin)) |> html_response(200) =~ history

      edit(checkin, content_html: "<p>Changed</p>")
      html = build_conn() |> get(checkin_path(checkin)) |> html_response(200)

      assert html =~ history
      assert html =~ "edited"
    end

    test "the edited time is in the entry's zone", %{conn: conn} do
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri, starts_tz: "Asia/Tokyo"})
      {:ok, _} = EntryRevisions.record(checkin)
      edit(checkin, content_html: "<p>Changed</p>")
      [latest | _] = EntryRevisions.list(checkin)

      assert conn |> get(checkin_path(checkin)) |> html_response(200) =~ tokyo(latest.inserted_at)

      post = post_fixture(%{published_tz: "Asia/Tokyo"})
      {:ok, _} = EntryRevisions.record(post)
      edit(post, content_html: "<p>Changed</p>")
      [latest | _] = EntryRevisions.list(post)

      assert build_conn() |> get(post_path(post)) |> html_response(200) =~
               tokyo(latest.inserted_at)
    end

    test "a post links to its history only once edited", %{conn: conn} do
      post = post_fixture(%{name: "Walk"})
      {:ok, _} = EntryRevisions.record(post)
      history = ~s(href="/entries/#{post.id}/history")

      refute conn |> get(post_path(post)) |> html_response(200) =~ history

      edit(post, content_html: "<p>Changed</p>")

      assert build_conn() |> get(post_path(post)) |> html_response(200) =~ history
    end
  end

  defp tokyo(utc),
    do: utc |> DateTime.shift_zone!("Asia/Tokyo") |> Calendar.strftime("%Y-%m-%d %H:%M JST")

  defp checkin_path(checkin),
    do: checkin |> Repo.preload(:place) |> RevixWeb.CanonicalRoutes.checkin_path()

  defp post_path(post), do: RevixWeb.CanonicalRoutes.post_path(post)
end
