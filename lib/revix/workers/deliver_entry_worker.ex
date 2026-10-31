defmodule Revix.Workers.DeliverEntryWorker do
  use Oban.Worker, queue: :federation, max_attempts: 1

  import Ecto.Query

  alias Revix.{Federation, Follows, People, Repo}
  alias Revix.Entries.Entry
  alias Revix.Media.EntryImage

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"entry_id" => id, "activity_type" => type}}) do
    entry =
      Entry
      |> where([e], e.id == ^id)
      |> preload(^entry_preloads())
      |> Repo.one!()

    # Private and instance-only posts are never delivered to remote inboxes:
    # their audience is the author / local signed-in users, who see them in-app.
    if federated?(entry) do
      with {:ok, actor} <- People.get_local_person_by_uri(entry.author_uri) do
        activity = build_activity(type, entry)
        followers = Follows.get_followers_for_person(entry.author_uri)

        Enum.each(followers, fn follow ->
          case Federation.resolve_inbox(follow.follower_uri) do
            {:ok, inbox_url} -> Federation.deliver(activity, inbox_url, actor)
            _ -> :ok
          end
        end)
      end
    end

    :ok
  end

  defp federated?(%Entry{type: :post, visibility: visibility})
       when visibility in [:private, :instance],
       do: false

  defp federated?(_entry), do: true

  defp build_activity("Create", entry), do: wrap_create(entry)
  defp build_activity("Update", entry), do: wrap_update(entry)

  defp build_activity("Delete", entry) do
    %{
      "type" => "Delete",
      "id" => entry.uri <> "#delete",
      "actor" => entry.author_uri,
      "object" => Revix.ActivityPub.to_tombstone_activity(entry)
    }
    |> Revix.ActivityPub.contextify()
  end

  defp wrap_create(entry) do
    {to, cc} = Revix.ActivityPub.activity_audience(entry)

    %{
      "type" => "Create",
      "id" => entry.uri <> "#create",
      "actor" => entry.author_uri,
      "published" => format_datetime(entry.published_at_utc),
      "object" => build_object(entry),
      "to" => to,
      "cc" => cc
    }
    |> Revix.ActivityPub.contextify()
  end

  defp wrap_update(entry) do
    modified_at = entry.modified_at_utc || entry.published_at_utc
    {to, cc} = Revix.ActivityPub.activity_audience(entry)

    %{
      "type" => "Update",
      "id" => Revix.ActivityPub.update_activity_id(entry.uri),
      "actor" => entry.author_uri,
      "published" => format_datetime(modified_at),
      "object" => build_object(entry),
      "to" => to,
      "cc" => cc
    }
    |> Revix.ActivityPub.contextify()
  end

  defp format_datetime(nil), do: nil
  defp format_datetime(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  defp build_object(%Entry{type: :checkin} = entry),
    do: Revix.ActivityPub.to_checkin_activity(entry)

  defp build_object(%Entry{type: :post} = entry), do: Revix.ActivityPub.to_post_activity(entry)
  defp build_object(%Entry{type: :note} = entry), do: Revix.ActivityPub.to_note_activity(entry)

  defp entry_preloads do
    [
      :author,
      :place,
      entry_places: [:place],
      entry_images: ordered_entry_images_query()
    ]
  end

  defp ordered_entry_images_query do
    from(ei in EntryImage, order_by: [asc: ei.position], preload: [:image])
  end
end
