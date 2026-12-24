defmodule RevixWeb.TracePagesTest do
  @moduledoc "Traces on post and place pages."
  use RevixWeb.ConnCase, async: true

  import Revix.EntriesFixtures
  import Revix.PlacesFixtures
  import Revix.TracesFixtures

  alias RevixWeb.CanonicalRoutes

  defp gpx_url(trace) do
    {:ok, stored} = Revix.Traces.get_trace(trace.id)
    Revix.Uploaders.Gpx.public_url(stored, :file)
  end

  defp map_traces(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("[data-traces]")
    |> LazyHTML.attribute("data-traces")
    |> then(fn [json] -> Jason.decode!(json) end)
  end

  defp avatar_alts(html, trace) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(~s(#traces a[href="/traces/#{trace.id}"] img))
    |> LazyHTML.attribute("alt")
  end

  defp post_page(conn, post) do
    {:ok, post} = Revix.Entries.get_local_post(post.id)
    conn |> get(CanonicalRoutes.post_path(post)) |> html_response(200)
  end

  describe "a post page" do
    test "lists the post's traces and draws them on the map", %{conn: conn} do
      post = post_fixture(%{name: "Walking Day", published_at_local: ~N[2026-05-10 12:00:00]})
      second = trace_fixture(%{name: "Afternoon Walk"})
      first = trace_fixture(%{name: "Morning Walk", starts_tz: "Europe/Paris"})
      cafe = place_fixture(%{name: "Morning Cafe"})
      linked = waypoint_fixture(first, %{position: 1, place_uri: cafe.uri})
      unlinked = waypoint_fixture(first, %{position: 0})
      entry_trace_fixture(post, second, 1)
      entry_trace_fixture(post, first, 0)

      html = post_page(conn, post)

      assert html =~ ~s(id="traces")
      assert html =~ ~s(href="/traces/#{first.id}")
      assert :binary.match(html, "Morning Walk") < :binary.match(html, "Afternoon Walk")

      assert Enum.map(map_traces(html), & &1["url"]) == [gpx_url(first), gpx_url(second)]

      assert Enum.map(map_traces(html), & &1["waypoints"]) == [
               [
                 %{"id" => unlinked.id, "place" => nil},
                 %{"id" => linked.id, "place" => cafe.url}
               ],
               []
             ]

      assert Enum.map(map_traces(html), & &1["timezone"]) == ["Europe/Paris", "America/Denver"]
      refute html =~ ~s(id="trace-slider")
    end

    test "shows the author avatar on each trace", %{conn: conn} do
      author =
        Revix.PeopleFixtures.person_fixture()
        |> Ecto.Changeset.change(display_name: "Ada Walker")
        |> Revix.Repo.update!()

      post = post_fixture(%{author_uri: author.uri})
      trace = trace_fixture(%{author_uri: author.uri})
      entry_trace_fixture(post, trace)

      assert avatar_alts(post_page(conn, post), trace) == ["Ada Walker"]
    end

    test "has no traces section or map without traces or places", %{conn: conn} do
      post = post_fixture(%{name: "Just Words", published_at_local: ~N[2026-05-10 12:00:00]})

      html = post_page(conn, post)

      refute html =~ ~s(id="traces")
      refute html =~ ~s(id="map")
      refute html =~ ~s(id="trace-slider")
    end
  end

  describe "a place page" do
    test "lists traces linked through their waypoints and draws the latest five", %{conn: conn} do
      place = place_fixture(%{slug: "summit"})

      traces =
        for day <- 1..6 do
          trace =
            trace_fixture(%{
              name: "Walk #{day}",
              starts_at_utc: DateTime.new!(Date.new!(2026, 5, day), ~T[14:00:00])
            })

          waypoint_fixture(trace, %{place_uri: place.uri})
          trace
        end

      unrelated = trace_fixture(%{name: "Elsewhere Walk"})
      waypoint_fixture(unrelated)

      html = conn |> get(~p"/places/#{place.id}/summit") |> html_response(200)

      assert html =~ ~s(id="traces")
      for trace <- traces, do: assert(html =~ ~s(href="/traces/#{trace.id}"))
      refute html =~ "Elsewhere Walk"

      latest = traces |> Enum.reverse() |> Enum.take(5)

      assert Enum.map(map_traces(html), & &1["url"]) == Enum.map(latest, &gpx_url/1)

      assert Enum.map(map_traces(html), fn trace ->
               Enum.map(trace["waypoints"], & &1["place"])
             end) ==
               List.duplicate([place.url], 5)
    end

    test "shows the author avatar on each trace", %{conn: conn} do
      author =
        Revix.PeopleFixtures.person_fixture()
        |> Ecto.Changeset.change(display_name: "Ada Walker")
        |> Revix.Repo.update!()

      place = place_fixture(%{slug: "summit"})
      trace = trace_fixture(%{author_uri: author.uri})
      waypoint_fixture(trace, %{place_uri: place.uri})

      html = conn |> get(~p"/places/#{place.id}/summit") |> html_response(200)

      assert avatar_alts(html, trace) == ["Ada Walker"]
    end

    test "has no traces section without linked traces", %{conn: conn} do
      place = place_fixture(%{slug: "quiet"})

      refute conn |> get(~p"/places/#{place.id}/quiet") |> html_response(200) =~ ~s(id="traces")
    end
  end
end
