defmodule RevixWeb.ApiV1.ApiSpecTest do
  use RevixWeb.ConnCase, async: true

  @operations ~w(getMe listMyEntries searchNearbyPlaces resolvePlace uploadImage
                 listCheckinDrafts createCheckin updateCheckin publishCheckin
                 listPostDrafts createPost updatePost publishPost)

  test "the spec is served without a token", %{conn: conn} do
    spec = conn |> get(~p"/api/v1/openapi.json") |> json_response(200)

    assert spec["openapi"] =~ "3."
    assert spec["info"]["title"] == "Revix app API"
    assert [%{"url" => "http" <> _}] = spec["servers"]

    operations =
      for {_path, item} <- spec["paths"], {_verb, op} <- item, do: op

    assert Enum.sort(Enum.map(operations, & &1["operationId"])) == Enum.sort(@operations)

    for op <- operations do
      assert [%{"oauth" => [scope]}] = op["security"]
      assert scope in ["read", "write"]
    end

    assert Enum.all?(Map.keys(spec["paths"]), &String.starts_with?(&1, "/api/v1/"))

    oauth = spec["components"]["securitySchemes"]["oauth"]
    assert oauth["type"] == "oauth2"
    flow = oauth["flows"]["authorizationCode"]
    assert flow["tokenUrl"] =~ "/oauth/token"
    assert flow["refreshUrl"] == flow["tokenUrl"]
    assert flow["authorizationUrl"] =~ "/oauth/authorize"
    assert Map.keys(flow["scopes"]) == ["read", "write"]
  end

  test "reads ask for read and writes for write", %{conn: conn} do
    paths = conn |> get(~p"/api/v1/openapi.json") |> json_response(200) |> Map.get("paths")

    assert [%{"oauth" => ["read"]}] = paths["/api/v1/me"]["get"]["security"]
    assert [%{"oauth" => ["write"]}] = paths["/api/v1/checkins"]["post"]["security"]
    assert [%{"oauth" => ["write"]}] = paths["/api/v1/posts/{id}"]["patch"]["security"]
    assert [%{"oauth" => ["write"]}] = paths["/api/v1/images"]["post"]["security"]
  end

  @references ~w(image_ids tags)

  @request_schemas %{
    "CheckinCreate" =>
      {~w(place_id content visibility starts_at_local starts_tz companion_uris publish),
       ~w(place_id starts_at_local starts_tz)},
    "CheckinUpdate" => {~w(content visibility starts_at_local starts_tz), []},
    "PostCreate" =>
      {~w(name content visibility place_ids companion_uris published_tz publish), []},
    "PostUpdate" => {~w(name content visibility), []}
  }

  test "request schemas keep their fields and required lists" do
    schemas =
      RevixWeb.ApiSpec.spec()
      |> Jason.encode!()
      |> Jason.decode!()
      |> get_in(~w(components schemas))

    for {name, {fields, required}} <- @request_schemas do
      members = Enum.map(schemas[name]["allOf"], &resolve(&1, schemas))

      assert Enum.sort(Enum.flat_map(members, &Map.keys(&1["properties"]))) ==
               Enum.sort(fields ++ @references),
             name

      assert Enum.sort(Enum.flat_map(members, &Map.get(&1, "required", []))) ==
               Enum.sort(required),
             name
    end
  end

  defp resolve(%{"$ref" => "#/components/schemas/" <> name}, schemas), do: schemas[name]
  defp resolve(schema, _schemas), do: schema

  # Client generators drop `properties` and `required` beside `allOf`.
  test "no schema puts properties or required beside allOf" do
    offenders =
      RevixWeb.ApiSpec.spec()
      |> Jason.encode!()
      |> Jason.decode!()
      |> beside_all_of([])

    assert offenders == []
  end

  defp beside_all_of(%{"allOf" => _} = map, path) do
    found =
      if Map.has_key?(map, "properties") or Map.has_key?(map, "required"), do: [path], else: []

    found ++ nested(map, path)
  end

  defp beside_all_of(map, path) when is_map(map), do: nested(map, path)

  defp beside_all_of(list, path) when is_list(list),
    do:
      list
      |> Enum.with_index()
      |> Enum.flat_map(fn {item, i} -> beside_all_of(item, [i | path]) end)

  defp beside_all_of(_value, _path), do: []

  defp nested(map, path),
    do: Enum.flat_map(map, fn {key, value} -> beside_all_of(value, [key | path]) end)
end
