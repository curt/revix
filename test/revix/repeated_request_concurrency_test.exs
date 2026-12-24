defmodule Revix.RepeatedRequestConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Revix.AppAuthFixtures
  import Revix.EntriesFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.RaceHelpers

  alias Revix.AppAuth.Grant
  alias Revix.{AppEntries, AppReplies, Likes, People, Repo}
  alias Revix.Entries.Entry
  alias Revix.Likes.Like
  alias Revix.Notifications.Notification
  alias Revix.People.Person
  alias Revix.Places.Place
  alias Revix.Tags.Tag

  # CI's pool may hold only eight connections.
  @racers 4

  @urls %{
    note_uri: &__MODULE__.uri/1,
    note_url: &__MODULE__.uri/1,
    checkin_uri: &__MODULE__.uri/1,
    checkin_url: &__MODULE__.checkin_url/2,
    tag_uri: &__MODULE__.uri/1
  }

  def uri(id), do: "https://example.com/entries/#{id}"
  def checkin_url(id, _slug), do: uri(id)

  setup do
    context =
      unboxed(fn ->
        {:ok, owner} = People.set_person_role(person_fixture(), :owner)
        scope = person_scope_fixture(owner)
        author = person_fixture()
        post = post_fixture(%{author_uri: author.uri})
        %{scope: scope, author: author, post: post, place: place_fixture(), grant: sign_in(scope)}
      end)

    on_exit(fn -> unboxed(fn -> delete(context) end) end)
    Phoenix.PubSub.subscribe(Revix.PubSub, "context:#{context.post.context}")
    Map.put(context, :supervisor, start_supervised!(Task.Supervisor))
  end

  defp sign_in(scope) do
    %{access_token: token} = grant_fixture(scope)
    Repo.get_by!(Grant, access_token_hash: :crypto.hash(:sha256, token))
  end

  defp delete(%{scope: %{person: person}, author: author, place: place}) do
    uris = [person.uri, author.uri]
    Repo.delete_all(from j in Oban.Job, where: j.id in subquery(job_ids(person)))
    Repo.delete_all(from n in Notification, where: n.recipient_uri in ^uris)
    Repo.delete_all(from l in Like, where: l.author_uri in ^uris)
    Repo.delete_all(from e in Entry, where: e.author_uri in ^uris)
    Repo.delete_all(from t in Tag, where: t.author_uri in ^uris)
    Repo.delete_all(from p in Person, where: p.id in ^[person.id, author.id])
    Repo.delete_all(from p in Place, where: p.id == ^place.id)
  end

  defp job_ids(person) do
    from j in Oban.Job,
      left_join: e in Entry,
      on: e.id == fragment("?->>'entry_id'", j.args),
      left_join: l in Like,
      on: l.id == fragment("?->>'like_id'", j.args),
      where: e.author_uri == ^person.uri or l.author_uri == ^person.uri,
      select: j.id
  end

  defp jobs(%{person: person}) do
    unboxed(fn ->
      Repo.all(from j in Oban.Job, where: j.id in subquery(job_ids(person)), select: j.worker)
    end)
    |> Enum.frequencies_by(&(&1 |> String.split(".") |> List.last()))
  end

  defp entry_ids(%{person: person}),
    do:
      unboxed(fn ->
        Repo.all(from e in Entry, where: e.author_uri == ^person.uri, select: e.id)
      end)

  test "a reply sent several times with one key posts once", context do
    %{scope: scope, post: post, grant: grant} = context
    attrs = %{"content" => "Hello", "published_tz" => "UTC"}

    results =
      at_once(context, @racers, fn ->
        AppReplies.create_reply(scope, post.id, attrs, @urls, once: {grant.id, "k1"})
      end)

    assert [id] = entry_ids(scope)

    for result <- results do
      assert {:ok, note} = result
      assert {note.id, note.author.id, note.in_reply_to.id} == {id, scope.person.id, post.id}
      assert note.entry_images == []
    end

    assert_received {:note_created, _}
    refute_received {:note_created, _}
    assert jobs(scope) == %{"DeliverEntryWorker" => 1}
  end

  test "a check-in sent several times with one key saves once", context do
    %{scope: scope, place: place, grant: grant} = context
    local = NaiveDateTime.utc_now(:second) |> NaiveDateTime.add(-1, :hour)

    attrs = %{
      "place_id" => place.id,
      "starts_at_local" => NaiveDateTime.to_iso8601(local),
      "starts_tz" => "Etc/UTC",
      "publish" => true,
      "tags" => ["Coffee"]
    }

    results =
      at_once(context, @racers, fn ->
        AppEntries.create_checkin(scope, attrs, @urls, once: {grant.id, "k1"})
      end)

    assert [id] = entry_ids(scope)
    assert Enum.map(results, fn {:ok, checkin} -> checkin.id end) == List.duplicate(id, @racers)
    assert jobs(scope) == %{"DeliverEntryWorker" => 1}
  end

  test "likes and unlikes at the same moment count as one", context do
    %{scope: scope, post: post} = context

    for _ <- 1..3 do
      likes =
        at_once(context, @racers, fn ->
          Likes.like_entry(scope, post.uri, "UTC", post.context)
        end)

      assert Enum.all?(likes, &match?({:ok, %Like{unliked_at: nil}}, &1))
      assert_received {:entry_liked, _, _}
      refute_received {:entry_liked, _, _}

      unlikes =
        at_once(context, @racers, fn -> Likes.unlike_entry(scope, post.uri, post.context) end)

      assert Enum.count(unlikes, &match?({:ok, _}, &1)) == 1
      assert_received {:entry_unliked, _, _}
      refute_received {:entry_unliked, _, _}
    end

    assert jobs(scope) == %{"DeliverLikeWorker" => 3, "DeliverUndoLikeWorker" => 3}
  end
end
