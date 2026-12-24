defmodule Revix.Places.ResolveNearbyTest do
  use Revix.DataCase, async: true

  alias Revix.Places
  alias Revix.Places.Place
  alias Revix.Repo
  alias RevixWeb.CanonicalRoutes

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

  defp resolve(result),
    do:
      Places.resolve_nearby_result(
        result,
        &CanonicalRoutes.place_uri/1,
        &CanonicalRoutes.place_url/1
      )

  test "a database result is its place" do
    place = place_fixture()
    assert {:ok, %Place{id: id}} = resolve(%{source: :db, id: place.id})
    assert id == place.id
  end

  test "a database result that no longer exists is not found" do
    assert {:error, :not_found} =
             resolve(%{source: :db, id: Revix.Ecto.Base58Id.autogenerate()})
  end

  test "an OSM result reuses the local place linked to its element" do
    place = place_fixture(%{osm_type: :node, osm_id: 4242})

    assert {:ok, %Place{id: id}} = resolve(osm_result())
    assert id == place.id
    assert Repo.aggregate(Place, :count) == 1
  end

  test "an OSM result creates a local place when none is linked" do
    assert {:ok, %Place{} = place} = resolve(osm_result())

    assert %Place{name: "OSM Cafe", osm_type: :node, osm_id: 4242, origin: :local} = place
    assert place.coordinates.coordinates == {-105.001, 40.001}
    assert place.uri == CanonicalRoutes.place_uri(place)
  end

  test "a new place from an OSM result keeps its address and location" do
    result =
      osm_result(%{
        address: %{street_address: "1 Pearl St", postal_code: "80302"},
        situation: %{country: "us", city: "Boulder", secondary: "co"}
      })

    assert {:ok, place} = resolve(result)

    assert {place.street_address, place.postal_code} == {"1 Pearl St", "80302"}
    assert {place.country, place.city, place.secondary} == {"us", "boulder", "co"}
    assert place.url == CanonicalRoutes.place_url(place)
    assert place.url =~ "/us/co/boulder/osm-cafe"
  end

  test "an OSM result without address or location still creates a place" do
    assert {:ok, %Place{country: nil, street_address: nil}} = resolve(osm_result())
  end
end
