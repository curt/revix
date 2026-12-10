defmodule RevixWeb.RemoteFetchLiveTest do
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.EntriesFixtures
  import Revix.PeopleFixtures

  alias Revix.Entries.Entry
  alias Revix.FederationFixtures
  alias Revix.People
  alias Revix.Repo

  @actor_uri "https://remote.example.com/users/alice"
  @note_uri "https://remote.example.com/users/alice/statuses/9"

  defp log_in_owner(conn) do
    person = person_fixture()
    {:ok, _} = People.set_person_role(person, :owner)
    log_in_person(conn, People.get_person!(person.id))
  end

  defp note(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => @note_uri,
        "type" => "Note",
        "attributedTo" => @actor_uri,
        "content" => "<p>Fetched words</p>",
        "published" => "2026-12-01T10:00:00Z",
        "to" => ["https://www.w3.org/ns/activitystreams#Public"]
      },
      overrides
    )
  end

  defp stub_remote(object) do
    Req.Test.stub(:federation, fn conn ->
      case conn.request_path do
        "/users/alice" -> Req.Test.json(conn, FederationFixtures.remote_actor_map())
        "/users/alice/avatar.png" -> Plug.Conn.send_resp(conn, 404, "")
        _ -> Req.Test.json(conn, object)
      end
    end)
  end

  defp mount(conn) do
    {:ok, lv, _html} = live(conn, ~p"/fetch")
    Req.Test.allow(:federation, self(), lv.pid)
    lv
  end

  defp submit(lv, url) do
    lv |> form("#remote-fetch-form", fetch: %{url: url}) |> render_submit()
  end

  defp submit_and_wait(lv, url) do
    submit(lv, url)
    render_async(lv)
  end

  test "redirects a non-owner home", %{conn: conn} do
    conn = log_in_person(conn, person_fixture())

    assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, ~p"/fetch")
    assert flash["error"] == "You do not have permission to access this page."
  end

  test "sends a signed-out visitor to sign in", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/people/signin"}}} = live(conn, ~p"/fetch")
  end

  describe "as the owner" do
    setup %{conn: conn}, do: %{conn: log_in_owner(conn)}

    test "shows the form", %{conn: conn} do
      lv = mount(conn)
      assert has_element?(lv, "#remote-fetch-form input[type=url][name='fetch[url]']")
      assert has_element?(lv, "#remote-fetch-submit")
    end

    test "opens a fetched remote note on its page here", %{conn: conn} do
      stub_remote(note())
      lv = mount(conn)
      submit(lv, @note_uri)
      {path, _flash} = assert_redirect(lv, 1000)

      %Entry{id: id} = Repo.get_by!(Entry, uri: @note_uri)
      assert path == ~p"/notes/#{id}"
    end

    test "opens a fetched remote checkin on its page here", %{conn: conn} do
      loc = %{
        "type" => "Place",
        "id" => "https://remote.example.com/places/p9",
        "name" => "Cafe",
        "latitude" => 40.0,
        "longitude" => -105.0
      }

      stub_remote(note(%{"location" => loc, "startTime" => "2026-12-01T09:00:00Z"}))
      lv = mount(conn)
      submit(lv, @note_uri)
      {path, _flash} = assert_redirect(lv, 1000)

      %Entry{id: id, type: :checkin} = Repo.get_by!(Entry, uri: @note_uri)
      assert path == ~p"/notes/#{id}"
    end

    test "opens a local checkin on its own page", %{conn: conn} do
      checkin = checkin_fixture()
      lv = mount(conn)
      submit(lv, checkin.uri)

      assert_redirect(lv, RevixWeb.CanonicalRoutes.checkin_path(checkin.id), 1000)
    end

    test "opens a local post on its own page", %{conn: conn} do
      post = post_fixture()
      lv = mount(conn)
      submit(lv, post.uri)

      assert_redirect(lv, RevixWeb.CanonicalRoutes.post_path(post.id), 1000)
    end

    test "opens a local reply on its note page", %{conn: conn} do
      reply = comment_fixture(person_scope_fixture(), checkin_fixture())
      lv = mount(conn)
      submit(lv, reply.uri)

      assert_redirect(lv, ~p"/notes/#{reply.id}", 1000)
    end

    test "keeps the address and warns when it isn't a URL", %{conn: conn} do
      lv = mount(conn)
      html = submit_and_wait(lv, "not a url")

      assert has_element?(lv, "#remote-fetch-error", "full URL")
      assert html =~ ~s(value="not a url")
    end

    for {name, status_or_object, message} <- [
          {"a missing post", {:status, 404}, "doesn't exist"},
          {"a deleted post", {:status, 410}, "doesn't exist"},
          {"a server that requires signed fetches", {:status, 401}, "signed requests"},
          {"a forbidden fetch", {:status, 403}, "signed requests"},
          {"another server error", {:status, 500}, "HTTP 500"},
          {"a non-public post", {:object, :private}, "isn't public"},
          {"a profile URL", {:object, :actor}, "isn't a note or check-in"},
          {"a post with no author", {:object, :no_author}, "who wrote it"},
          {"a forged object", {:object, :forged}, "didn't check out"},
          {"a non-JSON answer", {:status, :html}, "ActivityPub object"},
          {"an unreachable server", {:status, :timeout}, "reach that server"}
        ] do
      @status_or_object status_or_object
      @message message

      test "warns about #{name}", %{conn: conn} do
        stub_answer(@status_or_object)
        lv = mount(conn)
        submit_and_wait(lv, @note_uri)

        assert has_element?(lv, "#remote-fetch-error", @message)
        refute Repo.get_by(Entry, uri: @note_uri)
      end
    end

    test "warns about a blocked server", %{conn: conn} do
      {:ok, _} = Revix.Blocks.create_block(%{kind: :domain, value: "remote.example.com"})
      lv = mount(conn)
      submit_and_wait(lv, @note_uri)

      assert has_element?(lv, "#remote-fetch-error", "blocked")
    end

    test "warns about a private address", %{conn: conn} do
      lv = mount(conn)
      submit_and_wait(lv, "https://internal.example/notes/1")

      assert has_element?(lv, "#remote-fetch-error", "public https")
    end

    test "warns about an unknown address on this site", %{conn: conn} do
      lv = mount(conn)
      submit_and_wait(lv, "https://#{Revix.URLs.local_host()}/notes/nope")

      assert has_element?(lv, "#remote-fetch-error", "Nothing was found")
    end

    test "replaces the warning on the next try", %{conn: conn} do
      stub_answer({:status, 404})
      lv = mount(conn)
      submit_and_wait(lv, "nope")
      assert has_element?(lv, "#remote-fetch-error", "full URL")

      submit_and_wait(lv, @note_uri)
      assert has_element?(lv, "#remote-fetch-error", "doesn't exist")
      refute has_element?(lv, "#remote-fetch-error", "full URL")
    end

    test "clears the warning as the address is edited, without fetching", %{conn: conn} do
      lv = mount(conn)
      submit_and_wait(lv, "nope")
      Req.Test.stub(:federation, fn _conn -> flunk("editing should not fetch") end)

      html =
        lv |> form("#remote-fetch-form", fetch: %{url: "https://x.example/1"}) |> render_change()

      refute has_element?(lv, "#remote-fetch-error")
      assert html =~ ~s(value="https://x.example/1")
    end

    test "focuses the address field when the page opens", %{conn: conn} do
      assert has_element?(mount(conn), "#remote-fetch-form input#fetch_url[autofocus]")
    end

    test "puts focus back in the address field after a failed fetch", %{conn: conn} do
      lv = mount(conn)
      submit_and_wait(lv, "nope")
      assert_push_event(lv, "focus-element", %{id: "fetch_url"})
    end

    test "ties the warning to the address field only while there is one", %{conn: conn} do
      lv = mount(conn)
      refute has_element?(lv, "#fetch_url[aria-invalid]")

      submit_and_wait(lv, "nope")

      assert has_element?(
               lv,
               "#fetch_url[aria-invalid=true][aria-describedby=remote-fetch-error]"
             )
    end

    test "says a fetch can take a while while it runs", %{conn: conn} do
      stub_remote(note())
      lv = mount(conn)
      refute has_element?(lv, "#remote-fetch-progress")

      assert submit(lv, @note_uri) =~ ~s(id="remote-fetch-progress")
      assert_redirect(lv, 1000)
    end

    test "says an address on this site isn't fetched", %{conn: conn} do
      checkin = checkin_fixture()
      lv = mount(conn)
      submit(lv, checkin.uri)

      {path, flash} = assert_redirect(lv, 1000)
      assert path == ~p"/checkins/#{checkin.id}"
      assert flash["info"] == "That's from this site, so there's nothing to fetch."
    end

    test "updates a remote entry saved here and says so", %{conn: conn} do
      stub_remote(note())
      {:ok, %Entry{id: id}} = Revix.Federation.RemoteEntries.fetch_entry(@note_uri)
      stub_remote(note(%{"content" => "<p>Edited words</p>"}))
      lv = mount(conn)
      submit(lv, @note_uri)

      {path, flash} = assert_redirect(lv, 1000)
      assert path == ~p"/notes/#{id}"
      assert flash["info"] == "Updated from the original."
      assert Repo.get!(Entry, id).content_html == "<p>Edited words</p>"
    end

    test "opens the saved copy when its original can't be fetched again", %{conn: conn} do
      stub_remote(note())
      {:ok, %Entry{id: id}} = Revix.Federation.RemoteEntries.fetch_entry(@note_uri)
      Req.Test.stub(:federation, &Plug.Conn.send_resp(&1, 410, ""))
      lv = mount(conn)
      submit(lv, @note_uri)

      {path, flash} = assert_redirect(lv, 1000)
      assert path == ~p"/notes/#{id}"

      assert flash["error"] ==
               "Couldn't update the copy saved here: " <>
                 RevixWeb.RemoteFetchLive.error_message({:http_error, 410})
    end

    test "says nothing extra after a fresh fetch", %{conn: conn} do
      stub_remote(note())
      lv = mount(conn)
      submit(lv, @note_uri)

      {_path, flash} = assert_redirect(lv, 1000)
      refute flash["info"]
    end
  end

  describe "error_message/1" do
    test "names an oversized answer and a redirect loop" do
      assert RevixWeb.RemoteFetchLive.error_message(:too_large) =~ "too large"
      assert RevixWeb.RemoteFetchLive.error_message(:too_many_redirects) =~ "redirects too many"
    end

    test "says a refetched post now names someone else" do
      assert RevixWeb.RemoteFetchLive.error_message(:not_owner) ==
               "That post now names a different author, so the copy here wasn't changed."
    end
  end

  defp stub_answer({:status, :html}) do
    Req.Test.stub(:federation, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("content-type", "text/html")
      |> Plug.Conn.send_resp(200, "<p>")
    end)
  end

  defp stub_answer({:status, :timeout}),
    do: Req.Test.stub(:federation, &Req.Test.transport_error(&1, :timeout))

  defp stub_answer({:status, status}),
    do: Req.Test.stub(:federation, &Plug.Conn.send_resp(&1, status, ""))

  defp stub_answer({:object, :private}), do: stub_remote(note(%{"to" => [], "cc" => []}))

  defp stub_answer({:object, :actor}),
    do: stub_remote(FederationFixtures.remote_actor_map(@note_uri))

  defp stub_answer({:object, :no_author}), do: stub_remote(Map.delete(note(), "attributedTo"))

  defp stub_answer({:object, :forged}),
    do: stub_remote(note(%{"attributedTo" => "https://other.example/users/bob"}))
end
