defmodule RevixWeb.ApiV1.PlaceController do
  @moduledoc """
  Nearby-place search and resolving a result to a local place. Results carry
  a signed token, so resolving creates places only from what the search
  found, never from what the app sends. Each search may call OpenStreetMap,
  so searches have their own per-grant rate limit.
  """
  use RevixWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Revix.Places
  alias RevixWeb.ApiSchemas
  alias RevixWeb.ApiV1.{PlaceJSON, Responses}
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Plugs.AppTokenAuth

  action_fallback RevixWeb.ApiV1.FallbackController

  plug :limit_nearby when action == :nearby

  @salt "app nearby place"
  @token_max_age 3_600

  tags(["places"])

  operation(:nearby,
    operation_id: "searchNearbyPlaces",
    summary: "Local places and OpenStreetMap elements near a point",
    security: Responses.security("read"),
    parameters: [
      lat: [in: :query, type: :number, required: true],
      lon: [in: :query, type: :number, required: true],
      accuracy: [in: :query, type: :number, description: "Meters, default 50"]
    ],
    responses:
      [ok: Responses.ok("Results, local places first", ApiSchemas.NearbyPlaces)] ++
        Responses.auth() ++ Responses.unprocessable()
  )

  def nearby(conn, params) do
    with {:ok, lat} <- coordinate(params, "lat", 90),
         {:ok, lon} <- coordinate(params, "lon", 180),
         {:ok, accuracy} <- accuracy(params["accuracy"]) do
      db = Places.search_nearby_db(lat, lon, accuracy)
      {osm, available} = osm_results(Places.search_nearby_osm(lat, lon, accuracy))

      conn
      |> put_view(json: PlaceJSON)
      |> render(:nearby,
        places: Places.merge_place_results(db, osm),
        osm_available: available,
        token_fn: &Phoenix.Token.sign(conn, @salt, &1)
      )
    end
  end

  operation(:resolve,
    operation_id: "resolvePlace",
    summary: "The local place for a search result, created for a new OpenStreetMap element",
    security: Responses.security("write"),
    request_body: {"Result token", "application/json", ApiSchemas.PlaceResolve, required: true},
    responses:
      [ok: Responses.ok("Place", ApiSchemas.Place)] ++
        Responses.auth() ++ Responses.not_found() ++ Responses.unprocessable()
  )

  def resolve(conn, params) do
    with {:ok, result} <- verify(conn, params["token"]),
         {:ok, place} <-
           Places.resolve_nearby_result(
             result,
             &CanonicalRoutes.place_uri/1,
             &CanonicalRoutes.place_url/1
           ) do
      conn
      |> put_view(json: PlaceJSON)
      |> render(:show, place: place)
    end
  end

  defp verify(conn, token) when is_binary(token) do
    case Phoenix.Token.verify(conn, @salt, token, max_age: @token_max_age) do
      {:ok, result} -> {:ok, result}
      {:error, _reason} -> invalid_token()
    end
  end

  defp verify(_conn, _token), do: invalid_token()

  defp invalid_token, do: {:error, {:invalid_field, :token, "is invalid or expired"}}

  defp coordinate(params, key, limit) do
    case parse_float(params[key]) do
      {:ok, value} when abs(value) <= limit -> {:ok, value}
      _ -> {:error, {:invalid_field, key, "must be a number from -#{limit} to #{limit}"}}
    end
  end

  defp accuracy(nil), do: {:ok, 50.0}

  defp accuracy(value) do
    case parse_float(value) do
      {:ok, meters} when meters >= 0 -> {:ok, meters}
      _ -> {:error, {:invalid_field, :accuracy, "must be a number of meters"}}
    end
  end

  defp parse_float(value) when is_binary(value) do
    case Float.parse(value) do
      {float, ""} -> {:ok, float}
      _ -> :error
    end
  end

  defp parse_float(_value), do: :error

  defp osm_results({:ok, results}), do: {results, true}
  defp osm_results({:error, _reason}), do: {[], false}

  defp limit_nearby(conn, _opts) do
    per_minute =
      Application.get_env(:revix, __MODULE__, []) |> Keyword.get(:nearby_per_minute, 20)

    AppTokenAuth.rate_limit(conn, bucket: :app_nearby, limit: per_minute, window_ms: 60_000)
  end
end
