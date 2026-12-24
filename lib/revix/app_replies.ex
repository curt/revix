defmodule Revix.AppReplies do
  @moduledoc """
  Posts replies for the app API, each once however often the app retries it
  with the same key (`Revix.AppIdempotency`).
  """

  alias Revix.AppIdempotency
  alias Revix.Entries.{Conversations, Notes, Reader}
  alias Revix.Repo

  @fields ~w(content published_tz)

  @doc """
  Replies to entry `parent_id` with `attrs`' `"content"` and
  `"published_tz"`, in the thread of the conversation it belongs to.

  `urls` holds the web layer's `:note_uri` and `:note_url` builders. Opts:
  `:once`, a `{grant_id, key}` to post at most once, and `:now`.

  Returns `{:ok, note}`, with its author, images and parent loaded,
  `{:error, :not_found}` when the person may not see the parent,
  `{:error, :not_published}` under a draft, `{:error, changeset}`, or an
  error from `Revix.AppIdempotency`.
  """
  def create_reply(scope, parent_id, attrs, urls, opts \\ []) do
    with {:ok, parent, root} <- Reader.get_with_root(parent_id, scope) do
      opts
      |> Keyword.get(:once)
      |> AppIdempotency.run(
        :note,
        opts,
        &save(fn -> post(scope, parent, root, attrs, urls) end, &1)
      )
      |> posted()
    end
  end

  defp save(post, remember),
    do: Repo.transact(fn -> with({:ok, note} <- post.(), do: remember.(note)) end)

  defp post(scope, parent, root, attrs, urls) do
    Notes.create_reply(
      scope,
      parent,
      Map.take(attrs, @fields),
      urls.note_uri,
      urls.note_url,
      context: Conversations.thread_uri(root),
      announce: false
    )
  end

  # Told to others only once it's committed.
  defp posted({:ok, note}) do
    {:ok, note} = Notes.announce_note_created(note)
    {:ok, loaded(note)}
  end

  defp posted({:repeat, note}), do: {:ok, loaded(note)}
  defp posted(error), do: error

  defp loaded(note), do: note |> Conversations.preload_for_display() |> Repo.preload(:in_reply_to)
end
