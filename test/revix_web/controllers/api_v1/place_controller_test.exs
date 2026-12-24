defmodule RevixWeb.ApiV1.PlaceControllerTest do
  use RevixWeb.ConnCase, async: false

  import OpenApiSpex.TestAssertions
  import Revix.PlacesFixtures

  alias Revix.Places.Place
  alias Revix.Repo

  setup :sign_in_app

  defp stub_osm(elements),
    do: Req.Test.stub(:overpass, &Req.Test.json(&1, %{"elements" => elements}))

  @osm_cafe %{
    "type" => "node",
    "id" => 42,
    "lat" => 40.001,
    "lon" => -105.001,
    "tags" => %{"name" => "OSM Cafe", "amenity" => "cafe"}
  }

  defp nearby(conn, query \\ "lat=40.0&lon=-105.0&accuracy=20"),
    do: get(conn, "/api/v1/places/nearby?" <> query)

  describe "GET /api/v1/places/nearby" do
    test "local places first, then OpenStreetMap ones, each with a token", %{conn: conn} do
      place = place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})
      stub_osm([@osm_cafe])

      conn = nearby(conn)

      assert %{"osm_available" => true, "places" => [local, osm]} = json_response(conn, 200)
      assert %{"source" => "db", "name" => name, "token" => "S" <> _} = local
      assert local["id"] == place.id
      assert name == place.name

      assert %{"source" => "osm", "id" => nil, "name" => "OSM Cafe", "latitude" => 40.001} = osm
      assert osm["distance"] > 0
      assert_operation_response(conn, "searchNearbyPlaces")
    end

    test "has its own, tighter rate limit", %{conn: conn} do
      stub_osm([])

      for _ <- 1..5, do: conn |> nearby() |> json_response(200)

      conn = nearby(conn)
      assert json_response(conn, 429) == %{"error" => "rate_limited"}
      assert_operation_response(conn, "searchNearbyPlaces")

      assert conn |> recycle() |> post(~p"/api/v1/places/resolve", %{}) |> json_response(422)
    end

    @tag :capture_log
    test "says when OpenStreetMap is unavailable", %{conn: conn} do
      Req.Test.stub(:overpass, &Req.Test.transport_error(&1, :econnrefused))

      assert %{"osm_available" => false, "places" => []} = conn |> nearby() |> json_response(200)
    end

    test "searches around the point within the accuracy", %{conn: conn} do
      test = self()

      Req.Test.stub(:overpass, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:query, URI.decode_www_form(body)})
        Req.Test.json(conn, %{"elements" => []})
      end)

      conn |> nearby("lat=40&lon=-105&accuracy=500") |> json_response(200)
      assert_received {:query, query}
      assert query =~ "around:600,40.0,-105.0"

      conn |> nearby("lat=40&lon=-105") |> json_response(200)
      assert_received {:query, query}
      assert query =~ "around:200,40.0,-105.0"
    end

    test "takes the edges of the globe and exact accuracy", %{conn: conn} do
      stub_osm([])

      for query <- ["lat=90&lon=180", "lat=-90&lon=-180&accuracy=0"] do
        assert %{"places" => _} = conn |> nearby(query) |> json_response(200)
      end
    end

    test "needs coordinates on the globe", %{conn: conn} do
      for query <- ["lon=-105", "lat=91&lon=0", "lat=0&lon=-181", "lat=x&lon=0", "lat=1.5x&lon=0"] do
        assert %{"error" => "invalid", "details" => details} =
                 conn |> nearby(query) |> json_response(422)

        assert Map.keys(details) in [["lat"], ["lon"]]
      end
    end

    test "needs a sensible accuracy", %{conn: conn} do
      for query <- ["lat=0&lon=0&accuracy=-1", "lat=0&lon=0&accuracy=far"] do
        assert %{"details" => %{"accuracy" => [_]}} = conn |> nearby(query) |> json_response(422)
      end
    end
  end

  describe "POST /api/v1/places/resolve" do
    defp token_for(conn, source) do
      conn
      |> nearby()
      |> json_response(200)
      |> Map.fetch!("places")
      |> Enum.find(&(&1["source"] == source))
      |> Map.fetch!("token")
    end

    test "creates a local place for a new OpenStreetMap result", %{conn: conn} do
      stub_osm([@osm_cafe])
      token = token_for(conn, "osm")

      conn = post(conn, ~p"/api/v1/places/resolve", %{"token" => token})

      assert %{"id" => id, "name" => "OSM Cafe", "latitude" => 40.001, "longitude" => -105.001} =
               json_response(conn, 200)

      assert %Place{osm_id: 42, origin: :local} = Repo.get!(Place, id)
      assert_operation_response(conn, "resolvePlace")
    end

    test "a local result is its place", %{conn: conn} do
      place =
        place_fixture(%{
          coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326},
          street_address: "1 Pearl St",
          locality: "Boulder",
          country: "us"
        })

      stub_osm([])
      token = token_for(conn, "db")

      assert %{
               "id" => id,
               "street_address" => "1 Pearl St",
               "locality" => "Boulder",
               "country" => "us"
             } =
               conn |> post(~p"/api/v1/places/resolve", %{"token" => token}) |> json_response(200)

      assert id == place.id
    end

    test "refuses a token it didn't sign", %{conn: conn} do
      forged = Phoenix.Token.sign("another secret that is long enough to be one", "x", %{})

      for body <- [%{"token" => forged}, %{}] do
        conn = post(conn, ~p"/api/v1/places/resolve", body)

        assert json_response(conn, 422) == %{
                 "error" => "invalid",
                 "details" => %{"token" => ["is invalid or expired"]}
               }
      end

      assert Repo.aggregate(Place, :count) == 0
    end

    test "a deleted local place is not found", %{conn: conn} do
      place = place_fixture(%{coordinates: %Geo.Point{coordinates: {-105.0, 40.0}, srid: 4326}})
      stub_osm([])
      token = token_for(conn, "db")
      Repo.delete!(place)

      conn = post(conn, ~p"/api/v1/places/resolve", %{"token" => token})

      assert json_response(conn, 404) == %{"error" => "not_found"}
      assert_operation_response(conn, "resolvePlace")
    end

    @tag app_scope: "read"
    test "needs the write scope", %{conn: conn} do
      assert %{"error" => "insufficient_scope"} =
               conn |> post(~p"/api/v1/places/resolve", %{}) |> json_response(403)
    end
  end
end
