defmodule Revix.Entries.Fetched do
  @moduledoc """
  Remote entries the owner fetched by URL (`fetched_at` set). They stay only
  while someone here engages with them: a local like, reply or entry in the
  same conversation, a companion, a local tag, or a local follow of the
  author. Untouched ones are purged after a grace period along with their
  remaining likes, after which the remote-people purge can drop their author
  and likers too.
  """

  import Ecto.Query

  alias Revix.Entries.Conversations
  alias Revix.Entries.Entry
  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.Follows.Follow
  alias Revix.Likes.Like
  alias Revix.Media.EntryImage
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Tags.EntryTag
  alias Revix.Tags.Tag
  alias Revix.Traces.Waypoint
  import Revix.Entries.Events, only: [notifications: 0]

  @doc "Whether a fetched entry is eligible for cleanup once its grace period ends."
  def temporary?(%Entry{origin: :remote, fetched_at: %DateTime{}, id: id}) do
    Repo.exists?(from e in unused_query(), where: e.id == ^id)
  end

  def temporary?(%Entry{}), do: false

  def purge_unused(grace_hours, now \\ DateTime.utc_now())
      when is_integer(grace_hours) and grace_hours > 0 do
    cutoff = DateTime.add(now, -grace_hours * 3_600, :second)
    {:ok, {entries, image_ids}} = Repo.transact(fn -> {:ok, delete_unused(cutoff)} end)

    # After commit, so a file, broadcast or notification failure can't roll
    # back the deletion.
    Revix.Media.delete_orphaned_images(image_ids)
    Enum.each(entries, &Conversations.broadcast_to_conversation(&1, {:note_deleted, &1.id}))
    notifications().retract_entry_notifications(Enum.map(entries, & &1.uri))
    {:ok, length(entries)}
  end

  # The DELETE itself checks every reason to keep a row, so a like or reply
  # committed before it runs keeps its entry, rather than one picked out by an
  # earlier SELECT. Image links are read first: they cascade away with the
  # entry.
  defp delete_unused(cutoff) do
    image_links = Repo.all(image_links_query(cutoff))
    {_count, entries} = Repo.delete_all(select(unused_query(cutoff), [e], e))
    uris = Enum.map(entries, & &1.uri)

    # Only remote or withdrawn likes are left on a purged entry; without the
    # entry they'd only keep their authors from being purged.
    Repo.delete_all(from l in Like, where: l.object_uri in ^uris)

    {_count, linked_place_uris} =
      Repo.delete_all(from ep in EntryPlace, where: ep.entry_uri in ^uris, select: ep.place_uri)

    delete_unused_remote_places(Enum.map(entries, & &1.place_uri) ++ linked_place_uris)
    {entries, deleted_images(image_links, MapSet.new(entries, & &1.id))}
  end

  # Remote places brought in with the purged entries go too, unless an entry,
  # an entry's place link or a waypoint still points at them.
  defp delete_unused_remote_places(place_uris) do
    uris = place_uris |> Enum.reject(&is_nil/1) |> Enum.uniq()

    Repo.delete_all(
      from p in Place,
        as: :place,
        where: p.uri in ^uris and p.origin == :remote,
        where: not exists(from e in Entry, where: e.place_uri == parent_as(:place).uri),
        where: not exists(from ep in EntryPlace, where: ep.place_uri == parent_as(:place).uri),
        where: not exists(from w in Waypoint, where: w.place_uri == parent_as(:place).uri)
    )
  end

  defp image_links_query(cutoff) do
    from ei in EntryImage,
      join: e in subquery(select(unused_query(cutoff), [e], %{id: e.id})),
      on: e.id == ei.entry_id,
      select: {ei.entry_id, ei.image_id}
  end

  defp deleted_images(links, deleted_ids),
    do: for({entry_id, image_id} <- links, entry_id in deleted_ids, do: image_id)

  defp unused_query(cutoff), do: from(e in unused_query(), where: e.fetched_at < ^cutoff)

  defp unused_query do
    from e in Entry,
      as: :entry,
      where: e.origin == :remote and not is_nil(e.fetched_at),
      where: not exists(local_likes()),
      where: not exists(local_thread_entries()),
      where: not exists(companions()),
      where: not exists(local_tags()),
      where: not exists(local_follows_of_author())
  end

  defp local_likes do
    from l in Like,
      where: l.object_uri == parent_as(:entry).uri,
      where: l.origin == :local and is_nil(l.unliked_at)
  end

  defp local_thread_entries do
    from r in Entry,
      where: r.origin == :local,
      where:
        r.in_reply_to_uri == parent_as(:entry).uri or
          r.context == parent_as(:entry).uri or
          r.context == parent_as(:entry).context
  end

  defp companions, do: from(ep in EntryPerson, where: ep.entry_uri == parent_as(:entry).uri)

  defp local_tags do
    from et in EntryTag,
      join: t in Tag,
      on: t.id == et.tag_id,
      where: et.entry_id == parent_as(:entry).id and t.origin == :local
  end

  defp local_follows_of_author do
    from f in Follow,
      where: f.following_uri == parent_as(:entry).author_uri,
      where: f.origin == :local and is_nil(f.unfollowed_at) and not is_nil(f.accepted_at)
  end
end
