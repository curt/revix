defmodule RevixWeb.OversizedIdTest do
  @moduledoc "An id above 64 bits in a URL is treated like any unknown id."
  use RevixWeb.ConnCase, async: true

  import Revix.ApiTokensFixtures

  @unknown "11111111111"
  @oversized "jpXCZedGfVR"

  @localized ~r"^/fr/"
  # Refuses malformed ids; see `RevixWeb.ImportControllerTest`.
  @import ~r"^/api/import/"
  @app_api ~r"^/api/v1/"

  setup %{conn: conn} do
    owner = owner_scope_fixture()
    %{browsers: [conn, log_in_person(conn, owner.person)], apps: [app_conn(conn, owner)]}
  end

  test "browser routes", %{browsers: browsers} do
    routes = Enum.reject(id_routes(), &(&1.path =~ @app_api))
    assert "/checkins/:id" in Enum.map(routes, & &1.path)
    assert_same_responses(browsers, routes)
  end

  test "app API routes", %{apps: apps} do
    routes = Enum.filter(id_routes(), &(&1.path =~ @app_api))
    assert "/api/v1/entries/:id" in Enum.map(routes, & &1.path)
    assert_same_responses(apps, routes)
  end

  defp id_routes do
    RevixWeb.Router
    |> Phoenix.Router.routes()
    |> Enum.filter(&(&1.path =~ ":id"))
    |> Enum.reject(&(&1.path =~ @localized or &1.path =~ @import))
  end

  defp assert_same_responses(conns, routes) do
    for conn <- conns, route <- routes do
      unknown = respond(conn, route, @unknown)
      assert unknown.status in [200, 302, 404], "#{route.verb} #{route.path}"
      assert summary(respond(conn, route, @oversized)) == summary(unknown), route.path
    end
  end

  # Other path parameters are slugs and dates.
  defp respond(conn, route, id) do
    path = route.path |> String.replace(":id", id) |> String.replace(~r/:\w+/, "2026")
    dispatch(conn, @endpoint, route.verb, path, %{})
  end

  defp summary(conn), do: {conn.status, get_resp_header(conn, "location")}
end
