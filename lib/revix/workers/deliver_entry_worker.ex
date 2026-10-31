defmodule Revix.Workers.DeliverEntryWorker do
  @moduledoc """
  Sends a local entry's Create, Update, or Delete to its author's followers and
  to the author of a remote parent.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  import Ecto.Query

  alias Revix.Entries.Entry
  alias Revix.Entries.Notes
  alias Revix.{Federation, Follows, People, Repo}
  alias Revix.Media.EntryImage

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"entry_id" => id, "activity_type" => type} = args}) do
    Entry
    |> where([e], e.id == ^id)
    |> preload(^entry_preloads())
    |> Repo.one()
    |> entry_or_deleted(args)
    |> deliver(type)
  end

  # A checkin or post deleted outright is gone by the time its Delete runs, so
  # the job carries what the Delete needs. Without that, nothing can be sent.
  defp entry_or_deleted(%Entry{} = entry, _args), do: {:ok, entry}

  defp entry_or_deleted(nil, %{
         "activity_type" => "Delete",
         "entry_id" => id,
         "uri" => uri,
         "author_uri" => author_uri
       }),
       do:
         {:ok,
          %Entry{
            id: id,
            uri: uri,
            author_uri: author_uri,
            tombstoned_at: DateTime.utc_now(:second)
          }}

  defp entry_or_deleted(nil, _args), do: {:cancel, :not_found}

  defp deliver({:ok, entry}, type) do
    # Private and instance-only posts are never delivered to remote inboxes:
    # their audience is the author / local signed-in users, who see them in-app.
    if federated?(entry) do
      with {:ok, actor} <- People.get_local_person_by_uri(entry.author_uri) do
        remote_parent = remote_parent(entry)
        activity = build_activity(type, entry, remote_parent)

        entry.author_uri
        |> Follows.get_deliverable_followers()
        |> Enum.map(& &1.follower_uri)
        |> Enum.concat(parent_author_uris(remote_parent))
        |> Enum.map(&Federation.resolve_inbox/1)
        |> Enum.flat_map(&resolved_inbox/1)
        |> Enum.uniq()
        |> Enum.each(&Federation.deliver(activity, &1, actor))
      end
    end

    :ok
  end

  defp deliver(cancel, _type), do: cancel

  defp federated?(%Entry{type: :post, visibility: visibility})
       when visibility in [:private, :instance],
       do: false

  defp federated?(_entry), do: true

  defp build_activity("Create", entry, remote_parent), do: wrap_create(entry, remote_parent)
  defp build_activity("Update", entry, remote_parent), do: wrap_update(entry, remote_parent)

  # A reply to an entry from another server also goes to that entry's author.
  defp remote_parent(%Entry{type: :note} = note), do: Notes.remote_parent(note)
  defp remote_parent(_entry), do: nil

  defp parent_author_uris(nil), do: []
  defp parent_author_uris(%Entry{author_uri: uri}), do: [uri]

  defp resolved_inbox({:ok, inbox_url}), do: [inbox_url]
  defp resolved_inbox(_unresolved), do: []

  defp build_activity("Delete", entry, _remote_parent) do
    %{
      "type" => "Delete",
      "id" => entry.uri <> "#delete",
      "actor" => entry.author_uri,
      "object" => Revix.ActivityPub.to_tombstone_activity(entry)
    }
    |> Revix.ActivityPub.contextify()
  end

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
