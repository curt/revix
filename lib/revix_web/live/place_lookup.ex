defmodule RevixWeb.Live.PlaceLookup do
  @moduledoc """
  Turns a nearby-place search result (see `Revix.Places.search_nearby_db/3`
  and `Revix.Places.search_nearby_osm/3`) into a local place: the place
  itself for a database result, and for an OpenStreetMap result the local
  place already linked to that element, or a new one created from it with
  the element's address, country, city, and secondary.
  """
  alias Revix.Places
  alias Revix.Places.Place
  alias RevixWeb.CanonicalRoutes

  def resolve(%{source: :db, id: id}), do: Places.get_local_place(id)

  def resolve(%{source: :osm} = result) do
    result.osm_type
    |> Places.get_local_place_by_osm(result.osm_id)
    |> existing_or_create(result)
  end

  defp existing_or_create(%Place{} = place, _result), do: {:ok, place}

  defp existing_or_create(nil, result) do
    Places.create_local_place(
      %{
        "name" => result.name,
        "latitude" => result.lat,
        "longitude" => result.lon,
        "osm_type" => to_string(result.osm_type),
        "osm_id" => to_string(result.osm_id)
      }
      |> Map.merge(string_keys(Map.get(result, :address, %{})))
      |> Map.merge(string_keys(Map.get(result, :situation, %{}))),
      &CanonicalRoutes.place_uri/1,
      &CanonicalRoutes.place_url/1
    )
  end

  defp string_keys(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
