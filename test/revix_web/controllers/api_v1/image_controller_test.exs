defmodule RevixWeb.ApiV1.ImageControllerTest do
  use RevixWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Revix.Media.Image
  alias Revix.Repo

  setup :sign_in_app

  defp upload(path, name, type), do: %Plug.Upload{path: path, filename: name, content_type: type}

  defp jpeg, do: upload("test/support/fixtures/test.jpg", "photo.jpg", "image/jpeg")

  test "stores an unattached image of the person's", %{conn: conn, scope: scope} do
    conn =
      post(conn, ~p"/api/v1/images", %{
        "file" => jpeg(),
        "alt" => "A cup",
        "caption" => "*Morning*"
      })

    assert %{"id" => id, "alt" => "A cup", "caption" => "*Morning*", "url" => "http" <> _} =
             body = json_response(conn, 201)

    assert body["thumb_url"] =~ "thumb"
    refute body["thumb_url"] == body["url"]

    image = Repo.get!(Image, id) |> Repo.preload(:entry_images)
    assert image.author_uri == scope.person.uri
    assert image.original_filename == "photo.jpg"
    assert image.entry_images == []
    assert image.app_upload
    assert_operation_response(conn, "uploadImage")
  end

  @tag :capture_log
  test "refuses a file that isn't an image, whatever its name", %{conn: conn} do
    conn =
      post(conn, ~p"/api/v1/images", %{
        "file" => upload("mix.exs", "photo.jpg", "image/jpeg")
      })

    assert %{"error" => "invalid", "details" => %{"file" => [_]}} = json_response(conn, 422)
    assert Repo.aggregate(Image, :count) == 0
    assert_operation_response(conn, "uploadImage")
  end

  @tag :capture_log
  @tag :tmp_dir
  test "refuses an image it can't process", %{conn: conn, tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "cut.jpg")
    File.write!(path, binary_part(File.read!("test/support/fixtures/test.jpg"), 0, 16))

    conn = post(conn, ~p"/api/v1/images", %{"file" => upload(path, "cut.jpg", "image/jpeg")})

    assert %{"error" => "invalid", "details" => %{"file" => [_]}} = json_response(conn, 422)
    assert Repo.aggregate(Image, :count) == 0
    assert_operation_response(conn, "uploadImage")
  end

  test "needs a file", %{conn: conn} do
    conn = post(conn, ~p"/api/v1/images", %{"file" => "/etc/passwd"})

    assert json_response(conn, 422) == %{
             "error" => "invalid",
             "details" => %{"file" => ["must be an uploaded file"]}
           }
  end

  @tag app_scope: "read"
  test "needs the write scope", %{conn: conn} do
    conn =
      post(conn, ~p"/api/v1/images", %{
        "file" => jpeg()
      })

    assert json_response(conn, 403) == %{"error" => "insufficient_scope"}
    assert Repo.aggregate(Image, :count) == 0
  end

  test "refuses more photos than may wait for an entry", %{conn: conn, scope: scope} do
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      Image,
      for _ <- 1..100 do
        %{
          id: Revix.Ecto.Base58Id.autogenerate(),
          author_uri: scope.person.uri,
          file: %{file_name: "test.jpg", updated_at: now},
          app_upload: true,
          inserted_at: now,
          updated_at: now
        }
      end
    )

    conn = post(conn, ~p"/api/v1/images", %{"file" => jpeg()})

    assert json_response(conn, 422) == %{"error" => "too_many_unattached"}
    assert_operation_response(conn, "uploadImage")
  end

  test "has its own, tighter rate limit, checked before the body is read", %{conn: conn} do
    send_body = fn conn ->
      conn
      |> recycle(["authorization", "accept"])
      |> put_req_header("content-type", "multipart/form-data; boundary=b")
      |> post(~p"/api/v1/images", "--b--\r\n")
    end

    for _ <- 1..5, do: assert(conn |> send_body.() |> json_response(422))

    conn = send_body.(conn)
    assert json_response(conn, 429) == %{"error" => "rate_limited"}
    assert %Plug.Conn.Unfetched{} = conn.body_params

    assert conn
           |> recycle(["authorization", "accept"])
           |> get(~p"/api/v1/me")
           |> json_response(200)
  end

  describe "multipart bodies" do
    defp multipart(conn, path, fields) do
      body =
        Enum.map_join(fields, fn {name, value} ->
          "--b\r\ncontent-disposition: form-data; name=\"#{name}\"\r\n\r\n#{value}\r\n"
        end) <> "--b--\r\n"

      conn
      |> put_req_header("content-type", "multipart/form-data; boundary=b")
      |> post(path, body)
    end

    # Past Plug's 8 MB default, within the 21 MB allowed for photos.
    defp padding, do: String.duplicate("x", 9_000_000)

    test "photo uploads may be large", %{conn: conn} do
      conn = multipart(conn, ~p"/api/v1/images", pad: padding())

      assert %{"details" => %{"file" => _}} = json_response(conn, 422)
    end

    test "a body that isn't multipart reaches the controller", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/v1/images", ~s({"file": "x"}))

      assert %{"details" => %{"file" => _}} = json_response(conn, 422)
    end

    test "other routes keep the default limit", %{conn: conn} do
      assert_raise Plug.Parsers.RequestTooLargeError, fn ->
        multipart(conn, ~p"/api/v1/checkins", pad: padding())
      end
    end

    test "uploads are authenticated before the body is read" do
      conn =
        build_conn()
        |> put_req_header("content-type", "multipart/form-data; boundary=b")
        |> post(~p"/api/v1/images", "not multipart")

      assert json_response(conn, 401) == %{"error" => "invalid_token"}
    end
  end
end
