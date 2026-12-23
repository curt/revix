defmodule Revix.Federation.SignatureVerifierTest do
  use Revix.DataCase, async: false

  alias Revix.Federation.SignatureVerifier
  alias Revix.FederationFixtures

  @actor_uri FederationFixtures.remote_actor_uri()

  defp signed(key_id) do
    conn = Plug.Test.conn(:post, "/inbox")

    conn
    |> FederationFixtures.signed_conn(@actor_uri, key_id)
    |> Map.update!(:req_headers, &[{"(request-target)", "post /inbox"} | &1])
  end

  defp conn_without_signature do
    Plug.Test.conn(:post, "/inbox")
  end

  defp stub_actor(actor_map) do
    Req.Test.stub(:federation, fn conn ->
      Req.Test.json(conn, actor_map)
    end)
  end

  defp stub_actor_error do
    Req.Test.stub(:federation, fn conn ->
      Plug.Conn.send_resp(conn, 404, "not found")
    end)
  end

  defp insert_remote_person(attrs \\ %{}) do
    base = %{
      uri: @actor_uri,
      url: "https://remote.example.com/users/alice",
      username: "alice",
      display_name: "Alice Example",
      public_key: FederationFixtures.public_key_pem()
    }

    {:ok, person} = Revix.Federation.Actors.upsert_remote_person(Map.merge(base, attrs))
    person
  end

  describe "verify/1" do
    @path_key_id "#{@actor_uri}/main-key"

    defp stub_server(routes) do
      Req.Test.stub(:federation, fn conn ->
        case Map.fetch(routes, conn.request_path) do
          {:ok, body} -> Req.Test.json(conn, body)
          :error -> Plug.Conn.send_resp(conn, 404, "not found")
        end
      end)
    end

    defp actor_claiming(key_id) do
      Map.put(FederationFixtures.remote_actor_map(), "publicKey", %{
        "id" => key_id,
        "owner" => @actor_uri,
        "publicKeyPem" => FederationFixtures.public_key_pem()
      })
    end

    defp key_document(key_id, owner) do
      %{"id" => key_id, "owner" => owner, "publicKeyPem" => FederationFixtures.public_key_pem()}
    end

    test "names the actor whose fragment key signed the request" do
      stub_server(%{"/users/alice" => FederationFixtures.remote_actor_map()})

      assert {:ok, @actor_uri} = SignatureVerifier.verify(signed("#{@actor_uri}#key"))
    end

    test "accepts a fragment key from a stored actor whose key id isn't known yet" do
      insert_remote_person()
      Req.Test.stub(:federation, fn _conn -> flunk("refetched a fresh actor") end)

      assert {:ok, @actor_uri} = SignatureVerifier.verify(signed("#{@actor_uri}#key"))
    end

    test "rejects a fragment key the actor document doesn't claim" do
      stub_server(%{"/users/alice" => actor_claiming("#{@actor_uri}#main-key")})

      assert {:error, :invalid_signature} = SignatureVerifier.verify(signed("#{@actor_uri}#key"))
    end

    test "follows a path key to its owner" do
      stub_server(%{
        "/users/alice/main-key" => key_document(@path_key_id, @actor_uri),
        "/users/alice" => actor_claiming(@path_key_id)
      })

      assert {:ok, @actor_uri} = SignatureVerifier.verify(signed(@path_key_id))
    end

    test "follows a path key whose document is an actor stub" do
      stub_server(%{
        "/users/alice/main-key" => actor_claiming(@path_key_id),
        "/users/alice" => actor_claiming(@path_key_id)
      })

      assert {:ok, @actor_uri} = SignatureVerifier.verify(signed(@path_key_id))
    end

    test "finds a known path key without fetching it" do
      insert_remote_person(%{public_key_id: @path_key_id})
      Req.Test.stub(:federation, fn _conn -> flunk("fetched a known key") end)

      assert {:ok, @actor_uri} = SignatureVerifier.verify(signed(@path_key_id))
    end

    test "rejects a path key its owner's document doesn't claim" do
      stub_server(%{
        "/users/alice/main-key" => key_document(@path_key_id, @actor_uri),
        "/users/alice" => FederationFixtures.remote_actor_map()
      })

      assert {:error, :invalid_signature} = SignatureVerifier.verify(signed(@path_key_id))
    end

    test "rejects a path key when its owner's document names no key id" do
      actor = FederationFixtures.remote_actor_map()
      nameless = %{actor | "publicKey" => Map.delete(actor["publicKey"], "id")}

      stub_server(%{
        "/users/alice/main-key" => key_document(@path_key_id, @actor_uri),
        "/users/alice" => nameless
      })

      assert {:error, :invalid_signature} = SignatureVerifier.verify(signed(@path_key_id))
    end

    test "rejects a path key whose document names no owner" do
      for document <- [
            %{"id" => @path_key_id},
            key_document(@path_key_id, %{"id" => @actor_uri}),
            %{"publicKey" => key_document(@path_key_id, [@actor_uri])}
          ] do
        stub_server(%{"/users/alice/main-key" => document})

        assert {:error, :invalid_signature} = SignatureVerifier.verify(signed(@path_key_id))
      end
    end

    test "rejects a path key whose owner is on another host, without fetching it" do
      test_pid = self()
      other = "https://other.example/users/alice"

      Req.Test.stub(:federation, fn conn ->
        send(test_pid, {:fetched, conn.host})
        Req.Test.json(conn, key_document(@path_key_id, other))
      end)

      assert {:error, :invalid_signature} = SignatureVerifier.verify(signed(@path_key_id))
      refute_received {:fetched, "other.example"}
    end

    test "refetches the actor once when its key has rotated" do
      old_key = 2048 |> X509.PrivateKey.new_rsa() |> X509.PublicKey.derive()
      insert_remote_person(%{public_key: X509.PublicKey.to_pem(old_key)})
      stub_server(%{"/users/alice" => FederationFixtures.remote_actor_map()})

      assert {:ok, @actor_uri} = SignatureVerifier.verify(signed("#{@actor_uri}#key"))
    end

    test "rejects a request signed by another key" do
      stub_server(%{"/users/alice" => FederationFixtures.remote_actor_map()})
      conn = signed("#{@actor_uri}#key")
      other = X509.PrivateKey.new_rsa(2048)

      [signature] = Plug.Conn.get_req_header(conn, "signature")
      parts = HTTPSignatures.split_signature(signature)
      headers = conn.req_headers |> Map.new() |> Map.take(parts["headers"])
      forged = FederationFixtures.sign_headers(headers, "#{@actor_uri}#key", other)

      assert {:error, :invalid_signature} =
               conn |> Plug.Conn.put_req_header("signature", forged) |> SignatureVerifier.verify()
    end

    test "rejects a request whose actor can't be fetched" do
      stub_actor_error()

      assert {:error, :invalid_signature} = SignatureVerifier.verify(signed("#{@actor_uri}#key"))
    end

    test "rejects a request from an actor with no public key" do
      stub_actor(Map.delete(FederationFixtures.remote_actor_map(), "publicKey"))

      assert {:error, :invalid_signature} = SignatureVerifier.verify(signed("#{@actor_uri}#key"))
    end

    test "rejects a request from an actor whose key won't decode" do
      stub_actor(
        Map.put(FederationFixtures.remote_actor_map(), "publicKey", %{
          "id" => "#{@actor_uri}#key",
          "publicKeyPem" => "not-a-valid-pem"
        })
      )

      assert {:error, :invalid_signature} = SignatureVerifier.verify(signed("#{@actor_uri}#key"))
    end

    test "rejects a request with no signature" do
      assert {:error, :invalid_signature} = SignatureVerifier.verify(conn_without_signature())
    end
  end

  describe "key_actor_uri/1" do
    test "is the key id without its fragment" do
      assert SignatureVerifier.key_actor_uri(signed("#{@actor_uri}#key")) == @actor_uri
      assert SignatureVerifier.key_actor_uri(signed(@path_key_id)) == @path_key_id
    end

    test "is nil without a signature" do
      assert SignatureVerifier.key_actor_uri(conn_without_signature()) == nil
    end
  end
end
