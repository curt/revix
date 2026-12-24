defmodule Revix.Workers.DeliverEntryWorker do
  @moduledoc """
  Sends a local entry's Create, Update, or Delete to its author's followers (for
  a reply under a non-public root, the root author's) and to the author of a
  remote parent. Drafts and replies under them send only Deletes.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  import Ecto.Query

  alias Revix.Entries.Conversations
  alias Revix.Entries.Entry
  alias Revix.{Federation, Follows, People, Repo}
  alias Revix.Media.EntryImage

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"entry_id" => id, "activity_type" => type} = args}) do
    Entry
    |> where([e], e.id == ^id)
    |> preload(^entry_preloads())
    |> Repo.one()
    |> entry_or_deleted(args)
    |> unless_draft(type)
    |> inherit_root_visibility()
    |> deliver(type, List.wrap(args["remote_parent_author_uri"]))
  end

  # An entry deleted outright is gone by the time its Delete runs, so
  # the job carries what the Delete needs, for a comment also its audience
  # (`Events.enqueue_withdrawal/1`). Without that, nothing can be sent.
  defp entry_or_deleted(%Entry{} = entry, _args), do: {:ok, entry}

  defp entry_or_deleted(
         nil,
         %{
           "activity_type" => "Delete",
           "entry_id" => id,
           "uri" => uri,
           "author_uri" => author_uri
         } = args
       ),
       do:
         {:ok,
          %Entry{
            id: id,
            uri: uri,
            author_uri: author_uri,
            audience_author: audience_author(args["audience_uri"]),
            tombstoned_at: DateTime.utc_now(:second)
          }}

  defp entry_or_deleted(nil, _args), do: {:cancel, :not_found}

  defp audience_author(nil), do: nil
  defp audience_author(uri), do: %{uri: uri}

  # A Delete reveals nothing, and an earlier Create may have gone out.
  defp unless_draft(found, "Delete"), do: found

  defp unless_draft({:ok, entry} = found, _type),
    do: found_unless(Conversations.under_draft?(entry), found)

  defp unless_draft(cancel, _type), do: cancel

  defp found_unless(true, _found), do: :draft
  defp found_unless(false, found), do: found

  # A reply is only as visible as the checkin or post its conversation hangs
  # off, and reaches that root's audience.
  defp inherit_root_visibility({:ok, %Entry{} = entry}),
    do: {:ok, Conversations.addressed_as_conversation(entry)}

  defp inherit_root_visibility(found), do: found

  defp deliver(:draft, _type, _also_to), do: :ok

  # Private and instance-only entries never leave: their audience is here.
  defp deliver({:ok, %Entry{visibility: visibility}}, _type, _also_to)
       when visibility in [:private, :instance],
       do: :ok

  defp deliver({:ok, entry}, type, also_to) do
    with {:ok, actor} <- People.get_local_person_by_uri(entry.author_uri) do
      remote_parent = remote_parent(entry)
      activity = build_activity(type, entry, remote_parent)

      entry
      |> audience_owner_uri()
      |> Follows.get_deliverable_followers()
      |> Enum.map(& &1.follower_uri)
      |> Enum.concat(parent_author_uris(remote_parent) ++ also_to)
      |> Enum.map(&Federation.resolve_inbox/1)
      |> Enum.flat_map(&resolved_inbox/1)
      |> Enum.uniq()
      |> Enum.each(&Federation.deliver(activity, &1, actor))
    end

    :ok
  end

  defp deliver(cancel, _type, _also_to), do: cancel

  defp audience_owner_uri(%Entry{audience_author: %{uri: uri}}), do: uri
  defp audience_owner_uri(%Entry{author_uri: uri}), do: uri

  defp build_activity("Create", entry, remote_parent), do: wrap_create(entry, remote_parent)
  defp build_activity("Update", entry, remote_parent), do: wrap_update(entry, remote_parent)

  defp build_activity("Delete", entry, _remote_parent) do
    %{
      "type" => "Delete",
      "id" => entry.uri <> "#delete",
      "actor" => entry.author_uri,
      "object" => Revix.ActivityPub.to_tombstone_activity(entry)
    }
    |> Revix.ActivityPub.contextify()
  end

  # A reply to an entry from another server also goes to that entry's author.
  defp remote_parent(%Entry{type: :note} = note), do: Conversations.remote_parent(note)
  defp remote_parent(_entry), do: nil

  defp parent_author_uris(nil), do: []
  defp parent_author_uris(%Entry{author_uri: uri}), do: [uri]

  defp resolved_inbox({:ok, inbox_url}), do: [inbox_url]
  defp resolved_inbox(_unresolved), do: []

  defp wrap_create(entry, remote_parent) do
    {to, cc} = Revix.ActivityPub.activity_audience(entry)
    cc = Enum.uniq(cc ++ parent_author_uris(remote_parent))

    %{
      "type" => "Create",
      "id" => entry.uri <> "#create",
      "actor" => entry.author_uri,
      "published" => format_datetime(entry.published_at_utc),
      "object" => build_object(entry, remote_parent),
      "to" => to,
      "cc" => cc
    }
    |> Revix.ActivityPub.contextify()
  end

  defp wrap_update(entry, remote_parent) do
    modified_at = entry.modified_at_utc || entry.published_at_utc
    {to, cc} = Revix.ActivityPub.activity_audience(entry)
    cc = Enum.uniq(cc ++ parent_author_uris(remote_parent))

    %{
      "type" => "Update",
      "id" => Revix.ActivityPub.update_activity_id(entry.uri),
      "actor" => entry.author_uri,
      "published" => format_datetime(modified_at),
      "object" => build_object(entry, remote_parent),
      "to" => to,
      "cc" => cc
    }
    |> Revix.ActivityPub.contextify()
  end

  defp format_datetime(nil), do: nil
  defp format_datetime(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  defp build_object(%Entry{type: :checkin} = entry, _remote_parent),
    do: Revix.ActivityPub.to_checkin_activity(entry)

  defp build_object(%Entry{type: :post} = entry, _remote_parent),
    do: Revix.ActivityPub.to_post_activity(entry)

  defp build_object(%Entry{type: :note} = entry, remote_parent),
    do: Revix.ActivityPub.to_note_activity(entry, remote_parent)

  defp entry_preloads do
    [
      :author,
      :place,
      entry_places: [:place],
      entry_images: ordered_entry_images_query(),
      tags: Revix.Entries.Query.ordered_tags_query()
    ]
  end

  defp ordered_entry_images_query do
    from(ei in EntryImage, order_by: [asc: ei.position], preload: [:image])
  end
end
