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

    test "refetches a stored actor once it is stale" do
      {:ok, person} =
        Actors.upsert_remote_person(%{
          uri: remote_actor_uri(),
          public_key: "old",
          username: "alice"
        })

      stale_at = DateTime.add(DateTime.utc_now(), -48 * 3600, :second)

      Revix.Repo.update_all(Ecto.Query.where(Revix.People.Person, id: ^person.id),
        set: [updated_at: stale_at]
      )

      stub_actor()

      assert {:ok, %{public_key: key}} = Actors.get_or_fetch_person_by_uri(remote_actor_uri())
      assert key == public_key_pem()
    end

    test "keeps a stored actor for a day" do
      {:ok, person} = Actors.upsert_remote_person(%{uri: remote_actor_uri(), username: "alice"})

      Revix.Repo.update_all(Ecto.Query.where(Revix.People.Person, id: ^person.id),
        set: [updated_at: DateTime.add(DateTime.utc_now(), -23, :hour)]
      )

      Req.Test.stub(:federation, fn _conn -> flunk("refetched a fresh actor") end)

      assert {:ok, %{id: id}} = Actors.get_or_fetch_person_by_uri(remote_actor_uri())
      assert id == person.id
    end

    test "stores the profile URL the actor document gives" do
      stub_actor(remote_actor_uri(), %{"url" => "https://remote.example.com/@alice"})

      assert {:ok, %{url: "https://remote.example.com/@alice"}} =
               Actors.get_or_fetch_person_by_uri(remote_actor_uri())
    end

    test "fetches the avatar from an icon given as a plain URL" do
      stub_actor(remote_actor_uri(), %{"icon" => "https://remote.example.com/avatar.png"})

      assert {:ok, person} = Actors.get_or_fetch_person_by_uri(remote_actor_uri())

      assert_enqueued(
        worker: Revix.Workers.FetchRemoteAvatarWorker,
        args: %{"person_id" => person.id, "icon_url" => "https://remote.example.com/avatar.png"}
      )
    end

    test "fetches the avatar from an icon object" do
      stub_actor()

      assert {:ok, person} = Actors.get_or_fetch_person_by_uri(remote_actor_uri())

      assert_enqueued(
        worker: Revix.Workers.FetchRemoteAvatarWorker,
        args: %{"person_id" => person.id, "icon_url" => "#{remote_actor_uri()}/avatar.png"}
      )
    end

    test "stores the key id the actor document claims" do
      stub_actor()

      assert {:ok, person} = Actors.get_or_fetch_person_by_uri(remote_actor_uri())
      assert person.public_key_id == "#{remote_actor_uri()}#key"
    end

    test "records the key id when refreshing a stored actor" do
      {:ok, _} =
        Actors.upsert_remote_person(%{
          uri: remote_actor_uri(),
          public_key: public_key_pem(),
          username: "alice"
        })

      stub_actor()

      assert {:ok, person} =
               Actors.get_or_fetch_person_by_uri(remote_actor_uri(), force_refresh: true)

      assert person.public_key_id == "#{remote_actor_uri()}#key"
    end

    test "ignores a key id on another host" do
      stub_actor(remote_actor_uri(), %{
        "publicKey" => %{
          "id" => "https://other.example/keys/1",
          "owner" => remote_actor_uri(),
          "publicKeyPem" => public_key_pem()
        }
      })

      assert {:ok, person} = Actors.get_or_fetch_person_by_uri(remote_actor_uri())
      assert person.public_key_id == nil
      assert person.public_key == public_key_pem()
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

    test "leaves the actor's avatar to a job" do
      Req.Test.stub(:federation, fn _conn -> flunk("downloaded the avatar inline") end)

      assert {:ok, person} = Actors.upsert_remote_person(erin_attrs())

      assert_enqueued(
        worker: Revix.Workers.FetchRemoteAvatarWorker,
        args: %{"person_id" => person.id, "icon_url" => erin_attrs().icon_url}
      )

      assert %{avatar: nil} = Revix.Repo.reload!(person)
    end

    test "returns the stored row when refreshing, so its avatar job finds it" do
      {:ok, first} = Actors.upsert_remote_person(erin_attrs())
      {:ok, again} = Actors.upsert_remote_person(%{erin_attrs() | display_name: "Erin R."})

      assert again.id == first.id
      assert again.display_name == "Erin R."

      assert_enqueued(
        worker: Revix.Workers.FetchRemoteAvatarWorker,
        args: %{"person_id" => first.id, "icon_url" => erin_attrs().icon_url}
      )
    end

    test "enqueues nothing for an actor without an icon" do
      {:ok, _person} = Actors.upsert_remote_person(Map.delete(erin_attrs(), :icon_url))

      refute_enqueued(worker: Revix.Workers.FetchRemoteAvatarWorker)
    end
  end

  describe "store_remote_avatar/2" do
    test "downloads and stores the avatar" do
      Req.Test.stub(:federation, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("image/jpeg")
        |> Plug.Conn.send_resp(200, @jpeg)
      end)

      {:ok, person} = Actors.upsert_remote_person(erin_attrs())

      assert :ok = Actors.store_remote_avatar(person, erin_attrs().icon_url)
      assert %{avatar: %{file_name: "avatar.jpg"}} = Revix.Repo.reload!(person)
    end

    test "names a GIF or PNG avatar by its type" do
      gif = Base.decode64!("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")
      {:ok, person} = Actors.upsert_remote_person(erin_attrs())

      for {body, name} <- [
            {gif, "avatar.gif"},
            {File.read!("test/support/fixtures/test.png"), "avatar.png"}
          ] do
        Req.Test.stub(:federation, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

        assert :ok = Actors.store_remote_avatar(person, erin_attrs().icon_url)
        assert Revix.Repo.reload!(person).avatar.file_name == name
      end
    end

    test "refuses an avatar over the size limit" do
      Req.Test.stub(:federation, fn conn ->
        Plug.Conn.send_resp(conn, 200, @jpeg <> :binary.copy("x", 2 * 1024 * 1024))
      end)

      {:ok, person} = Actors.upsert_remote_person(erin_attrs())

      assert {:error, :too_large} = Actors.store_remote_avatar(person, erin_attrs().icon_url)
      assert %{avatar: nil} = Revix.Repo.reload!(person)
    end

    test "refuses a body that isn't an image" do
      Req.Test.stub(:federation, fn conn -> Plug.Conn.send_resp(conn, 200, "<html>") end)
      {:ok, person} = Actors.upsert_remote_person(erin_attrs())

      assert {:error, :not_an_image} = Actors.store_remote_avatar(person, erin_attrs().icon_url)
    end
  end

  defp erin_attrs do
    %{
      uri: "https://remote.example.com/users/erin",
      public_key: "fake-key",
      username: "erin",
      display_name: "Erin",
      icon_url: "https://remote.example.com/users/erin/avatar.jpg"
    }
  end
end
