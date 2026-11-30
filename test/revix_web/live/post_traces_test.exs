defmodule RevixWeb.PostTracesTest do
  @moduledoc "Traces on the post forms: choosing the author's traces and uploading new ones."
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.EntriesFixtures
  import Revix.TracesFixtures

  alias Revix.Entries.Entry
  alias Revix.People
  alias Revix.Repo
  alias Revix.Traces
  alias Revix.Traces.{EntryTrace, Trace}

  defp upload_gpx(view, name, path \\ walk_gpx_path(), form \\ "#post-form") do
    view
    |> file_input(form, :gpx, [
      %{name: name, content: File.read!(path), type: "application/gpx+xml"}
    ])
    |> render_upload(name)
  end

  defp attached(entry_id) do
    entry_id |> Traces.list_traces_for_entry() |> Enum.map(& &1.id)
  end

  describe "new post" do
    setup [:register_and_log_in_person, :cleanup_stored_traces]

    setup %{person: person} do
      People.set_person_role(person, :owner)

      %{
        mine: trace_fixture(%{author_uri: person.uri, name: "My Morning Walk"}),
        theirs: trace_fixture(%{name: "Someone Else's Walk"})
      }
    end

    test "offers only the author's own traces", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/posts/new")

      assert has_element?(view, "#trace-options button", "My Morning Walk")
      refute has_element?(view, "#trace-options", "Someone Else")
    end

    test "attaches chosen traces in order when the post is saved", %{
      conn: conn,
      person: person,
      mine: mine
    } do
      second = trace_fixture(%{author_uri: person.uri, name: "Evening Walk"})
      {:ok, view, _html} = live(conn, ~p"/posts/new")

      view |> element("#trace-options button", "Evening Walk") |> render_click()
      view |> element("#trace-options button", "My Morning Walk") |> render_click()
      assert has_element?(view, "#selected-traces", "Evening Walk")
      refute has_element?(view, "#trace-options button", "Evening Walk")

      view |> form("#post-form", post: %{content: "Two walks"}) |> render_submit()

      post = Repo.get_by!(Entry, author_uri: person.uri)
      assert attached(post.id) == [second.id, mine.id]
    end

    test "can take a chosen trace back off", %{conn: conn, person: person, mine: mine} do
      {:ok, view, _html} = live(conn, ~p"/posts/new")

      view |> element("#trace-options button", "My Morning Walk") |> render_click()
      view |> element("#selected-traces button[phx-value-id='#{mine.id}']") |> render_click()
      refute has_element?(view, "#selected-traces", "My Morning Walk")

      view |> form("#post-form", post: %{content: "No walk"}) |> render_submit()

      assert attached(Repo.get_by!(Entry, author_uri: person.uri).id) == []
    end

    test "adds a trace only once", %{conn: conn, mine: mine} do
      {:ok, view, _html} = live(conn, ~p"/posts/new")

      render_click(view, "add_trace", %{"id" => mine.id})
      render_click(view, "add_trace", %{"id" => mine.id})

      assert view
             |> element("#selected-traces")
             |> render()
             |> String.split(~s(phx-value-id="#{mine.id}"))
             |> length() == 2
    end

    test "ignores someone else's trace", %{conn: conn, person: person, theirs: theirs} do
      {:ok, view, _html} = live(conn, ~p"/posts/new")

      render_click(view, "add_trace", %{"id" => theirs.id})
      view |> form("#post-form", post: %{content: "Not mine"}) |> render_submit()

      assert attached(Repo.get_by!(Entry, author_uri: person.uri).id) == []
    end

    test "uploads a GPX file and attaches it after the chosen traces", %{
      conn: conn,
      person: person,
      mine: mine
    } do
      {:ok, view, _html} = live(conn, ~p"/posts/new")
      render_hook(view, "set_timezone", %{"timezone" => "America/Denver"})

      view |> element("#trace-options button", "My Morning Walk") |> render_click()
      upload_gpx(view, "walk.gpx")
      view |> form("#post-form", post: %{content: "Walked"}) |> render_submit()

      post = Repo.get_by!(Entry, author_uri: person.uri)
      assert [first, uploaded_id] = attached(post.id)
      assert first == mine.id

      assert %Trace{name: "Walk with stops", author_uri: author_uri, starts_tz: "America/Denver"} =
               Repo.get!(Trace, uploaded_id)

      assert author_uri == person.uri
    end

    test "saves the post but says so when a GPX file can't be read", %{conn: conn, person: person} do
      {:ok, view, _html} = live(conn, ~p"/posts/new")
      upload_gpx(view, "photo.gpx", Path.expand("../../support/fixtures/test.jpg", __DIR__))

      view |> form("#post-form", post: %{content: "Bad file"}) |> render_submit()

      assert %{"error" => error} = assert_redirect(view) |> elem(1)
      assert error =~ "photo.gpx"
      assert attached(Repo.get_by!(Entry, author_uri: person.uri).id) == []
    end

    test "ignores removing a trace that is not on the post", %{conn: conn, mine: mine} do
      {:ok, view, _html} = live(conn, ~p"/posts/new")
      view |> element("#trace-options button", "My Morning Walk") |> render_click()

      render_click(view, "remove_trace", %{"id" => Revix.Ecto.Base58Id.autogenerate()})

      assert has_element?(view, "#selected-traces button[phx-value-id='#{mine.id}']")
    end

    test "explains a file that is not GPX before upload", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/posts/new")

      view
      |> file_input("#post-form", :gpx, [
        %{name: "notes.txt", content: "hello", type: "text/plain"}
      ])
      |> render_upload("notes.txt")

      assert render(view) =~ "Only GPX files can be uploaded"
    end

    test "can cancel a chosen GPX file", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/posts/new")
      upload_gpx(view, "walk.gpx")

      view |> element("#gpx-entries button[phx-click=cancel_trace_upload]") |> render_click()

      refute has_element?(view, "#gpx-entries li")
    end
  end

  describe "editing a post as a contributor" do
    setup [:register_and_log_in_person, :cleanup_stored_traces]

    setup %{person: person} do
      People.set_person_role(person, :contributor)
      post = post_fixture(%{author_uri: person.uri})
      trace = trace_fixture(%{author_uri: person.uri, name: "Ridge Walk"})
      %{post: post, trace: trace}
    end

    test "says trace changes save right away", %{conn: conn, post: post} do
      {:ok, view, _html} = live(conn, ~p"/posts/#{post.id}/edit")
      assert has_element?(view, "[data-saves-immediately]", "Trace changes save right away")
    end

    test "attaches and detaches a trace at once", %{conn: conn, post: post, trace: trace} do
      {:ok, view, _html} = live(conn, ~p"/posts/#{post.id}/edit")

      view |> element("#trace-options button", "Ridge Walk") |> render_click()
      assert attached(post.id) == [trace.id]
      assert has_element?(view, "#selected-traces", "Ridge Walk")

      view |> element("#selected-traces button[phx-value-id='#{trace.id}']") |> render_click()
      assert attached(post.id) == []
      assert Repo.get(Trace, trace.id)
    end

    test "places a new trace after those already attached", %{
      conn: conn,
      post: post,
      trace: trace
    } do
      entry_trace_fixture(post, trace, 0)
      {:ok, view, _html} = live(conn, ~p"/posts/#{post.id}/edit")

      assert has_element?(view, "#selected-traces", "Ridge Walk")
      upload_gpx(view, "walk.gpx", walk_gpx_path(), "#edit-post-form")
      view |> form("#edit-post-form", post: %{content: "Updated"}) |> render_submit()

      assert [first, second] = attached(post.id)
      assert first == trace.id
      assert Repo.get!(EntryTrace, Repo.get_by!(EntryTrace, trace_id: second).id).position == 1
    end
  end

  describe "editing a post without the contributor role" do
    setup :register_and_log_in_person

    setup %{person: person} do
      %{
        post: post_fixture(%{author_uri: person.uri}),
        trace: trace_fixture(%{author_uri: person.uri, name: "Old Walk"})
      }
    end

    test "offers no traces or GPX upload", %{conn: conn, post: post} do
      {:ok, view, html} = live(conn, ~p"/posts/#{post.id}/edit")

      refute has_element?(view, "#trace-options")
      refute html =~ ~s(name="gpx")
    end

    test "ignores an attempt to attach a trace", %{conn: conn, post: post, trace: trace} do
      {:ok, view, _html} = live(conn, ~p"/posts/#{post.id}/edit")

      render_click(view, "add_trace", %{"id" => trace.id})

      assert attached(post.id) == []
    end

    test "still shows and can detach a trace already on the post", %{
      conn: conn,
      post: post,
      trace: trace
    } do
      entry_trace_fixture(post, trace)
      {:ok, view, _html} = live(conn, ~p"/posts/#{post.id}/edit")

      assert has_element?(view, "#selected-traces", "Old Walk")
      view |> element("#selected-traces button[phx-value-id='#{trace.id}']") |> render_click()

      assert attached(post.id) == []
    end
  end
end
