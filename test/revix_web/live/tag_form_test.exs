defmodule RevixWeb.Live.TagFormTest do
  @moduledoc "Tagging from the checkin, post and trace forms."
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.EntriesFixtures
  import Revix.PlacesFixtures
  import Revix.TagsFixtures
  import Revix.TracesFixtures

  alias Revix.Entries.Entry
  alias Revix.People
  alias Revix.Repo
  alias Revix.Tags
  alias Revix.Tags.Tag

  setup :register_and_log_in_person

  defp contributor(%{person: person}) do
    People.set_person_role(person, :contributor)
    :ok
  end

  defp tag_ids(tags), do: Enum.map(tags, & &1.id)

  describe "on the checkin edit page" do
    setup [:contributor]

    setup %{person: person} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri, author_uri: person.uri})
      {:ok, view, _html} = live(build_conn_for(person), ~p"/checkins/#{checkin.id}/edit")
      %{checkin: checkin, view: view}
    end

    test "searches only the person's own tags", %{view: view, person: person} do
      tag_fixture(%{author_uri: person.uri, name: "Hiking"})
      tag_fixture(%{name: "Hiking trips"})

      render_change(view, "search_tags", %{"tag_query" => "hik"})

      assert has_element?(view, "button[phx-click=add_tag]", "Hiking")
      refute has_element?(view, "button[phx-click=add_tag]", "Hiking trips")
    end

    test "offers to create a tag no result matches", %{view: view, person: person} do
      tag_fixture(%{author_uri: person.uri, name: "Hiking"})

      render_change(view, "search_tags", %{"tag_query" => "Hiking"})
      refute has_element?(view, "[data-tag-create]")

      render_change(view, "search_tags", %{"tag_query" => "Hik"})
      assert has_element?(view, "[data-tag-create][phx-value-name=Hik]")
    end

    test "two names with no hashtag don't count as the same tag", %{person: person} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri, author_uri: person.uri})
      entry_tag_fixture(checkin, tag_fixture(%{author_uri: person.uri, name: "€"}))
      {:ok, view, _html} = live(build_conn_for(person), ~p"/checkins/#{checkin.id}/edit")

      render_change(view, "search_tags", %{"tag_query" => "©"})
      assert has_element?(view, "[data-tag-create]")
    end

    test "offers no tag whose hashtag a result already has", %{view: view, person: person} do
      tag_fixture(%{author_uri: person.uri, name: "Coffee Walks"})

      render_change(view, "search_tags", %{"tag_query" => "coffeewalks"})
      assert has_element?(view, "button[phx-click=add_tag]", "Coffee Walks")
      refute has_element?(view, "[data-tag-create]")
    end

    test "adding a tag saves it at once", %{view: view, person: person, checkin: checkin} do
      tag = tag_fixture(%{author_uri: person.uri, name: "Hiking"})

      render_change(view, "search_tags", %{"tag_query" => "hik"})
      render_click(view, "add_tag", %{"id" => tag.id})

      assert tag_ids(Tags.list_tags_for_entry(checkin)) == [tag.id]
      assert has_element?(view, "[data-tag-chip='#{tag.id}']")
      refute has_element?(view, "#tag-results")
    end

    test "adding or removing a tag re-delivers the published checkin", %{
      view: view,
      person: person,
      checkin: checkin
    } do
      tag = tag_fixture(%{author_uri: person.uri, name: "Hiking"})

      update = [
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"entry_id" => checkin.id, "activity_type" => "Update"}
      ]

      render_change(view, "search_tags", %{"tag_query" => "hik"})
      render_click(view, "add_tag", %{"id" => tag.id})
      assert [_] = all_enqueued(update)

      render_click(view, "remove_tag", %{"id" => tag.id})
      assert [_, _] = all_enqueued(update)
    end

    test "a tag change that fails re-delivers nothing", %{person: person} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri, author_uri: person.uri})
      tag = tag_fixture(%{author_uri: person.uri, name: "Hiking"})
      entry_tag_fixture(checkin, tag)
      {:ok, view, _html} = live(build_conn_for(person), ~p"/checkins/#{checkin.id}/edit")

      # Untagged elsewhere, so removing it here finds no link.
      Repo.delete_all(Revix.Tags.EntryTag)
      render_click(view, "remove_tag", %{"id" => tag.id})

      refute_enqueued(worker: Revix.Workers.DeliverEntryWorker, args: %{"entry_id" => checkin.id})
    end

    test "only a tag from the results can be added", %{view: view, checkin: checkin} do
      other = tag_fixture(%{name: "Not mine"})

      render_click(view, "add_tag", %{"id" => other.id})

      assert Tags.list_tags_for_entry(checkin) == []
    end

    test "creating a tag makes it and tags the checkin", %{
      view: view,
      checkin: checkin,
      person: person
    } do
      render_click(view, "create_tag", %{"name" => "Camino de Santiago"})

      assert [%Tag{slug: "camino-de-santiago", author_uri: author}] =
               Tags.list_tags_for_entry(checkin)

      assert author == person.uri
    end

    test "creating a tag with an existing name reuses it", %{
      view: view,
      checkin: checkin,
      person: person
    } do
      tag = tag_fixture(%{author_uri: person.uri, name: "Hiking"})

      render_click(view, "create_tag", %{"name" => "hiking"})

      assert tag_ids(Tags.list_tags_for_entry(checkin)) == [tag.id]
      assert Repo.aggregate(Tag, :count) == 1
    end

    test "removing a tag untags at once and keeps the tag", %{checkin: checkin, person: person} do
      tag = tag_fixture(%{author_uri: person.uri})
      entry_tag_fixture(checkin, tag)
      {:ok, view, _html} = live(build_conn_for(person), ~p"/checkins/#{checkin.id}/edit")
      assert has_element?(view, "[data-tag-chip='#{tag.id}']")

      render_click(view, "remove_tag", %{"id" => tag.id})

      assert Tags.list_tags_for_entry(checkin) == []
      assert Repo.get(Tag, tag.id)
      refute has_element?(view, "[data-tag-chip='#{tag.id}']")
    end

    test "a name with no letters or digits makes no tag", %{view: view, checkin: checkin} do
      render_click(view, "create_tag", %{"name" => "!!!"})

      assert Tags.list_tags_for_entry(checkin) == []
      assert Repo.aggregate(Tag, :count) == 0
    end

    test "removing a tag that isn't on the checkin changes nothing", %{
      view: view,
      checkin: checkin,
      person: person
    } do
      kept = tag_fixture(%{author_uri: person.uri})
      entry_tag_fixture(checkin, kept)

      render_click(view, "remove_tag", %{"id" => tag_fixture(%{author_uri: person.uri}).id})

      assert tag_ids(Tags.list_tags_for_entry(checkin)) == [kept.id]
    end

    test "typing in the search box searches", %{view: view, person: person} do
      tag_fixture(%{author_uri: person.uri, name: "Hiking"})

      view |> element("form #tag-search") |> render_change(%{"tag_query" => "hik"})

      assert has_element?(view, "button[phx-click=add_tag]", "Hiking")
    end

    test "says tag changes save right away", %{view: view} do
      assert has_element?(view, "[data-tags-save-now]")
    end
  end

  describe "for people who aren't contributors" do
    test "the section is hidden and the events do nothing", %{conn: conn, person: person} do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri, author_uri: person.uri})
      {:ok, view, _html} = live(conn, ~p"/checkins/#{checkin.id}/edit")

      refute has_element?(view, "#tags-section")
      render_click(view, "create_tag", %{"name" => "Hiking"})
      assert Repo.aggregate(Tag, :count) == 0
    end
  end

  describe "on new entries" do
    setup [:contributor]

    test "a new post keeps chosen tags until it is saved", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)
      {:ok, view, _html} = live(conn, ~p"/posts/new")

      render_click(view, "create_tag", %{"name" => "Hiking"})
      assert has_element?(view, "[data-tag-chip]", "Hiking")
      assert Repo.aggregate(Revix.Tags.EntryTag, :count) == 0

      render_submit(view, "submit", %{"post" => %{"content" => "Draft"}, "action" => "draft"})

      [post] = Repo.all(Entry)
      assert [%Tag{name: "Hiking"}] = Tags.list_tags_for_entry(post)
    end

    test "creating a chosen tag again lists it once", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)
      {:ok, view, _html} = live(conn, ~p"/posts/new")

      render_click(view, "create_tag", %{"name" => "Hiking"})
      render_click(view, "create_tag", %{"name" => "hiking"})

      assert view
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("[data-tag-chip]")
             |> Enum.count() == 1
    end

    test "a removed draft tag is not attached", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)
      {:ok, view, _html} = live(conn, ~p"/posts/new")

      render_click(view, "create_tag", %{"name" => "Hiking"})
      [tag] = Repo.all(Tag)
      render_click(view, "remove_tag", %{"id" => tag.id})
      render_submit(view, "submit", %{"post" => %{"content" => "Draft"}, "action" => "draft"})

      [post] = Repo.all(Entry)
      assert Tags.list_tags_for_entry(post) == []
    end

    test "a place-first checkin attaches its tags", %{conn: conn} do
      place = place_fixture()
      {:ok, view, _html} = live(conn, ~p"/places/#{place.id}/checkins/new")
      render_click(view, "create_tag", %{"name" => "Coffee"})

      local =
        NaiveDateTime.utc_now(:second)
        |> NaiveDateTime.add(-5, :minute)
        |> NaiveDateTime.to_iso8601()
        |> String.slice(0, 16)

      view
      |> form("#checkin-form", checkin: %{starts_at_local: local, starts_tz: "Etc/UTC"})
      |> render_submit(%{action: "publish"})

      {:error, {:redirect, _}} = render_click(view, "confirm_publish", %{})

      [checkin] = Repo.all(Entry)
      assert [%Tag{name: "Coffee"}] = Tags.list_tags_for_entry(checkin)

      # Its tags go out with the Create; nothing is re-delivered.
      assert_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"activity_type" => "Create"}
      )

      refute_enqueued(
        worker: Revix.Workers.DeliverEntryWorker,
        args: %{"activity_type" => "Update"}
      )
    end

    test "the new checkin page shows the tag section", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/checkins/new")
      assert has_element?(view, "#tags-section")
    end
  end

  describe "on the post edit page" do
    setup [:contributor]

    test "adds a tag at once", %{conn: conn, person: person} do
      post = post_fixture(%{author_uri: person.uri})
      {:ok, view, _html} = live(conn, ~p"/posts/#{post.id}/edit")

      render_click(view, "create_tag", %{"name" => "Essay"})

      assert [%Tag{name: "Essay"}] = Tags.list_tags_for_entry(post)
    end
  end

  describe "on the trace edit page" do
    setup [:contributor]

    test "adds and removes a tag at once", %{conn: conn, person: person} do
      trace = trace_fixture(%{author_uri: person.uri})
      {:ok, view, _html} = live(conn, ~p"/traces/#{trace.id}/edit")

      render_click(view, "create_tag", %{"name" => "Ridge walk"})
      assert [%Tag{} = tag] = Tags.list_tags_for_trace(trace)
      assert has_element?(view, "[data-tag-chip='#{tag.id}']")

      render_click(view, "remove_tag", %{"id" => tag.id})
      assert Tags.list_tags_for_trace(trace) == []
    end

    test "the search box is inside a form, so typing reaches the server", %{
      conn: conn,
      person: person
    } do
      trace = trace_fixture(%{author_uri: person.uri})
      tag_fixture(%{author_uri: person.uri, name: "Ridge walk"})
      {:ok, view, _html} = live(conn, ~p"/traces/#{trace.id}/edit")

      view |> element("form #tag-search") |> render_change(%{"tag_query" => "ridge"})

      assert has_element?(view, "button[phx-click=add_tag]", "Ridge walk")
    end
  end

  defp build_conn_for(person), do: log_in_person(Phoenix.ConnTest.build_conn(), person)
end
