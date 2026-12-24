defmodule RevixWeb.ApiV1.ApiSpecTest do
  use RevixWeb.ConnCase, async: true

  @operations ~w(getMe listMyEntries searchNearbyPlaces resolvePlace uploadImage
                 listCheckinDrafts createCheckin updateCheckin publishCheckin
                 listPostDrafts createPost updatePost publishPost
                 getTimeline getEntry listReplies listLikes
                 likeEntry unlikeEntry createReply)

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

    for path <- ~w(/me /timeline /entries/{id} /entries/{id}/replies /entries/{id}/likes) do
      assert [%{"oauth" => ["read"]}] = paths["/api/v1" <> path]["get"]["security"]
    end

    assert [%{"oauth" => ["write"]}] = paths["/api/v1/checkins"]["post"]["security"]
    assert [%{"oauth" => ["write"]}] = paths["/api/v1/posts/{id}"]["patch"]["security"]
    assert [%{"oauth" => ["write"]}] = paths["/api/v1/images"]["post"]["security"]

    for {verb, path} <- [{"put", "like"}, {"delete", "like"}, {"post", "replies"}] do
      operation = paths["/api/v1/entries/{id}/" <> path][verb]
      assert [%{"oauth" => ["write"]}] = operation["security"]
      assert verb == "delete" or operation["requestBody"]["required"]
    end
  end

  test "requests that create an entry take an optional idempotency key", %{conn: conn} do
    paths = conn |> get(~p"/api/v1/openapi.json") |> json_response(200) |> Map.get("paths")

    headers =
      for {path, item} <- paths,
          {verb, op} <- item,
          %{"in" => "header"} = param <- op["parameters"] || [],
          do: {path, verb, param["name"], param["required"] || false}

    assert headers == [
             {"/api/v1/checkins", "post", "Idempotency-Key", false},
             {"/api/v1/entries/{id}/replies", "post", "Idempotency-Key", false},
             {"/api/v1/posts", "post", "Idempotency-Key", false}
           ]
  end

  test "write bodies keep their required fields" do
    schemas = RevixWeb.ApiSpec.spec().components.schemas

    assert schemas["EntryLike"].required == [:published_tz]
    assert schemas["ReplyCreate"].required == [:content, :published_tz]
    assert schemas["LikeState"].required == [:liked, :like_count]
    assert schemas["Error"].properties.error.description =~ "self_like"
    assert schemas["Error"].properties.error.description =~ "not_published"
  end

  test "lists page by cursor and limit", %{conn: conn} do
    paths = conn |> get(~p"/api/v1/openapi.json") |> json_response(200) |> Map.get("paths")

    for path <- ["/api/v1/timeline", "/api/v1/entries/{id}/likes"] do
      query = for %{"in" => "query"} = param <- paths[path]["get"]["parameters"], do: param
      assert Enum.sort(Enum.map(query, & &1["name"])) == ["cursor", "limit"]
      refute Enum.any?(query, & &1["required"])
    end
  end

  test "an entry always has its counts, and may lack its author" do
    schemas = RevixWeb.ApiSpec.spec().components.schemas

    for field <- [:like_count, :liked, :reply_count],
        do: assert(field in schemas["Entry"].required)

    refute :author in schemas["Entry"].required
    assert %{nullable: true} = schemas["Entry"].properties.author
    assert schemas["Entry"].properties.type.enum == ["checkin", "post", "note"]
  end

  # A field left out of `required` turns optional in generated clients.
  test "read bodies keep their required fields" do
    schemas = RevixWeb.ApiSpec.spec().components.schemas

    assert schemas["Timeline"].required == [:entries, :next_cursor]
    assert schemas["Likes"].required == [:people, :next_cursor]
    assert schemas["Replies"].required == [:replies, :reply_max_length]

    assert Enum.sort(schemas["Reply"].required) ==
             ~w(content_html deleted depth id images in_reply_to_id like_count liked)a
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
