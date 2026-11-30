defmodule RevixWeb.Live.PlaceLookupTest do
  use Revix.DataCase, async: true

  alias Revix.Places.Place
  alias Revix.Repo
  alias RevixWeb.Live.PlaceLookup

  import Revix.PlacesFixtures

  defp osm_result(attrs \\ %{}) do
    Map.merge(
      %{
        source: :osm,
        id: nil,
        name: "OSM Cafe",
        lat: 40.001,
        lon: -105.001,
        osm_type: :node,
        osm_id: 4242
      },
      attrs
    )
  end

  test "a database result is its place" do
    place = place_fixture()
    assert {:ok, %Place{id: id}} = PlaceLookup.resolve(%{source: :db, id: place.id})
    assert id == place.id
  end

  test "a database result that no longer exists is not found" do
    assert {:error, :not_found} =
             PlaceLookup.resolve(%{source: :db, id: Revix.Ecto.Base58Id.autogenerate()})
  end

  test "an OSM result reuses the local place linked to its element" do
    place = place_fixture(%{osm_type: :node, osm_id: 4242})

    assert {:ok, %Place{id: id}} = PlaceLookup.resolve(osm_result())
    assert id == place.id
    assert Repo.aggregate(Place, :count) == 1
  end

  test "an OSM result creates a local place when none is linked" do
    assert {:ok, %Place{} = place} = PlaceLookup.resolve(osm_result())

    assert %Place{name: "OSM Cafe", osm_type: :node, osm_id: 4242, origin: :local} = place
    assert place.coordinates.coordinates == {-105.001, 40.001}
    assert place.uri == RevixWeb.CanonicalRoutes.place_uri(place)
  end
end
