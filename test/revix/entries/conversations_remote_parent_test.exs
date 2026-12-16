defmodule Revix.Entries.ConversationsRemoteParentTest do
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.PeopleFixtures

  alias Revix.Entries.Conversations

  alias Revix.People.Person

  @bob_uri "https://remote.example.com/users/bob"

  defp remote_person(uri) do
    %Person{}
    |> Person.remote_changeset(%{
      id: Revix.Ecto.Base58Id.autogenerate(),
      uri: uri,
      username: "bob"
    })
    |> Repo.insert!()
  end

  describe "remote_parent/1" do
    test "returns the stored remote parent with its author" do
      remote_person(@bob_uri)
      parent = checkin_fixture(%{origin: :remote, type: :note, author_uri: @bob_uri})
      reply = comment_fixture(person_scope_fixture(), parent)

      assert %{uri: uri, author: %Person{uri: @bob_uri, username: "bob"}} =
               Conversations.remote_parent(reply)

      assert uri == parent.uri
    end

    test "returns the remote parent even when its author has no person row" do
      parent = checkin_fixture(%{origin: :remote, type: :note, author_uri: @bob_uri})
      reply = comment_fixture(person_scope_fixture(), parent)

      assert %{uri: uri, author_uri: @bob_uri, author: nil} = Conversations.remote_parent(reply)
      assert uri == parent.uri
    end

    test "returns nil when the parent's author is blocked" do
      parent = checkin_fixture(%{origin: :remote, type: :note, author_uri: @bob_uri})
      reply = comment_fixture(person_scope_fixture(), parent)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "user", "value" => @bob_uri})

      assert Conversations.remote_parent(reply) == nil
    end

    test "returns nil when the parent's author's domain is blocked" do
      parent = checkin_fixture(%{origin: :remote, type: :note, author_uri: @bob_uri})
      reply = comment_fixture(person_scope_fixture(), parent)
      {:ok, _} = Revix.Blocks.create_block(%{"kind" => "domain", "value" => "remote.example.com"})

      assert Conversations.remote_parent(reply) == nil
    end

    test "returns nil when the parent is local" do
      reply = comment_fixture(person_scope_fixture(), checkin_fixture())

      assert Conversations.remote_parent(reply) == nil
    end

    test "returns nil when the parent isn't stored here" do
      reply = comment_fixture(person_scope_fixture(), checkin_fixture())
      reply = %{reply | in_reply_to_uri: "https://remote.example.com/notes/gone"}

      assert Conversations.remote_parent(reply) == nil
    end

    test "returns nil for an entry that replies to nothing" do
      assert Conversations.remote_parent(checkin_fixture()) == nil
    end
  end
end
