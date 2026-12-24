defmodule Revix.AppReplies do
  @moduledoc """
  Posts replies for the app API, each once however often the app retries it.

  An app that never saw the answer to a request sends it again with the same
  idempotency key. For a day, the same key from the same sign-in returns the
  reply it first posted, whatever else the request says.
  """

  import Ecto.Query

  alias Revix.AppReplies.Key
  alias Revix.Entries.{Conversations, Notes, Reader}
  alias Revix.Repo

  @key_lifetime_s 86_400
  @fields ~w(content published_tz)

  @doc """
  Replies to entry `parent_id` with `attrs`' `"content"` and
  `"published_tz"`, in the thread of the conversation it belongs to.

  `urls` holds the web layer's `:note_uri` and `:note_url` builders. Opts:
  `:once`, a `{grant_id, key}` to post at most once, and `:now`.

  Returns `{:ok, note}`, with its author, images and parent loaded,
  `{:error, :not_found}` when the person may not see the parent,
  `{:error, :not_published}` under a draft, or `{:error, changeset}`.
  """
  def create_reply(scope, parent_id, attrs, urls, opts \\ []) do
    once = Keyword.get(opts, :once)
    now = now(opts)

    with {:ok, parent, root} <- Reader.get_with_root(parent_id, scope) do
      once
      |> first_reply(now)
      |> or_post(once, now, fn ->
        Notes.create_reply(
          scope,
          parent,
          Map.take(attrs, @fields),
          urls.note_uri,
          urls.note_url,
          context: Conversations.thread_uri(root),
          announce: false
        )
      end)
    end
  end

  @doc "Deletes keys too old to count. Returns `{:ok, count}`."
  def purge_expired_keys(opts \\ []) do
    {count, _} = Key |> expired(now(opts)) |> Repo.delete_all()
    {:ok, count}
  end

  defp or_post(nil, once, now, post) do
    fn -> with {:ok, note} <- post.(), do: remember(once, note, now) end
    |> Repo.transact()
    |> posted(once, now)
  end

  defp or_post(note, _once, _now, _post), do: {:ok, loaded(note)}

  # Told to others only once it's committed.
  defp posted({:ok, note}, _once, _now) do
    {:ok, note} = Notes.announce_note_created(note)
    {:ok, loaded(note)}
  end

  defp posted({:error, :already_posted}, once, now),
    do: {:ok, once |> first_reply(now) |> loaded()}

  defp posted({:error, changeset}, _once, _now), do: {:error, changeset}

  # A request racing this one waits here on the unique index until this one
  # commits, then drops its own note.
  defp remember(nil, note, _now), do: {:ok, note}

  defp remember({grant_id, key} = once, note, now) do
    once |> keys() |> expired(now) |> Repo.delete_all()

    %Key{grant_id: grant_id, key: key, entry_id: note.id, inserted_at: now}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint([:grant_id, :key])
    |> Repo.insert()
    |> remembered(note)
  end

  defp remembered({:ok, _key}, note), do: {:ok, note}
  defp remembered({:error, _taken}, _note), do: {:error, :already_posted}

  defp first_reply(nil, _now), do: nil

  defp first_reply(once, now) do
    once
    |> keys()
    |> where([k], k.inserted_at > ^cutoff(now))
    |> join(:inner, [k], e in assoc(k, :entry))
    |> select([_k, e], e)
    |> Repo.one()
  end

  defp loaded(note), do: note |> Conversations.preload_for_display() |> Repo.preload(:in_reply_to)

  defp keys({grant_id, key}), do: where(Key, [k], k.grant_id == ^grant_id and k.key == ^key)
  defp expired(query, now), do: where(query, [k], k.inserted_at <= ^cutoff(now))
  defp cutoff(now), do: DateTime.add(now, -@key_lifetime_s)
  defp now(opts), do: Keyword.get_lazy(opts, :now, fn -> DateTime.utc_now(:second) end)
end
