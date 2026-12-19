defmodule Revix.Notifications.Digests do
  @moduledoc """
  Sends each subscriber's pending notifications as one digest email per run
  of their schedule, then purges what was sent long ago.
  """

  import Ecto.Query

  require Logger

  alias Revix.Entries.Entry
  alias Revix.Notifications.DigestNotifier
  alias Revix.Notifications.Notification
  alias Revix.People.Person
  alias Revix.Repo

  @default_send_offset_minutes 30

  @doc """
  Builds and delivers one digest email per subscriber on `schedule` who has
  unsent notifications older than the send offset. Stamps `sent_at` on delivery.

  `deps` accepts:
    * `:notifier` - module with `build/3` (default `DigestNotifier`)
    * `:mailer` - module with `deliver/1` (default `Revix.Mailer`)
    * `:settings_url` - absolute URL to the notification settings page
    * `:unsubscribe_url_fn` - person id -> signed one-click unsubscribe URL
    * `:site_title` - display name for the subject line
    * `:send_offset_minutes` - override the configured settling lag
      (`config :revix, :notifications, send_offset_minutes:`)
  """
  def deliver(schedule, now \\ DateTime.utc_now(), deps \\ []) when is_atom(schedule) do
    notifier = Keyword.get(deps, :notifier, DigestNotifier)
    mailer = Keyword.get(deps, :mailer, Revix.Mailer)
    offset = Keyword.get(deps, :send_offset_minutes, send_offset_minutes())
    cutoff = DateTime.add(now, -offset, :minute)

    schedule
    |> subscribers_for_schedule()
    |> Enum.reduce(%{sent: 0, skipped: 0}, fn subscriber, acc ->
      deliver_one(
        subscriber,
        pending_for(subscriber.uri, cutoff),
        now,
        notifier,
        mailer,
        deps,
        acc
      )
    end)
  end

  defp deliver_one(_subscriber, [], _now, _notifier, _mailer, _deps, acc),
    do: %{acc | skipped: acc.skipped + 1}

  defp deliver_one(subscriber, pending, now, notifier, mailer, deps, acc) do
    notifications = pending |> dedupe_by_subject() |> sort_for_digest()
    email = notifier.build(subscriber, notifications, run_context(deps))

    case mailer.deliver(email) do
      {:ok, _} ->
        # Stamp every pending row, including any collapsed by dedupe, so a
        # subject never resurfaces in a later digest.
        stamp_sent(Enum.map(pending, & &1.id), now)
        %{acc | sent: acc.sent + 1}

      other ->
        log_digest_failure(subscriber.uri, length(pending), other)
        %{acc | skipped: acc.skipped + 1}
    end
  rescue
    # One subscriber's digest crashing (bad build, DB blip mid-stamp) must not
    # abort the batch and force Oban to re-send to everyone already delivered.
    error ->
      log_digest_failure(subscriber.uri, length(pending), error)
      %{acc | skipped: acc.skipped + 1}
  end

  defp log_digest_failure(recipient_uri, deferred, reason) do
    Logger.warning(
      "notification digest delivery failed: recipient=#{recipient_uri} " <>
        "deferred=#{deferred} #{inspect(reason)}"
    )
  end

  # A single post/checkin/like/comment must appear at most once per digest, even
  # if two emit paths produced rows about it (e.g. a followed owner's post).
  # Keep the highest-priority row per subject_uri; preserve inserted_at order.
  defp dedupe_by_subject(notifications) do
    notifications
    |> Enum.group_by(& &1.subject_uri)
    |> Enum.map(fn {_subject, rows} -> Enum.min_by(rows, &type_priority(&1.type)) end)
    |> Enum.sort_by(& &1.inserted_at, {:asc, DateTime})
  end

  # Entry rows read best in the order things happened: a checkin by when it
  # started, a post (which has no start time) by when it was published. Other
  # rows keep the order they were created in. Sections group rows by type, so
  # the two kinds of key never mix within one section.
  @entry_types [:owner_entry, :followed_entry, :companion_tag]

  defp sort_for_digest(notifications) do
    times =
      notifications
      |> Enum.filter(&(&1.type in @entry_types))
      |> Enum.map(& &1.subject_uri)
      |> entry_times()

    Enum.sort_by(notifications, &digest_time(&1, times), {:asc, DateTime})
  end

  defp entry_times([]), do: %{}

  defp entry_times(uris) do
    from(e in Entry,
      where: e.uri in ^uris,
      select: {e.uri, e.starts_at_utc, e.published_at_utc}
    )
    |> Repo.all()
    |> Map.new(fn {uri, starts_at, published_at} -> {uri, starts_at || published_at} end)
  end

  defp digest_time(%Notification{} = n, times),
    do: Map.get(times, n.subject_uri) || n.inserted_at

  defp type_priority(:owner_entry), do: 0
  defp type_priority(:followed_entry), do: 1
  defp type_priority(:companion_tag), do: 2
  defp type_priority(:reply), do: 3
  defp type_priority(:like), do: 4
  defp type_priority(:registration), do: 5

  defp run_context(deps) do
    %{
      settings_url: Keyword.get(deps, :settings_url),
      unsubscribe_url_fn: Keyword.get(deps, :unsubscribe_url_fn),
      site_title: Keyword.get(deps, :site_title, "Revix")
    }
  end

  defp subscribers_for_schedule(schedule) do
    Repo.all(
      from p in Person,
        where:
          p.origin == :local and not is_nil(p.confirmed_at) and
            p.notification_schedule == ^schedule
    )
  end

  defp pending_for(recipient_uri, cutoff) do
    Repo.all(
      from n in Notification,
        where:
          n.recipient_uri == ^recipient_uri and is_nil(n.sent_at) and
            n.inserted_at <= ^cutoff,
        order_by: [asc: n.inserted_at]
    )
  end

  defp stamp_sent(ids, now) do
    Repo.update_all(from(n in Notification, where: n.id in ^ids), set: [sent_at: now])
    :ok
  end

  defp send_offset_minutes do
    Application.get_env(:revix, :notifications)[:send_offset_minutes] ||
      @default_send_offset_minutes
  end

  @doc """
  Deletes notifications delivered more than `hours` ago. Returns `{:ok, count}`.
  """
  def purge_sent_older_than_hours(hours) when is_integer(hours) and hours > 0 do
    cutoff = DateTime.add(DateTime.utc_now(), -hours * 3600, :second)

    {count, _} =
      Repo.delete_all(
        from n in Notification, where: not is_nil(n.sent_at) and n.sent_at < ^cutoff
      )

    {:ok, count}
  end
end
