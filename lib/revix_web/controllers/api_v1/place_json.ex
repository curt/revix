defmodule RevixWeb.ApiV1.PlaceJSON do
  @moduledoc "App API bodies for places and nearby-place search results."

  def show(%{place: place}), do: data(place)

  def nearby(%{places: places, osm_available: available, token_fn: token_fn}),
    do: %{places: Enum.map(places, &result(&1, token_fn)), osm_available: available}

  def data(nil), do: nil

  def data(place) do
    {longitude, latitude} = place.coordinates.coordinates

    %{
      id: place.id,
      uri: place.uri,
      url: place.url,
      name: place.name,
      latitude: latitude,
      longitude: longitude,
      street_address: place.street_address,
      locality: place.locality,
      country: place.country
    }
  end

  defp result(result, token_fn) do
    %{
      source: result.source,
      id: result.id,
      name: result.name,
      preferred_name: result.preferred_name,
      latitude: result.lat,
      longitude: result.lon,
      distance: result.distance,
      token: token_fn.(result)
    }
  end
end
