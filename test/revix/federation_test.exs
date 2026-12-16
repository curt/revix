defmodule Revix.FederationTest do
  use Revix.DataCase, async: false

  alias Revix.Federation
  alias Revix.FederationFixtures

  setup do
    FederationFixtures.stub_remote_server()
    :ok
  end

  describe "fetch_actor/1" do
    test "refuses to fetch an actor from a private address" do
      Req.Test.stub(:federation, fn _conn -> flunk("request should not be sent") end)

      assert Federation.fetch_actor("https://169.254.169.254/latest/meta-data") ==
               {:error, :unsafe_url}
    end

    test "returns actor map on success" do
      {:ok, actor} = Federation.fetch_actor(FederationFixtures.remote_actor_uri())
      assert actor["type"] == "Person"
      assert actor["preferredUsername"] == "alice"
    end

    test "returns error on non-200 response" do
      assert {:error, {:http_error, 404}} =
               Federation.fetch_actor("https://remote.example.com/missing")
    end

    test "returns error on transport failure" do
      Req.Test.stub(:federation, fn conn ->
        Req.Test.transport_error(conn, :timeout)
      end)

      assert {:error, _} = Federation.fetch_actor(FederationFixtures.remote_actor_uri())
    end

    test "does not ask the remote server for a compressed response" do
      test_pid = self()

      Req.Test.stub(:federation, fn conn ->
        send(test_pid, {:accept_encoding, Plug.Conn.get_req_header(conn, "accept-encoding")})
        Req.Test.json(conn, FederationFixtures.remote_actor_map())
      end)

      assert {:ok, _actor} = Federation.fetch_actor(FederationFixtures.remote_actor_uri())
      assert_received {:accept_encoding, []}
    end
  end

  describe "fetch_object/1" do
    @note_uri "https://remote.example.com/users/alice/statuses/1"

    defp note_map(id \\ @note_uri), do: %{"id" => id, "type" => "Note"}

    test "asks for ActivityPub JSON in both media types" do
      test_pid = self()

      Req.Test.stub(:federation, fn conn ->
        send(test_pid, {:accept, Plug.Conn.get_req_header(conn, "accept")})
        Req.Test.json(conn, note_map())
      end)

      assert {:ok, _} = Federation.fetch_object(@note_uri)
      assert_received {:accept, [accept]}
      assert accept =~ "application/activity+json"
      assert accept =~ ~s(application/ld+json; profile="https://www.w3.org/ns/activitystreams")
    end

    test "returns the object when its id is the requested URL" do
      Req.Test.stub(:federation, fn conn -> Req.Test.json(conn, note_map()) end)

      assert Federation.fetch_object(@note_uri) == {:ok, note_map()}
    end

    test "refetches from the object's own id when it differs and returns that copy" do
      test_pid = self()

      Req.Test.stub(:federation, fn conn ->
        send(test_pid, {:path, conn.request_path})

        case conn.request_path do
          "/@alice/1" -> Req.Test.json(conn, note_map())
          "/users/alice/statuses/1" -> Req.Test.json(conn, Map.put(note_map(), "content", "real"))
        end
      end)

      assert {:ok, %{"id" => @note_uri, "content" => "real"}} =
               Federation.fetch_object("https://remote.example.com/@alice/1")

      assert_received {:path, "/@alice/1"}
      assert_received {:path, "/users/alice/statuses/1"}
    end

    test "refuses an object whose own id does not return itself" do
      Req.Test.stub(:federation, fn conn ->
        case conn.host do
          "evil.example" ->
            Req.Test.json(conn, note_map())

          "remote.example.com" ->
            Req.Test.json(conn, note_map("https://remote.example.com/other"))
        end
      end)

      assert Federation.fetch_object("https://evil.example/forged") == {:error, :id_mismatch}
    end

    test "passes through an error from the refetch" do
      Req.Test.stub(:federation, fn conn ->
        case conn.request_path do
          "/@alice/1" -> Req.Test.json(conn, note_map())
          _ -> Plug.Conn.send_resp(conn, 404, "")
        end
      end)

      assert Federation.fetch_object("https://remote.example.com/@alice/1") ==
               {:error, {:http_error, 404}}
    end

    test "refuses an object with no id" do
      Req.Test.stub(:federation, fn conn -> Req.Test.json(conn, %{"type" => "Note"}) end)

      assert Federation.fetch_object(@note_uri) == {:error, :invalid_object}
    end

    test "returns the HTTP status on a non-200 response" do
      Req.Test.stub(:federation, fn conn -> Plug.Conn.send_resp(conn, 401, "") end)

      assert Federation.fetch_object(@note_uri) == {:error, {:http_error, 401}}
    end

    test "refuses a body that is not JSON" do
      Req.Test.stub(:federation, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("content-type", "text/html")
        |> Plug.Conn.send_resp(200, "<html></html>")
      end)

      assert Federation.fetch_object(@note_uri) == {:error, :invalid_json}
    end

    test "refuses a body larger than the cap" do
      big = Jason.encode!(%{"id" => @note_uri, "content" => String.duplicate("a", 1_100_000)})

      Req.Test.stub(:federation, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("content-type", "application/activity+json")
        |> Plug.Conn.send_resp(200, big)
      end)

      assert Federation.fetch_object(@note_uri) == {:error, :too_large}
    end

    test "refuses a private address" do
      Req.Test.stub(:federation, fn _conn -> flunk("request should not be sent") end)

      assert Federation.fetch_object("https://internal.example/notes/1") == {:error, :unsafe_url}
    end
  end

  describe "resolve_inbox/1" do
    test "returns inbox URL from actor document" do
      assert {:ok, inbox} = Federation.resolve_inbox(FederationFixtures.remote_actor_uri())
      assert inbox == FederationFixtures.remote_inbox_url()
    end

    test "returns error when actor has no inbox" do
      Req.Test.stub(:federation, fn conn ->
        Req.Test.json(conn, %{
          "id" => "https://remote.example.com/users/alice",
          "type" => "Person"
        })
      end)

      assert {:error, :no_inbox} = Federation.resolve_inbox(FederationFixtures.remote_actor_uri())
    end
  end

  describe "deliver/3" do
    test "refuses to deliver to an inbox on a private address" do
      Req.Test.stub(:federation, fn _conn -> flunk("request should not be sent") end)

      person = %{
        Revix.PeopleFixtures.person_fixture()
        | private_key: FederationFixtures.private_key_pem()
      }

      assert Federation.deliver(%{"type" => "Ping"}, "https://internal.example/inbox", person) ==
               {:error, :unsafe_url}
    end

    test "signs the inbox's query string in (request-target)" do
      conn = deliver_and_capture("https://remote.example.com/users/alice/inbox?shard=2")

      assert conn.query_string == "shard=2"
      assert signature_valid?(conn)
    end

    test "signs a Host header with the inbox's non-default port" do
      conn = deliver_and_capture("https://remote.example.com:8443/users/alice/inbox")

      assert Plug.Conn.get_req_header(conn, "host") == ["remote.example.com:8443"]
      assert signature_valid?(conn)
    end

    test "signs a bare Host header for the default port" do
      conn = deliver_and_capture("https://remote.example.com/users/alice/inbox")

      assert Plug.Conn.get_req_header(conn, "host") == ["remote.example.com"]
    end

    test "posts activity to inbox and returns :ok" do
      person = Revix.PeopleFixtures.person_fixture()

      person_with_keys = %{person | private_key: FederationFixtures.private_key_pem()}

      activity = %{
        "@context" => "https://www.w3.org/ns/activitystreams",
        "type" => "Ping",
        "id" => "#{person.uri}/ping/abc",
        "actor" => person.uri,
        "to" => FederationFixtures.remote_actor_uri()
      }

      assert :ok =
               Federation.deliver(
                 activity,
                 FederationFixtures.remote_inbox_url(),
                 person_with_keys
               )
    end
  end

  defp deliver_and_capture(inbox_url) do
    test_pid = self()

    Req.Test.stub(:federation, fn conn ->
      send(test_pid, {:delivered, conn})
      Plug.Conn.send_resp(conn, 202, "")
    end)

    person = %{
      Revix.PeopleFixtures.person_fixture()
      | private_key: FederationFixtures.private_key_pem()
    }

    assert :ok = Federation.deliver(%{"type" => "Ping"}, inbox_url, person)
    assert_received {:delivered, conn}
    conn
  end

  # Verifies as a receiving server would, from what arrived on the wire.
  defp signature_valid?(conn) do
    query = if conn.query_string == "", do: "", else: "?" <> conn.query_string

    headers =
      conn.req_headers
      |> Map.new()
      |> Map.put("(request-target)", "post #{conn.request_path}#{query}")

    signature = HTTPSignatures.split_signature(headers["signature"])
    public_key = X509.PublicKey.derive(FederationFixtures.private_key())

    HTTPSignatures.validate(headers, signature, public_key)
  end
end
