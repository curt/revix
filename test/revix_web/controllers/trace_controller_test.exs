defmodule RevixWeb.TraceControllerTest do
  use RevixWeb.ConnCase

  import Revix.EntriesFixtures
  import Revix.PlacesFixtures
  import Revix.TracesFixtures

  alias Revix.People

  defp map_traces(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("[data-traces]")
    |> LazyHTML.attribute("data-traces")
    |> then(fn [json] -> Jason.decode!(json) end)
  end

  defp gpx_url(trace) do
    {:ok, stored} = Revix.Traces.get_trace(trace.id)
    Revix.Uploaders.Gpx.public_url(stored, :file)
  end

  defp named_person(name) do
    Revix.PeopleFixtures.person_fixture()
    |> Ecto.Changeset.change(display_name: name)
    |> Revix.Repo.update!()
  end

  defp avatar_alts(html, selector) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector <> " img")
    |> LazyHTML.attribute("alt")
  end

  describe "GET /traces" do
    test "shows each trace's author avatar", %{conn: conn} do
      author = named_person("Ada Walker")
      trace = trace_fixture(%{author_uri: author.uri})

      html = conn |> get(~p"/traces") |> html_response(200)

      assert avatar_alts(html, ~s(a[href="/traces/#{trace.id}"])) == ["Ada Walker"]
    end

    test "lists traces newest first with their date and distance", %{conn: conn} do
      older =
        trace_fixture(%{
          name: "Older Walk",
          starts_at_utc: ~U[2026-01-01 15:00:00Z],
          starts_at_local: ~N[2026-01-01 08:00:00]
        })

      newer =
        trace_fixture(%{
          name: "Newer Walk",
          distance_meters: 12_345.0,
          starts_at_local: ~N[2026-05-08 08:00:00]
        })

      html = conn |> get(~p"/traces") |> html_response(200)

      assert html =~ ~s(href="/traces/#{older.id}")
      assert html =~ ~s(href="/traces/#{newer.id}")
      assert html =~ "2026-05-08"
      assert html =~ "12.3 km"
      assert :binary.match(html, "Newer Walk") < :binary.match(html, "Older Walk")
    end

    test "says so when there are none, with no map", %{conn: conn} do
      html = conn |> get(~p"/traces") |> html_response(200)
      assert html =~ "No traces yet"
      refute html =~ ~s(id="map")
    end

    test "has a map of the traces' waypoints", %{conn: conn} do
      trace_fixture()
      assert conn |> get(~p"/traces") |> html_response(200) =~ ~s(id="map")
    end

    test "returns every trace's waypoints as GeoJSON, each linking to its trace", %{conn: conn} do
      loop = trace_fixture(%{name: "Mesa Loop", starts_at_utc: ~U[2026-05-08 14:00:00Z]})
      older = trace_fixture(%{name: "Ridge Walk", starts_at_utc: ~U[2026-01-01 15:00:00Z]})
      waypoint_fixture(loop, %{name: "Lunch", kind: :stop, position: 1, lat_lon: {40.1, -105.2}})
      waypoint_fixture(loop, %{name: nil, kind: :start, position: 0, lat_lon: {40.0, -105.0}})
      waypoint_fixture(older, %{name: "Gate", kind: :marked, lat_lon: {39.5, -105.5}})

      response = conn |> get("/traces?_format=geo") |> json_response(200)

      assert %{"type" => "FeatureCollection", "features" => features} = response

      assert Enum.map(features, & &1["properties"]) == [
               %{"name" => "Start", "url" => "/traces/#{loop.id}", "link_text" => "Mesa Loop"},
               %{"name" => "Lunch", "url" => "/traces/#{loop.id}", "link_text" => "Mesa Loop"},
               %{"name" => "Gate", "url" => "/traces/#{older.id}", "link_text" => "Ridge Walk"}
             ]

      assert Enum.map(features, & &1["geometry"]["coordinates"]) == [
               [-105.0, 40.0],
               [-105.2, 40.1],
               [-105.5, 39.5]
             ]
    end

    test "offers an upload link only to contributors and owners", %{conn: conn} do
      refute conn |> get(~p"/traces") |> html_response(200) =~ ~s(href="/traces/new")

      %{conn: conn, person: person} = register_and_log_in_person(%{conn: conn})
      refute conn |> get(~p"/traces") |> html_response(200) =~ ~s(href="/traces/new")

      People.set_person_role(person, :contributor)
      assert conn |> get(~p"/traces") |> html_response(200) =~ ~s(href="/traces/new")
    end
  end

  describe "GET /traces metadata" do
    test "has a canonical link, meta description, and Open Graph tags", %{conn: conn} do
      html = conn |> get(~p"/traces") |> html_response(200) |> LazyHTML.from_document()
      url = RevixWeb.CanonicalRoutes.traces_index_url()

      assert html |> LazyHTML.query(~s(link[rel="canonical"])) |> LazyHTML.attribute("href") == [
               url
             ]

      assert meta_content(html, ~s(meta[property="og:url"])) == [url]
      assert meta_content(html, ~s(meta[property="og:title"])) == ["Traces"]
      assert [description] = meta_content(html, ~s(meta[name="description"]))
      assert description =~ "GPS traces recorded on"
      assert meta_content(html, ~s(meta[name="twitter:card"])) == ["summary"]
    end
  end

  describe "GET /traces/:id metadata" do
    test "has a canonical link, meta description, and Open Graph tags", %{conn: conn} do
      trace = trace_fixture(%{name: "Flagstaff loop"})

      html =
        conn |> get(~p"/traces/#{trace.id}") |> html_response(200) |> LazyHTML.from_document()

      url = RevixWeb.CanonicalRoutes.trace_url(trace)

      assert html |> LazyHTML.query(~s(link[rel="canonical"])) |> LazyHTML.attribute("href") == [
               url
             ]

      assert meta_content(html, ~s(meta[property="og:url"])) == [url]
      assert meta_content(html, ~s(meta[property="og:title"])) == ["Flagstaff loop"]
      assert [description] = meta_content(html, ~s(meta[name="description"]))
      assert description =~ ~r/^A .+ trace recorded/
      assert meta_content(html, ~s(meta[property="og:description"])) == [description]
    end
  end

  defp meta_content(html, selector),
    do: html |> LazyHTML.query(selector) |> LazyHTML.attribute("content")

  describe "the site menu" do
    test "links to traces for everyone and to uploading for contributors", %{conn: conn} do
      html = conn |> get(~p"/") |> html_response(200)
      assert html =~ ~s(href="/traces">Traces)
      refute html =~ ~s(href="/traces/new")

      %{conn: conn, person: person} = register_and_log_in_person(%{conn: conn})
      refute conn |> get(~p"/") |> html_response(200) =~ ~s(href="/traces/new")

      People.set_person_role(person, :contributor)
      assert conn |> get(~p"/") |> html_response(200) =~ ~s(href="/traces/new">Upload Trace)
    end
  end

  describe "GET /traces/:id" do
    test "has a byline with the author and the trace's end time", %{conn: conn} do
      author = named_person("Ada Walker")

      trace =
        trace_fixture(%{
          author_uri: author.uri,
          starts_at_utc: ~U[2026-05-08 04:00:00Z],
          starts_at_local: ~N[2026-05-07 22:00:00],
          ends_at_utc: ~U[2026-05-08 17:30:00Z],
          ends_at_local: ~N[2026-05-08 11:30:00],
          ends_tz: "America/Denver"
        })

      html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)
      doc = LazyHTML.from_document(html)

      assert doc |> LazyHTML.query("#byline .p-author a.u-url") |> LazyHTML.attribute("href") ==
               [author.url]

      assert doc |> LazyHTML.query("#byline .p-author") |> LazyHTML.text() =~ "Ada Walker"
      assert doc |> LazyHTML.query("#byline") |> LazyHTML.text() =~ "recorded"
      assert avatar_alts(html, "#byline") == ["Ada Walker"]

      time = LazyHTML.query(doc, "#byline time")
      assert LazyHTML.attribute(time, "datetime") == ["2026-05-08T17:30:00Z"]
      assert LazyHTML.text(time) =~ "2026-05-08"
      refute LazyHTML.text(time) =~ "2026-05-07"
      assert LazyHTML.text(time) =~ "11:30"
    end

    test "names the author by username when they have no display name", %{conn: conn} do
      author =
        Revix.PeopleFixtures.person_fixture()
        |> Ecto.Changeset.change(display_name: nil, username: "adawalks")
        |> Revix.Repo.update!()

      trace = trace_fixture(%{author_uri: author.uri})

      html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)

      assert html
             |> LazyHTML.from_document()
             |> LazyHTML.query("#byline .p-author")
             |> LazyHTML.text() =~
               "adawalks"
    end

    test "still has a byline when the author is gone", %{conn: conn} do
      trace = trace_fixture(%{author_uri: "https://gone.example/people/nobody"})

      html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)
      doc = LazyHTML.from_document(html)

      assert doc |> LazyHTML.query("#byline .p-author") |> Enum.to_list() == []
      assert doc |> LazyHTML.query("#byline") |> LazyHTML.text() =~ "recorded"
    end

    test "shows the trace, its waypoints, places, and posts", %{conn: conn} do
      place = place_fixture(%{name: "Summit Cafe"})
      trace = trace_fixture(%{name: "Mesa Loop", distance_meters: 850.0})
      start = waypoint_fixture(trace, %{name: "Start", kind: :start, position: 0})

      stop =
        waypoint_fixture(trace, %{name: "Stop", kind: :stop, position: 1, place_uri: place.uri})

      post = post_fixture(%{name: "A Good Walk"})
      draft = draft_post_fixture(%{name: "Unfinished Walk"})
      entry_trace_fixture(post, trace)
      entry_trace_fixture(draft, trace)

      html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)

      assert html =~ "Mesa Loop"
      assert html =~ "850 m"
      assert html =~ "Start"
      assert html =~ ~s(href="#{place.url}")
      assert html =~ "Summit Cafe"
      assert html =~ "A Good Walk"
      refute html =~ "Unfinished Walk"

      assert map_traces(html) == [
               %{
                 "url" => gpx_url(trace),
                 "timezone" => "America/Denver",
                 "waypoints" => [
                   %{"id" => start.id, "place" => nil},
                   %{"id" => stop.id, "place" => place.url}
                 ]
               }
             ]

      assert html =~ ~s(href="#{gpx_url(trace)}")
    end

    test "lists waypoints in time order, untimed ones last", %{conn: conn} do
      trace = trace_fixture()

      for {name, position, time} <- [
            {"Undated Spot", 0, nil},
            {"Second", 1, ~U[2026-05-01 00:10:00Z]},
            {"First", 2, ~U[2026-04-30 23:50:00Z]},
            {"Tied Later", 3, ~U[2026-05-01 00:30:00Z]},
            {"Tied Earlier", 4, ~U[2026-05-01 00:30:00Z]}
          ],
          do: waypoint_fixture(trace, %{name: name, position: position, time_utc: time})

      html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)
      [list] = Regex.run(~r/<div[^>]*id="waypoints".*?<\/ul>/s, html)

      names =
        Regex.scan(~r/<span class="font-medium">([^<]+)<\/span>/, list, capture: :all_but_first)

      assert List.flatten(names) == [
               "First",
               "Second",
               "Tied Later",
               "Tied Earlier",
               "Undated Spot"
             ]
    end

    test "names unnamed waypoints after their kind", %{conn: conn} do
      trace = trace_fixture()

      for {kind, position} <- Enum.with_index([:start, :stop, :marked, :end]),
          do: waypoint_fixture(trace, %{name: nil, kind: kind, position: position})

      html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)

      labels =
        Regex.scan(~r/<span class="font-medium">(\w+)<\/span>/, html, capture: :all_but_first)

      assert List.flatten(labels) == ["Start", "Stop", "Waypoint", "End"]
    end

    test "shows a recording gap with when it began and ended", %{conn: conn} do
      trace = trace_fixture(%{starts_tz: "America/Denver"})

      waypoint_fixture(trace, %{
        kind: :gap,
        name: nil,
        time_utc: ~U[2026-05-08 14:23:20Z],
        end_time_utc: ~U[2026-05-08 15:20:56Z]
      })

      html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)
      [list] = Regex.run(~r/<div[^>]*id="waypoints".*?<\/ul>/s, html)

      assert list =~ ~s(<span class="font-medium">Recording gap</span>)

      assert list |> String.replace(~r/<[^>]+>/, "") |> String.replace(~r/\s+/, " ") =~
               "08:23 MDT – 09:20 MDT"
    end

    test "dates a recording gap's end when it falls on another day", %{conn: conn} do
      trace = trace_fixture(%{starts_tz: "America/Denver"})

      waypoint_fixture(trace, %{
        kind: :gap,
        name: nil,
        time_utc: ~U[2026-05-08 05:50:00Z],
        end_time_utc: ~U[2026-05-08 06:40:00Z]
      })

      html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)
      [list] = Regex.run(~r/<div[^>]*id="waypoints".*?<\/ul>/s, html)

      assert list |> String.replace(~r/<[^>]+>/, "") |> String.replace(~r/\s+/, " ") =~
               "23:50 MDT – 2026-05-08 00:40 MDT"
    end

    test "offers Reprocess GPX only to the author while a contributor", %{conn: conn} do
      author = Revix.PeopleFixtures.person_fixture()
      trace = trace_fixture(%{author_uri: author.uri})
      reprocess = ~s(action="/traces/#{trace.id}/reprocess")
      button = ~r/href="\/traces\/#{trace.id}\/reprocess"[^>]*data-method="post"/

      refute conn |> get(~p"/traces/#{trace.id}") |> html_response(200) =~ button

      author_conn = log_in_person(conn, author)
      refute author_conn |> get(~p"/traces/#{trace.id}") |> html_response(200) =~ button

      People.set_person_role(author, :contributor)
      html = author_conn |> get(~p"/traces/#{trace.id}") |> html_response(200)
      assert html =~ button
      assert html =~ "Reprocess GPX"
      refute html =~ reprocess
    end

    test "offers a slider along the trace, in its time zone", %{conn: conn} do
      trace = trace_fixture(%{starts_tz: "America/Denver"})

      html = conn |> get(~p"/traces/#{trace.id}") |> html_response(200)

      assert html =~ ~r/<input[^>]*id="trace-slider"[^>]*>/
      [slider] = Regex.run(~r/<input[^>]*id="trace-slider"[^>]*>/, html)
      assert slider =~ ~s(type="range")
      assert slider =~ ~s(max="1000")
      assert slider =~ ~s(data-timezone="America/Denver")
      assert slider =~ "disabled"
      assert html =~ ~s(<label for="trace-slider")
      assert html =~ ~r/<p[^>]*id="trace-position"[^>]*aria-live="polite"/
    end

    test "shows the edit link only to the author while a contributor", %{conn: conn} do
      author = Revix.PeopleFixtures.person_fixture()
      trace = trace_fixture(%{author_uri: author.uri})
      edit = ~s(href="/traces/#{trace.id}/edit")

      refute conn |> get(~p"/traces/#{trace.id}") |> html_response(200) =~ edit

      author_conn = log_in_person(conn, author)
      refute author_conn |> get(~p"/traces/#{trace.id}") |> html_response(200) =~ edit

      People.set_person_role(author, :contributor)
      assert author_conn |> get(~p"/traces/#{trace.id}") |> html_response(200) =~ edit

      owner = Revix.PeopleFixtures.person_fixture()
      People.set_person_role(owner, :owner)

      refute conn |> log_in_person(owner) |> get(~p"/traces/#{trace.id}") |> html_response(200) =~
               edit
    end

    test "is not found for an unknown trace", %{conn: conn} do
      assert get(conn, ~p"/traces/#{Revix.Ecto.Base58Id.autogenerate()}").status == 404
    end

    test "returns the linked places as GeoJSON", %{conn: conn} do
      place = place_fixture(%{name: "Summit Cafe"})
      trace = trace_fixture()
      waypoint_fixture(trace, %{place_uri: place.uri})
      waypoint_fixture(trace, %{place_uri: place.uri, position: 1})
      waypoint_fixture(trace, %{position: 2})

      response = conn |> get("/traces/#{trace.id}?_format=geo") |> json_response(200)

      assert response["type"] == "FeatureCollection"

      assert [%{"properties" => %{"name" => "Summit Cafe", "url" => url, "focus" => true}}] =
               response["features"]

      assert url == place.url
    end
  end

  describe "POST /traces/:id/reprocess" do
    setup %{conn: conn} do
      author = Revix.PeopleFixtures.person_fixture()
      People.set_person_role(author, :contributor)
      scope = Revix.People.Scope.for_person(Revix.Repo.get!(Revix.People.Person, author.id))

      {:ok, trace} =
        Revix.Traces.create_trace(scope, gpx_upload("gap.gpx", gap_gpx_path()), %{})

      on_exit(fn -> remove_trace_files(trace) end)
      %{conn: conn, author: author, trace: trace}
    end

    defp gap_count(trace) do
      {:ok, trace} = Revix.Traces.get_trace(trace.id)
      Enum.count(trace.waypoints, &(&1.kind == :gap))
    end

    test "reprocesses the author's trace and returns to it", %{
      conn: conn,
      author: author,
      trace: trace
    } do
      conn = conn |> log_in_person(author) |> post(~p"/traces/#{trace.id}/reprocess")

      assert redirected_to(conn) == ~p"/traces/#{trace.id}"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Trace reprocessed."
      assert gap_count(trace) == 1
    end

    test "says so when the original GPX can't be read", %{
      conn: conn,
      author: author,
      trace: trace
    } do
      File.rm!(Path.join(["priv/waffle/public/uploads/traces", trace.id, "raw.gpx"]))

      conn = conn |> log_in_person(author) |> post(~p"/traces/#{trace.id}/reprocess")

      assert redirected_to(conn) == ~p"/traces/#{trace.id}"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Couldn't reprocess the GPX."
    end

    test "is forbidden to anyone but the author", %{conn: conn, trace: trace} do
      other = Revix.PeopleFixtures.person_fixture()
      People.set_person_role(other, :owner)

      assert conn
             |> log_in_person(other)
             |> post(~p"/traces/#{trace.id}/reprocess")
             |> Map.get(:status) ==
               403
    end

    test "sends a signed-out visitor to log in", %{conn: conn, trace: trace} do
      assert conn |> post(~p"/traces/#{trace.id}/reprocess") |> redirected_to() ==
               ~p"/people/signin"
    end

    test "is not found for an unknown trace", %{conn: conn, author: author} do
      id = Revix.Ecto.Base58Id.autogenerate()

      assert conn
             |> log_in_person(author)
             |> post(~p"/traces/#{id}/reprocess")
             |> Map.get(:status) ==
               404
    end
  end
end
