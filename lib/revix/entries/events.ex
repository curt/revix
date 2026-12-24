defmodule Revix.Entries.Events do
  @moduledoc false
  # Side effects shared by Revix.Entries and its submodules: PubSub broadcasts,
  # outbound delivery, and subscriber notifications.
  alias Revix.Entries.{Entry, PushWindow}
  alias Revix.People.Person
  alias Revix.Workers.DeliverEntryWorker

  def broadcast_context(context_uri, event) do
    Phoenix.PubSub.broadcast(Revix.PubSub, "context:#{context_uri}", event)
  end

  def broadcast_feed(event) do
    Phoenix.PubSub.broadcast(Revix.PubSub, "feed", event)
  end

  # Single chokepoint for outbound federation delivery. Every publish path lands
  # here exactly once (LiveView flows call it after their transaction commits via
  # `enqueue_delivery/2`; simpler flows via `Entries.maybe_deliver/3`), so the
  # subscriber-notification trigger lives here too.
  # Private entries are never federated nor announced to subscribers, but
  # publishing one tells its companions, and a deleted one's pending
  # notifications still go. Edits past the push window stay local; other
  # servers pull them.
  def enqueue_deliver_entry(%Entry{visibility: :private} = entry, "Delete"),
    do: maybe_notify_subscribers(entry, "Delete")

  def enqueue_deliver_entry(%Entry{visibility: :private, type: type} = entry, "Create")
      when type in [:post, :checkin] do
    notifications().notify_entry_companions(entry)
    :ok
  end

  def enqueue_deliver_entry(%Entry{visibility: :private}, _type), do: :ok

  def enqueue_deliver_entry(entry, "Update"),
    do: entry |> PushWindow.open?() |> deliver_update(entry)

  def enqueue_deliver_entry(entry, type), do: deliver_and_notify(entry, type)

  defp deliver_update(true, entry), do: deliver_and_notify(entry, "Update")
  defp deliver_update(false, _entry), do: :ok

  @doc """
  Enqueues the Delete of a comment whose row, parent and root are gone, naming
  whom the worker can no longer look up. See `Conversations.withdrawals/2`.
  """
  def enqueue_withdrawal({%Entry{} = note, remote_parent}) do
    note
    |> delivery_args("Delete")
    |> Map.merge(%{
      "audience_uri" => author_uri(note.audience_author),
      "remote_parent_author_uri" => author_uri(remote_parent)
    })
    |> DeliverEntryWorker.new()
    |> Oban.insert()
  end

  defp author_uri(%Entry{author_uri: uri}), do: uri
  defp author_uri(%Person{uri: uri}), do: uri
  defp author_uri(nil), do: nil

  defp deliver_and_notify(entry, type) do
    entry
    |> delivery_args(type)
    |> DeliverEntryWorker.new()
    |> Oban.insert()

    maybe_notify_subscribers(entry, type)
  end

  # A Delete carries the entry's uri and author, since a checkin or post deleted
  # outright no longer has a row for the worker to load.
  defp delivery_args(entry, "Delete" = type),
    do: %{
      "entry_id" => entry.id,
      "activity_type" => type,
      "uri" => entry.uri,
      "author_uri" => entry.author_uri
    }

  defp delivery_args(entry, type), do: %{"entry_id" => entry.id, "activity_type" => type}

  # Subscriber notifications for checkins/posts. First publication notifies (and
  # fans out to any companions attached while the entry was still a draft); a
  # later edit rewrites the snippet on rows that haven't been delivered yet. A
  # deletion of any entry type (comments included) drops its undelivered rows.
  def maybe_notify_subscribers(%Entry{type: type} = entry, "Create")
      when type in [:post, :checkin] do
    notifications().notify_new_entry(entry)
    notifications().notify_entry_companions(entry)
    :ok
  end

  def maybe_notify_subscribers(%Entry{type: type} = entry, "Update")
      when type in [:post, :checkin] do
    notifications().refresh_entry_notifications(entry)
    :ok
  end

  def maybe_notify_subscribers(%Entry{} = entry, "Delete") do
    notifications().retract_entry_notifications([entry.uri])
    :ok
  end

  def maybe_notify_subscribers(_entry, _type), do: :ok

  def notifications, do: Application.get_env(:revix, :notifications_impl, Revix.Notifications)

  def tap_ok({:ok, value} = result, fun) do
    fun.(value)
    result
  end

  def tap_ok(result, _fun), do: result
end
