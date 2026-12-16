defmodule Revix.People.RemoteActors do
  @moduledoc """
  Purges what remote actors left here: one actor's data, found by URI or by
  a blocked term, or every remote person with no activity.
  """

  import Ecto.Query

  alias Revix.Ecto.LikePattern
  alias Revix.Entries.Conversations
  alias Revix.Entries.Entry
  alias Revix.EntryPeople.EntryPerson
  alias Revix.Follows.Follow
  alias Revix.Likes.Like
  alias Revix.People
  alias Revix.People.Person
  alias Revix.Pings.Ping
  alias Revix.Repo

  def delete_remote_person(%Person{origin: :remote, uri: uri}), do: purge_remote_actor(uri)
  def delete_remote_person(%Person{origin: :local}), do: {:error, :local_person}

  @doc """
  The remote actor URIs that contain `term` (case-insensitively), from every
  place one can appear: a person, or the author of an entry, like or tag, or
  the follower in a follow. A superset for the caller to filter exactly; the
  database does the narrowing so no caller loads every remote URI.
  """
  def remote_actor_uris(term) when is_binary(term) do
    pattern = LikePattern.contains(term)

    [
      from(p in Person, where: p.origin == :remote and ilike(p.uri, ^pattern), select: p.uri),
      from(e in Entry,
        where: e.origin == :remote and ilike(e.author_uri, ^pattern),
        select: e.author_uri
      ),
      from(l in Like,
        where: l.origin == :remote and ilike(l.author_uri, ^pattern),
        select: l.author_uri
      ),
      from(f in Follow,
        where: f.origin == :remote and ilike(f.follower_uri, ^pattern),
        select: f.follower_uri
      ),
      from(t in Revix.Tags.Tag,
        where: t.origin == :remote and ilike(t.author_uri, ^pattern),
        select: t.author_uri
      )
    ]
    |> Enum.reduce(&union(&2, ^&1))
    |> Repo.all()
  end

  @doc """
  Deletes everything stored for a remote actor: their entries, likes, follows,
  companion rows, tags, images and person record. Works whether or not the
  person record exists. Sends nothing to other servers.
  """
  def purge_remote_actor(uri) when is_binary(uri),
    do: purge_actor(uri, People.get_person_by_uri(uri))

  defp purge_actor(_uri, {:ok, %Person{origin: :local}}), do: {:error, :local_person}

  defp purge_actor(uri, _lookup) do
    images = Repo.all(from i in Revix.Media.Image, where: i.author_uri == ^uri)

    {:ok, entries} =
      Repo.transact(fn ->
        {_count, entries} =
          Repo.delete_all(
            from e in Entry, where: e.author_uri == ^uri and e.origin == :remote, select: e
          )

        Repo.delete_all(from l in Like, where: l.author_uri == ^uri)

        Repo.delete_all(
          from f in Follow, where: f.follower_uri == ^uri or f.following_uri == ^uri
        )

        Repo.delete_all(from ep in EntryPerson, where: ep.person_uri == ^uri)
        Repo.delete_all(from t in Revix.Tags.Tag, where: t.author_uri == ^uri)
        Repo.delete_all(from p in Person, where: p.uri == ^uri and p.origin == :remote)
        {:ok, entries}
      end)

    # After commit, so a file, broadcast or notification failure can't roll
    # back the deletion. Entry deletes already removed the images' entry links.
    Enum.each(images, &Revix.Media.delete_image/1)
    Enum.each(entries, &Conversations.broadcast_to_conversation(&1, {:note_deleted, &1.id}))
    notifications().retract_entry_notifications(Enum.map(entries, & &1.uri))
    notifications().retract_actor_notifications(uri)
    :ok
  end

  def purge_inactive_remote_people(grace_period_hours)
      when is_integer(grace_period_hours) and grace_period_hours > 0 do
    cutoff = DateTime.add(DateTime.utc_now(), -grace_period_hours * 3_600, :second)

    # The DELETE itself checks for activity, so activity committed before it
    # runs keeps its actor.
    Repo.transact(fn ->
      {count, uris} = Repo.delete_all(select(inactive_remote_people(cutoff), [p], p.uri))

      # Any likes left are on remote entries, which don't count as activity.
      Repo.delete_all(from l in Like, where: l.author_uri in ^uris)
      {:ok, count}
    end)
  end

  defp inactive_remote_people(cutoff) do
    remote = from p in Person, as: :person, where: p.origin == :remote and p.inserted_at < ^cutoff

    Enum.reduce(activity_checks(), remote, fn activity, query ->
      where(query, not exists(activity.()))
    end)
  end

  # Each is a subquery for one kind of activity by `parent_as(:person)`.
  defp activity_checks do
    [
      &authored_entries/0,
      &likes/0,
      &companion_rows/0,
      &pings/0,
      &follows/0,
      &authored_tags/0
    ]
  end

  defp remote_entry_liked,
    do: from(e in Entry, where: e.uri == parent_as(:like).object_uri and e.origin == :remote)

  defp authored_entries,
    do: from(e in Entry, where: e.author_uri == parent_as(:person).uri)

  # A like on a remote entry, as imported from its `likes` collection, isn't
  # activity here: it goes with its author.
  defp likes do
    from l in Like,
      as: :like,
      where: l.author_uri == parent_as(:person).uri and not exists(remote_entry_liked())
  end

  defp companion_rows,
    do: from(ep in EntryPerson, where: ep.person_uri == parent_as(:person).uri)

  defp pings, do: from(pi in Ping, where: pi.actor_uri == parent_as(:person).uri)

  defp follows do
    from f in Follow,
      where: f.follower_uri == parent_as(:person).uri or f.following_uri == parent_as(:person).uri
  end

  defp authored_tags,
    do: from(t in Revix.Tags.Tag, where: t.author_uri == parent_as(:person).uri)

  defp notifications, do: Application.get_env(:revix, :notifications_impl, Revix.Notifications)
end
