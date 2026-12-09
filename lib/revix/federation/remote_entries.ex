defmodule Revix.Federation.RemoteEntries do
  @moduledoc """
  Pulls a remote entry in by URL at the owner's request.

  The URL may be the object's id or a permalink that answers ActivityPub
  requests with the object (or a redirect to it). Only public Notes, Articles
  and Events are stored, along with their author. A fetched entry is marked
  with `fetched_at` so it can be purged later if nobody here interacts with
  it, unless it replies into a conversation already stored here, in which case
  it's kept as if it had been delivered. A remote entry that's already stored
  is fetched again and updated from the original.
  """

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.Entries.Inbound
  alias Revix.Federation
  alias Revix.Federation.Actors
  alias Revix.Workers.ImportRemoteLikesWorker
  alias Revix.Workers.InboundNoteHelpers
  alias Revix.Workers.LocalUriResolver

  @entry_types ~w[Note Article Event]
  @public ["https://www.w3.org/ns/activitystreams#Public", "as:Public", "Public"]

  @doc """
  Returns `{:ok, entry}` for an entry it just stored, `{:updated, entry}` for
  a stored remote entry it fetched again, `{:stale, entry, reason}` for a
  stored remote entry it couldn't fetch again (the stored copy is left as it
  was), `{:existing, entry}` for an entry from this site, which is never
  fetched, or `{:error, reason}`.

  Options: `:now`, the fetch time (defaults to the current time).
  """
  def fetch_entry(input, opts \\ [])

  def fetch_entry(input, opts) when is_binary(input) do
    url = String.trim(input)

    with :ok <- check_url(URI.parse(url)) do
      url
      |> LocalUriResolver.resolve()
      |> Entries.get_entry_by_uri()
      |> stored_or_fetch(url, opts)
    end
  end

  def fetch_entry(_input, _opts), do: {:error, :invalid_url}

  defp check_url(%URI{scheme: scheme, host: host})
       when scheme in ["http", "https"] and is_binary(host) and host != "",
       do: :ok

  defp check_url(_uri), do: {:error, :invalid_url}

  # This site's own entries are never fetched. A stored remote one is, again,
  # just like one that isn't stored yet.
  defp stored_or_fetch({:ok, %Entry{origin: :local} = entry}, _url, _opts),
    do: {:existing, entry}

  defp stored_or_fetch(lookup, url, opts) do
    with :ok <- Federation.fetchable(url),
         {:ok, object} <- Federation.fetch_object(url),
         :ok <- Federation.fetchable(object["id"]) do
      object["id"]
      |> Entries.get_entry_by_uri()
      |> stored_or_import(object, opts)
    end
    |> kept_on_error(lookup)
  end

  defp stored_or_import(lookup, object, opts) do
    with :ok <- entry_type(object["type"]),
         :ok <- public(object),
         {:ok, author_uri} <- author_uri(object["attributedTo"]),
         {:ok, _author} <- Actors.get_or_fetch_person_by_uri(author_uri) do
      lookup
      |> store(object, author_uri, opts)
      |> tap(&import_likes(&1, object["likes"]))
    end
    |> kept_on_error(lookup)
  end

  # A stored entry whose refetch failed is left as it was and still returned.
  defp kept_on_error({:error, reason}, {:ok, %Entry{} = stored}), do: {:stale, stored, reason}
  defp kept_on_error(result, _lookup), do: result

  # The likes are read in the background, since each liker may need fetching.
  defp import_likes({result, entry}, likes) when result in [:ok, :updated] and not is_nil(likes),
    do: ImportRemoteLikesWorker.enqueue(entry.uri, likes)

  defp import_likes(_stored, _likes), do: :ok

  defp store({:error, :not_found}, object, author_uri, opts),
    do: Inbound.import_note(object, author_uri, import_opts(object, opts))

  # An update leaves `fetched_at` as it was, so a delivered entry stays and a
  # fetched one keeps its grace period. The options apply only if the entry
  # was purged since it was looked up, so it's imported as on a first fetch.
  defp store({:ok, _stored}, object, author_uri, opts) do
    object
    |> LocalUriResolver.normalize_note()
    |> Inbound.update_note(author_uri, import_opts(object, opts))
    |> updated()
  end

  defp import_opts(object, opts),
    do: [fetched_at: fetched_at(object, opts), broadcast_feed: false]

  defp updated({:ok, entry}), do: {:updated, entry}
  defp updated(error), do: error

  defp entry_type(type) when type in @entry_types, do: :ok
  defp entry_type(_type), do: {:error, :unsupported_type}

  # Addressing isn't stored, so only objects anyone may read are kept.
  defp public(object) do
    (List.wrap(object["to"]) ++ List.wrap(object["cc"]))
    |> Enum.any?(&(&1 in @public))
    |> ok_if_public()
  end

  defp ok_if_public(true), do: :ok
  defp ok_if_public(false), do: {:error, :not_public}

  defp author_uri(uri) when is_binary(uri), do: {:ok, uri}
  defp author_uri(%{"id" => uri}) when is_binary(uri), do: {:ok, uri}
  defp author_uri([first | _]), do: author_uri(first)
  defp author_uri(_attributed_to), do: {:error, :no_author}

  # A reply into a conversation that stays here is kept as if delivered.
  defp fetched_at(object, opts) do
    object
    |> LocalUriResolver.normalize_note()
    |> InboundNoteHelpers.fetched_at(false, Keyword.get(opts, :now, DateTime.utc_now()))
  end
end
