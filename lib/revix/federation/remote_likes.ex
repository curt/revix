defmodule Revix.Federation.RemoteLikes do
  @moduledoc """
  Imports the Likes listed in a remote entry's `likes` collection.

  The collection may be inline or linked, and its items may sit on the
  collection itself or on pages reached through `first` and `next`, inline or
  linked. The collection and its pages must be on the entry's host. A Like
  is taken as served only when it's inline in the entry's own object (which
  came from the entry's server) and its id is on that host. Any other Like,
  including one embedded in a fetched collection or page, which a redirect or
  a foreign `id` could have brought from elsewhere, is fetched from its id
  so its own server vouches for it. A Like counts only if it likes the entry,
  its actor is on the same host as its id, and that actor can be fetched and
  isn't blocked. Everything else is skipped.

  Reading is best effort and bounded: it stops after `max_pages` documents
  (the collection included), `max_items` items, a page it has already read,
  or the first page it can't read, and keeps what it found until then.
  `totalItems` isn't used, since a count alone says nothing about who liked
  the entry.
  """

  alias Revix.Federation
  alias Revix.Federation.Actors
  alias Revix.Likes
  alias Revix.Likes.Like

  @max_pages 5
  @max_items 200
  @collection_types ~w[Collection OrderedCollection]

  @doc """
  Stores the verified Likes in `likes_ref`, an entry's `likes` value (a URL, an
  inline collection or anything else), with `Likes.import_remote_like/1`.

  Returns `{:ok, likes}` with the likes it stored; Likes already stored here
  are left as they are and aren't returned.

  Options: `:max_pages`, `:max_items`, and `:now`, the time given to a Like
  that doesn't say when it was made.
  """
  def import_collection(entry_uri, likes_ref, opts \\ []) do
    host = host(entry_uri)
    now = Keyword.get(opts, :now, DateTime.utc_now()) |> DateTime.truncate(:second)

    likes =
      likes_ref
      |> pages(host, Keyword.get(opts, :max_pages, @max_pages))
      |> Stream.flat_map(fn {items, inline} -> Enum.map(items, &{&1, inline}) end)
      |> Stream.take(Keyword.get(opts, :max_items, @max_items))
      |> Stream.flat_map(&verified(&1, entry_uri, host))
      |> Stream.map(&Map.put(&1, :published_at_utc, &1.published_at_utc || now))
      |> Stream.map(&Likes.import_remote_like/1)
      |> Enum.flat_map(&stored/1)

    {:ok, likes}
  end

  defp stored({:ok, %Like{} = like}), do: [like]
  defp stored(_existing_or_error), do: []

  # Collections and pages

  # A document to read: `{doc, read_urls, inline}`, where `inline` says
  # it's still part of the entry's own object, or nil when there's none.
  defp open(url, host, read, _inline) when is_binary(url) do
    with false <- MapSet.member?(read, url),
         true <- host(url) == host,
         :ok <- Federation.fetchable(url),
         {:ok, doc} <- Federation.fetch_object(url) do
      {doc, MapSet.put(read, url), false}
    else
      _unreadable -> nil
    end
  end

  defp open(%{} = doc, _host, read, inline), do: {doc, read, inline}
  defp open(_ref, _host, _read, _inline), do: nil

  # The item lists of the collection and each page after it, lazily, so a
  # page is fetched only when the items before it weren't enough.
  # Each element is `{items, inline}`.
  defp pages(ref, host, max_pages),
    do: Stream.unfold({ref, MapSet.new(), max_pages, true}, &next_page(&1, host))

  defp next_page({_ref, _read, 0 = _pages_left, _inline}, _host), do: nil

  defp next_page({ref, read, left, inline}, host) do
    with {doc, read, inline} <- open(ref, host, read, inline) do
      {{items(doc), inline}, {next_ref(doc), read, left - 1, inline}}
    end
  end

  defp items(doc), do: List.wrap(doc["orderedItems"] || doc["items"])

  defp next_ref(%{"type" => type} = doc) when type in @collection_types, do: doc["first"]
  defp next_ref(doc), do: doc["next"]

  # Likes

  defp verified({item, inline}, entry_uri, host) do
    with {:ok, like} <- like_doc(item, inline and host),
         {:ok, attrs} <- like_attrs(like, entry_uri),
         {:ok, _actor} <- Actors.get_or_fetch_person_by_uri(attrs.author_uri) do
      [attrs]
    else
      _unverified -> []
    end
  end

  # A Like inline in the entry's object with an id on its host is taken as
  # served; any other is fetched from its id. `trusted_host` is false for
  # items of fetched documents.
  defp like_doc(%{"id" => id} = like, trusted_host) when is_binary(id),
    do: like_doc(host(id) == trusted_host, like, id)

  defp like_doc(id, _trusted_host) when is_binary(id), do: fetch_like(id)
  defp like_doc(_item, _trusted_host), do: :skip

  defp like_doc(true = _served_by_host, like, _id), do: {:ok, like}
  defp like_doc(false, _like, id), do: fetch_like(id)

  defp fetch_like(id) do
    with :ok <- Federation.fetchable(id), do: Federation.fetch_object(id)
  end

  defp like_attrs(%{"type" => "Like", "id" => like_uri} = like, entry_uri) do
    actor = ref_id(like["actor"])

    with ^entry_uri <- ref_id(like["object"]),
         true <- is_binary(actor) and host(actor) == host(like_uri) do
      {:ok,
       %{
         author_uri: actor,
         object_uri: entry_uri,
         like_uri: like_uri,
         published_at_utc: published(like["published"])
       }}
    else
      _mismatch -> :skip
    end
  end

  defp like_attrs(_other, _entry_uri), do: :skip

  defp ref_id(%{"id" => id}), do: id
  defp ref_id(ref), do: ref

  defp published(value) when is_binary(value), do: value |> DateTime.from_iso8601() |> utc()
  defp published(_value), do: nil

  defp utc({:ok, datetime, _offset}), do: DateTime.truncate(datetime, :second)
  defp utc(_invalid), do: nil

  defp host(url), do: url |> URI.parse() |> Map.get(:host) |> downcase()

  defp downcase(host) when is_binary(host), do: String.downcase(host)
  defp downcase(nil), do: nil
end
