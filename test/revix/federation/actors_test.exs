defmodule Revix.Federation.ActorsTest do
  use Revix.DataCase, async: false

  import Revix.FederationFixtures

  alias Revix.Federation.Actors

  @jpeg File.read!("test/support/fixtures/test.jpg")

  describe "get_or_fetch_person_by_uri/2" do
    test "refuses a blocked actor without fetching it" do
      Req.Test.stub(:federation, fn _conn -> flunk("fetched a blocked actor") end)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "domain", "value" => "example.com"})

      assert {:error, :blocked} = Actors.get_or_fetch_person_by_uri(remote_actor_uri())
      assert {:error, :not_found} = Revix.People.get_person_by_uri(remote_actor_uri())
    end

    test "returns a local person even when a block would match them" do
      local = Revix.PeopleFixtures.person_fixture()

      # The changeset refuses this; insert it directly, as an older row might be.
      Revix.Repo.insert!(%Revix.Blocks.Block{kind: :domain, value: "localhost"})

      assert {:ok, %{id: id}} = Actors.get_or_fetch_person_by_uri(local.uri)
      assert id == local.id
    end

    test "refuses a blocked actor that is already stored" do
      {:ok, _} =
        Actors.upsert_remote_person(%{
          uri: remote_actor_uri(),
          public_key: public_key_pem(),
          username: "alice",
          display_name: "Alice"
        })

      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "user", "value" => remote_actor_uri()})

      assert {:error, :blocked} = Actors.get_or_fetch_person_by_uri(remote_actor_uri())
    end

    test "stores an actor whose document has no id under the URI it was fetched from" do
      uri = "https://remote.example.com/users/no-id"

      Req.Test.stub(:federation, fn conn ->
        Req.Test.json(conn, %{
          "type" => "Person",
          "preferredUsername" => "noid",
          "name" => "No Id",
          "publicKey" => %{"publicKeyPem" => "fake-key"}
        })
      end)

      assert {:ok, person} = Actors.get_or_fetch_person_by_uri(uri)
      assert person.uri == uri
      assert person.username == "noid"
    end

    test "stores the actor's summary HTML in summary_html, leaving summary nil" do
      uri = "https://remote.example.com/users/tagged"

      Req.Test.stub(:federation, fn conn ->
        Req.Test.json(conn, %{
          "type" => "Person",
          "preferredUsername" => "tagged",
          "name" => "Tagged",
          "summary" => "<p>Hiking and <em>open source</em>.</p>",
          "publicKey" => %{"publicKeyPem" => "fake-key"}
        })
      end)

      assert {:ok, person} = Actors.get_or_fetch_person_by_uri(uri)
      assert person.summary_html == "<p>Hiking and <em>open source</em>.</p>"
      assert is_nil(person.summary)
    end

    test "sanitizes dangerous HTML in the actor's summary" do
      uri = "https://remote.example.com/users/evil"

      Req.Test.stub(:federation, fn conn ->
        Req.Test.json(conn, %{
          "type" => "Person",
          "preferredUsername" => "evil",
          "name" => "Evil",
          "summary" => "<p>hi</p><script>alert(1)</script>",
          "publicKey" => %{"publicKeyPem" => "fake-key"}
        })
      end)

      assert {:ok, person} = Actors.get_or_fetch_person_by_uri(uri)
      assert person.summary_html =~ "hi"
      refute person.summary_html =~ "<script>"
    end

    test "refreshing an actor updates its summary_html" do
      uri = "https://remote.example.com/users/refresh"

      stub_actor(uri, %{"summary" => "<p>Old tagline</p>"})
      assert {:ok, person} = Actors.get_or_fetch_person_by_uri(uri)
      assert person.summary_html == "<p>Old tagline</p>"

      stub_actor(uri, %{"summary" => "<p>New tagline</p>"})

      assert {:ok, updated} = Actors.get_or_fetch_person_by_uri(uri, force_refresh: true)
      assert updated.summary_html == "<p>New tagline</p>"
    end
  end

  describe "upsert_remote_person/1" do
    test "stores summary_html from attrs and leaves summary nil" do
      assert {:ok, person} =
               Actors.upsert_remote_person(%{
                 uri: "https://remote.example.com/users/sam",
                 public_key: "fake-key",
                 username: "sam",
                 display_name: "Sam",
                 summary_html: "<p>Just here for the check-ins.</p>"
               })

      assert person.summary_html == "<p>Just here for the check-ins.</p>"
      assert is_nil(person.summary)
    end

    test "downloads and stores the actor's avatar" do
      Req.Test.stub(:federation, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("image/jpeg")
        |> Plug.Conn.send_resp(200, @jpeg)
      end)

      assert {:ok, person} =
               Actors.upsert_remote_person(%{
                 uri: "https://remote.example.com/users/erin",
                 public_key: "fake-key",
                 username: "erin",
                 display_name: "Erin",
                 icon_url: "https://remote.example.com/users/erin/avatar.jpg"
               })

      assert %{avatar: %{file_name: "avatar.jpg"}} = Revix.Repo.reload!(person)
    end
  end
end
