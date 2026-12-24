defmodule RevixWeb.ApiV1.InteractionDeliveryTest do
  @moduledoc """
  Who hears of a like or reply made in the app: runs the queued deliveries
  and records the remote inboxes they reach.
  """
  # The federation stub's config is global.
  use RevixWeb.ConnCase, async: false

  import Revix.EntriesFixtures
  import Revix.FederationFixtures
  import Revix.FollowsFixtures
  import Revix.PeopleFixtures

  alias Revix.Blocks
  alias Revix.Notifications.Notification
  alias Revix.Repo

  @host "https://remote.example.com/users/"

  setup :sign_in_app

  setup %{scope: scope} do
    scope.person |> Ecto.Changeset.change(private_key: private_key_pem()) |> Repo.update!()
    author = person_fixture()
    follow_fixture(scope.person.uri, author.uri)
    follow_fixture(@host <> "author_fan", author.uri)
    follow_fixture(@host <> "my_fan", scope.person.uri)
    test = self()

    Req.Test.stub(:federation, fn
      %{method: "GET"} = conn ->
        Req.Test.json(conn, remote_actor_map("https://remote.example.com" <> conn.request_path))

      %{method: "POST"} = conn ->
        ["users", name, "inbox"] = conn.path_info
        send(test, {:delivered, name})
        Plug.Conn.send_resp(conn, 202, "")
    end)

    %{author: author}
  end

  defp reached_by(conn) do
    assert conn.status in [200, 201]
    Oban.drain_queue(queue: :federation)
    Enum.sort(received([]))
  end

  defp received(names) do
    receive do
      {:delivered, name} -> received([name | names])
    after
      0 -> names
    end
  end

  defp send_json(conn, verb, entry, rest, body) do
    conn
    |> recycle(["authorization", "accept"])
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, verb, "/api/v1/entries/#{entry.id}/#{rest}", Jason.encode!(body))
    |> reached_by()
  end

  defp reply(conn, entry),
    do: send_json(conn, :post, entry, "replies", %{content: "Hi", published_tz: "UTC"})

  defp like(conn, entry), do: send_json(conn, :put, entry, "like", %{published_tz: "UTC"})
  defp unlike(conn, entry), do: send_json(conn, :delete, entry, "like", %{})

  test "public: a reply reaches my followers, a like the author's", ctx do
    post = post_fixture(%{author_uri: ctx.author.uri})

    assert reply(ctx.conn, post) == ["my_fan"]
    assert like(ctx.conn, post) == ["author_fan"]
    assert like(ctx.conn, post) == []
    assert unlike(ctx.conn, post) == ["author_fan"]
    assert unlike(ctx.conn, post) == []

    assert [:like, :reply] =
             Notification
             |> Repo.all()
             |> Enum.filter(&(&1.recipient_uri == ctx.author.uri))
             |> Enum.map(& &1.type)
             |> Enum.sort()
  end

  test "followers-only: only the root author's followers, however deep", ctx do
    post = post_fixture(%{author_uri: ctx.author.uri, visibility: :followers})
    other = person_scope_fixture()
    follow_fixture(@host <> "other_fan", other.person.uri)
    note = comment_fixture(other, post)
    Oban.drain_queue(queue: :federation)
    received([])

    for entry <- [post, note] do
      assert reply(ctx.conn, entry) == ["author_fan"]
      assert like(ctx.conn, entry) == ["author_fan"]
      assert unlike(ctx.conn, entry) == ["author_fan"]
    end
  end

  test "instance and private: no one elsewhere", ctx do
    instance = post_fixture(%{author_uri: ctx.author.uri, visibility: :instance})
    mine = post_fixture(%{author_uri: ctx.scope.person.uri, visibility: :private})

    assert reply(ctx.conn, instance) == []
    assert like(ctx.conn, instance) == []
    assert unlike(ctx.conn, instance) == []
    assert reply(ctx.conn, mine) == []
  end

  test "remote: its author too, unless blocked", ctx do
    note = remote_note_fixture(%{context: nil, author_uri: @host <> "carol"})

    assert reply(ctx.conn, note) == ["carol", "my_fan"]
    assert like(ctx.conn, note) == ["carol"]
    assert unlike(ctx.conn, note) == ["carol"]

    {:ok, _} = Blocks.create_block(%{"kind" => "user", "value" => @host <> "carol"})
    assert reply(ctx.conn, note) == ["my_fan"]
    assert like(ctx.conn, note) == []
  end
end
