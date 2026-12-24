defmodule Revix.Notifications do
  @moduledoc """
  Subscriber email notifications.

  Every local person with a verified email (`origin: :local`, `confirmed_at` set)
  is a subscriber. Their `notification_schedule` (`:hourly | :daily | :weekly |
  :monthly | :none`, default `:daily`) controls how often a digest is delivered.

  Events are captured at emit time as `Notification` rows (write-on-emit); a
  per-cadence Oban cron job batches each subscriber's unsent rows into one digest
  email (`Notifications.Digests`). When a published entry is edited, its unsent rows have their summary
  and url rewritten (`refresh_entry_notifications/1`), so a digest reflects the
  latest snippet; when it is deleted, they are dropped
  (`retract_entry_notifications/1`). The emit helpers are best-effort and never raise, so a
  notification failure cannot break entry/like creation.
  """

  import Ecto.Query

  require Logger

  alias Revix.Entries.{Entry, PushWindow}
  alias Revix.EntryPeople
  alias Revix.EntryPeople.EntryPerson
  alias Revix.Follows
  alias Revix.Likes
  alias Revix.Likes.Like
  alias Revix.Notifications.Notification
  alias Revix.People.Person
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Snippet

  @behaviour Revix.Notifications.Behaviour

  @summary_max 140
  @default_ancestor_depth_limit 20

  ## Preferences

  @doc """
  Sets the person's notification cadence. Mirrors `Revix.People.set_person_role/2`.
  """
  def set_schedule(%Person{} = person, schedule) when is_atom(schedule) or is_binary(schedule) do
    person
    |> Person.notification_changeset(%{notification_schedule: schedule})
    |> Repo.update()
  end

  @doc "Turns one kind of optional email off for the person."
  def unsubscribe(%Person{} = person, :digest), do: set_schedule(person, :none)

  ## Emit

  @impl true
  def notify_new_entry(%Entry{} = entry) do
    entry = Repo.preload(entry, :author)
    recipients = new_entry_recipients(entry)

    Enum.each(recipients, fn {recipient_uri, type} ->
      emit(
        recipient_uri,
        type,
        entry.uri,
        entry.author_uri,
        new_entry_summary(type, entry),
        entry.url
      )
    end)

    :ok
  end

  @impl true
  def notify_like(%Like{} = like) do
    recipients =
      like.object_uri
      |> ancestor_chain()
      |> ancestor_authors()
      |> Enum.reject(&(&1 == like.author_uri))
      |> eligible_recipient_uris()

    summary = actor_summary(like.author_uri, "liked a post in a conversation you're part of")

    Enum.each(recipients, fn recipient_uri ->
      # Subject is the liked object, not the Like activity: a recipient gets one
      # row per post, however many people like it.
      emit(
        recipient_uri,
        :like,
        like.object_uri,
        like.author_uri,
        summary,
        entry_url(like.object_uri)
      )
    end)

    :ok
  end

  @impl true
  def notify_reply(%Entry{} = note) do
    chain = ancestor_chain(note.in_reply_to_uri)

    recipients =
      (ancestor_authors(chain) ++ root_companion_uris(chain) ++ thread_liker_uris(chain))
      |> Enum.uniq()
      |> Enum.reject(&(&1 == note.author_uri))
      |> eligible_recipient_uris()

    summary = actor_summary(note.author_uri, "replied in a conversation you're part of")

    Enum.each(recipients, fn recipient_uri ->
      emit(recipient_uri, :reply, note.uri, note.author_uri, summary, note.url)
    end)

    :ok
  end

  @impl true
  def notify_registration(%Person{} = new_person) do
    recipients =
      owner_uris()
      |> Enum.reject(&(&1 == new_person.uri))
      |> eligible_recipient_uris()

    summary = "#{display_name(new_person)} joined"

    Enum.each(recipients, fn recipient_uri ->
      emit(recipient_uri, :registration, new_person.uri, new_person.uri, summary, new_person.url)
    end)

    :ok
  end

  @doc """
  Notifies a person who was just tagged as a companion on `entry_person`'s entry.

  Called from `Revix.EntryPeople.add_companion/3`. A no-op while the entry is a
  draft — `notify_entry_companions/1` covers the tag once the entry is published.
  """
  @impl true
  def notify_companion_tag(%EntryPerson{type: :companion} = entry_person) do
    case Repo.one(from e in Entry, where: e.uri == ^entry_person.entry_uri, preload: [:author]) do
      nil -> :ok
      entry -> emit_companion_tag(entry, entry_person.person_uri)
    end
  end

  def notify_companion_tag(_), do: :ok

  @doc """
  Notifies every companion already attached to `entry`. Called when a draft with
  companions is published, so tags added before publication still reach people.
  """
  @impl true
  def notify_entry_companions(%Entry{} = entry) do
    entry = Repo.preload(entry, :author)

    entry.uri
    |> EntryPeople.get_companions_for_entry()
    |> Enum.each(fn ep -> emit_companion_tag(entry, ep.person_uri) end)

    :ok
  end

  @doc """
  Drops a not-yet-delivered companion-tag notification for a companion who has
  since been removed. Called from `Revix.EntryPeople.remove_companion/3`.

  A tag is revocable state (unlike a like or reply), so a pending row must not
  outlive the association. Already-sent rows are left alone.
  """
  @impl true
  def retract_companion_tag(entry_uri, person_uri)
      when is_binary(entry_uri) and is_binary(person_uri) do
    Repo.delete_all(
      from n in Notification,
        where:
          n.type == :companion_tag and n.subject_uri == ^entry_uri and
            n.recipient_uri == ^person_uri and is_nil(n.sent_at)
    )

    :ok
  end

  @doc """
  Rewrites the `summary` and `url` of `entry`'s not-yet-delivered rows after an
  edit, so a digest never ships a stale snippet. Called from `Revix.Entries` on
  every published post/checkin update.

  Only the snippet-bearing types are touched; like/reply/registration summaries
  don't quote the entry. Sent rows and `inserted_at` are left alone, so the
  settling lag is not restarted. Best-effort: never raises.
  """
  @impl true
  def refresh_entry_notifications(%Entry{} = entry) do
    entry = Repo.preload(entry, :author)

    for type <- [:owner_entry, :followed_entry, :companion_tag] do
      Repo.update_all(
        from(n in Notification,
          where: n.subject_uri == ^entry.uri and n.type == ^type and is_nil(n.sent_at)
        ),
        set: [summary: summary_for(type, entry), url: entry.url]
      )
    end

    :ok
  rescue
    error ->
      Logger.warning(
        "notification refresh crashed: subject=#{entry.uri} #{Exception.message(error)}"
      )

      :ok
  end

  @doc """
  Drops every not-yet-delivered row about the entries in `entry_uris` once they
  have been deleted or tombstoned, so a digest never links to something that is
  gone. Called from `Revix.Entries` for any deleted entry type (local deletes,
  tombstones, and remote note deletes) and from `Revix.People` when a remote
  person and all their entries are removed.

  Covers all types whose subject is the entry (posts/checkins, replies, likes of
  it). Sent rows are left alone. Best-effort: never raises.
  """
  @impl true
  def retract_entry_notifications(entry_uris) when is_list(entry_uris) do
    Repo.delete_all(
      from n in Notification, where: n.subject_uri in ^entry_uris and is_nil(n.sent_at)
    )

    :ok
  rescue
    error ->
      Logger.warning(
        "notification retract crashed: subjects=#{inspect(entry_uris)} " <>
          Exception.message(error)
      )

      :ok
  end

  @impl true
  def retract_actor_notifications(actor_uri) when is_binary(actor_uri) do
    Repo.delete_all(
      from n in Notification, where: n.actor_uri == ^actor_uri and is_nil(n.sent_at)
    )

    :ok
  rescue
    error ->
      Logger.warning(
        "notification retract crashed: actor=#{inspect(actor_uri)} " <> Exception.message(error)
      )

      :ok
  end

  # Only published entries notify, and only within the push window; the author
  # tagging themselves does not.
  defp emit_companion_tag(%Entry{published_at_utc: nil}, _person_uri), do: :ok

  defp emit_companion_tag(%Entry{author_uri: author_uri}, person_uri)
       when person_uri == author_uri,
       do: :ok

  defp emit_companion_tag(%Entry{} = entry, person_uri),
    do: entry |> PushWindow.open?() |> emit_open_companion_tag(entry, person_uri)

  defp emit_open_companion_tag(false, _entry, _person_uri), do: :ok

  defp emit_open_companion_tag(true, entry, person_uri) do
    for recipient_uri <- eligible_recipient_uris([person_uri]) do
      emit(
        recipient_uri,
        :companion_tag,
        entry.uri,
        entry.author_uri,
        companion_tag_summary(entry),
        entry.url
      )
    end

    :ok
  end

  # Low-level: insert one row, idempotent on (recipient, type, subject). Never raises.
  defp emit(recipient_uri, type, subject_uri, actor_uri, summary, url) do
    %Notification{}
    |> Notification.create_changeset(%{
      recipient_uri: recipient_uri,
      type: type,
      subject_uri: subject_uri,
      actor_uri: actor_uri,
      summary: summary,
      url: url
    })
    |> Repo.insert(
      on_conflict: :nothing,
      conflict_target: [:recipient_uri, :type, :subject_uri]
    )
    |> case do
      {:ok, _} ->
        :ok

      {:error, changeset} ->
        Logger.warning(
          "notification emit failed: type=#{type} recipient=#{recipient_uri} " <>
            "subject=#{subject_uri} errors=#{inspect(changeset.errors)}"
        )

        :ok
    end
  rescue
    error ->
      Logger.warning(
        "notification emit crashed: type=#{type} recipient=#{recipient_uri} " <>
          "subject=#{subject_uri} #{Exception.message(error)}"
      )

      :ok
  end

  ## Recipient resolution

  defp new_entry_recipients(%Entry{} = entry) do
    owner = owner_entry_recipients(entry)
    owner_set = MapSet.new(owner, fn {uri, _type} -> uri end)

    followed =
      entry
      |> followed_entry_recipients()
      |> Enum.reject(fn {uri, _type} -> MapSet.member?(owner_set, uri) end)

    owner ++ followed
  end

  # Every local person hears of the owner's entries they may see; followers-only
  # ones reach followers through `followed_entry_recipients/1`.
  defp owner_entry_recipients(%Entry{author: %Person{role: :owner, origin: :local}} = entry)
       when entry.type in [:post, :checkin] and entry.visibility in [:public, :instance] do
    case entry.published_at_utc do
      nil ->
        []

      _ ->
        for uri <- eligible_recipient_uris(all_subscriber_uris(entry.author_uri)),
            do: {uri, :owner_entry}
    end
  end

  defp owner_entry_recipients(_entry), do: []

  defp followed_entry_recipients(%Entry{} = entry) do
    follower_uris =
      entry.author_uri
      |> Follows.get_followers_for_person()
      |> Enum.map(& &1.follower_uri)
      |> Enum.reject(&(&1 == entry.author_uri))

    for uri <- eligible_recipient_uris(follower_uris), do: {uri, :followed_entry}
  end

  # All local confirmed subscribers except `except_uri`; caller passes through
  # `eligible_recipient_uris/1` for the `:none` filter.
  defp all_subscriber_uris(except_uri) do
    Repo.all(
      from p in Person,
        where: p.origin == :local and not is_nil(p.confirmed_at) and p.uri != ^except_uri,
        select: p.uri
    )
  end

  defp owner_uris do
    Repo.all(
      from p in Person,
        where: p.origin == :local and p.role == :owner,
        select: p.uri
    )
  end

  # One query: keep only local, confirmed, opted-in recipients.
  defp eligible_recipient_uris([]), do: []

  defp eligible_recipient_uris(candidate_uris) do
    uris = Enum.uniq(candidate_uris)

    Repo.all(
      from p in Person,
        where:
          p.uri in ^uris and p.origin == :local and not is_nil(p.confirmed_at) and
            p.notification_schedule != :none,
        select: p.uri
    )
  end

  # Walk `in_reply_to_uri` from `entry_uri` up to the root, returning
  # `[{uri, author_uri}, ...]` ordered from the given entry to the root.
  defp ancestor_chain(nil), do: []
  defp ancestor_chain(entry_uri), do: ancestor_chain(entry_uri, 0, [])

  defp ancestor_chain(nil, _depth, acc), do: Enum.reverse(acc)

  defp ancestor_chain(uri, depth, acc) do
    if depth >= ancestor_depth_limit() do
      Enum.reverse(acc)
    else
      case Repo.one(
             from e in Entry,
               where: e.uri == ^uri,
               select: {e.uri, e.author_uri, e.in_reply_to_uri}
           ) do
        nil ->
          Enum.reverse(acc)

        {self_uri, author_uri, parent_uri} ->
          ancestor_chain(parent_uri, depth + 1, [{self_uri, author_uri} | acc])
      end
    end
  end

  defp ancestor_authors(chain), do: chain |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

  # Companions tagged on the root entry of the thread.
  defp root_companion_uris([]), do: []

  defp root_companion_uris(chain) do
    {root_uri, _author_uri} = List.last(chain)
    root_uri |> EntryPeople.get_companions_for_entry() |> Enum.map(& &1.person_uri)
  end

  # Local people who liked any entry in the thread — an interaction that also
  # earns them notifications about subsequent comments.
  defp thread_liker_uris([]), do: []

  defp thread_liker_uris(chain) do
    chain |> Enum.map(&elem(&1, 0)) |> Likes.liker_uris_for_objects()
  end

  defp ancestor_depth_limit do
    Application.get_env(:revix, :notification_ancestor_depth_limit, @default_ancestor_depth_limit)
  end

  ## Summaries (built at emit time; rewritten on edit while unsent)

  defp summary_for(:companion_tag, %Entry{} = entry), do: companion_tag_summary(entry)
  defp summary_for(type, %Entry{} = entry), do: new_entry_summary(type, entry)

  defp new_entry_summary(:owner_entry, %Entry{} = entry),
    do: "#{entry_author_name(entry)} published a #{entry_noun(entry)}#{entry_snippet(entry)}"

  defp new_entry_summary(:followed_entry, %Entry{} = entry),
    do: "#{entry_author_name(entry)} posted a #{entry_noun(entry)}#{entry_snippet(entry)}"

  defp actor_summary(actor_uri, verb_phrase),
    do: "#{display_name_by_uri(actor_uri)} #{verb_phrase}"

  defp companion_tag_summary(%Entry{} = entry),
    do: "#{entry_author_name(entry)} tagged you on a #{entry_noun(entry)}#{entry_snippet(entry)}"

  # notify_new_entry only fires for :post and :checkin.
  defp entry_noun(%Entry{type: :checkin}), do: "check-in"
  defp entry_noun(%Entry{type: :post}), do: "post"

  # ": <place> — <title> — <body excerpt>" — each part included only when present.
  defp entry_snippet(%Entry{} = entry) do
    case Enum.reject(
           [entry_place_name(entry), entry_title(entry), entry_body_excerpt(entry)],
           &is_nil/1
         ) do
      [] -> ""
      parts -> ": " <> Enum.join(parts, " — ")
    end
  end

  defp entry_place_name(%Entry{type: :checkin, place_uri: uri}) when is_binary(uri) do
    case Repo.one(from p in Place, where: p.uri == ^uri, select: p.name) do
      name when is_binary(name) and name != "" -> name
      _ -> nil
    end
  end

  defp entry_place_name(_entry), do: nil

  defp entry_title(%Entry{name: name}) when is_binary(name) and name != "", do: name
  defp entry_title(_entry), do: nil

  defp entry_body_excerpt(%Entry{content: content}) when is_binary(content) and content != "" do
    case Snippet.snippify(content, @summary_max) do
      "" -> nil
      snippet -> Snippet.smarten(snippet)
    end
  end

  defp entry_body_excerpt(_entry), do: nil

  defp entry_author_name(%Entry{author: %Person{} = author}), do: display_name(author)
  defp entry_author_name(%Entry{author_uri: uri}), do: display_name_by_uri(uri)

  defp display_name(%Person{display_name: name}) when is_binary(name) and name != "", do: name

  defp display_name(%Person{username: username}) when is_binary(username) and username != "",
    do: username

  defp display_name(%Person{uri: uri}), do: uri

  defp display_name_by_uri(nil), do: "Someone"

  defp display_name_by_uri(uri) do
    case Repo.one(from p in Person, where: p.uri == ^uri) do
      nil -> uri
      person -> display_name(person)
    end
  end

  # The liked object always exists here (a recipient is only produced when
  # `ancestor_chain/1` resolves it), and `entries.url` is NOT NULL.
  defp entry_url(entry_uri) do
    Repo.one(from e in Entry, where: e.uri == ^entry_uri, select: e.url) || entry_uri
  end
end
