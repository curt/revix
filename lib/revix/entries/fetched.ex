defmodule Revix.Entries.Fetched do
  @moduledoc """
  Remote entries the owner fetched by URL (`fetched_at` set). They stay only
  while someone here engages with them: a local like, reply or entry in the
  same conversation, a companion, a local tag, or a local follow of the
  author. Untouched ones are purged after a grace period, after which the
  remote-people purge can drop their author too.
  """

  import Ecto.Query

  alias Revix.Entries.Entry
  alias Revix.Entries.Notes
  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.Follows.Follow
  alias Revix.Likes.Like
  alias Revix.Media.EntryImage
  alias Revix.Repo
  alias Revix.Tags.EntryTag
  alias Revix.Tags.Tag
  import Revix.Entries.Events, only: [notifications: 0]

  def purge_unused(grace_hours, now \\ DateTime.utc_now())
      when is_integer(grace_hours) and grace_hours > 0 do
    cutoff = DateTime.add(now, -grace_hours * 3_600, :second)
    entries = Repo.all(unused_query(cutoff))
    image_ids = image_ids(entries)

    Repo.transaction(fn ->
      uris = Enum.map(entries, & &1.uri)
      Repo.delete_all(from ep in EntryPlace, where: ep.entry_uri in ^uris)
      Repo.delete_all(from e in Entry, where: e.id in ^Enum.map(entries, & &1.id))
    end)

    # After commit, so a file, broadcast or notification failure can't roll
    # back the deletion.
    Revix.Media.delete_orphaned_images(image_ids)
    Enum.each(entries, &Notes.broadcast_to_conversation(&1, {:note_deleted, &1.id}))
    notifications().retract_entry_notifications(Enum.map(entries, & &1.uri))
    {:ok, length(entries)}
  end

  defp unused_query(cutoff) do
    from e in Entry,
      as: :entry,
      where: e.origin == :remote and e.fetched_at < ^cutoff,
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

  defp image_ids(entries) do
    ids = Enum.map(entries, & &1.id)
    Repo.all(from ei in EntryImage, where: ei.entry_id in ^ids, select: ei.image_id)
  end
end
