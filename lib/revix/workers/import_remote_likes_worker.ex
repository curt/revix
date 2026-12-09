defmodule Revix.Workers.ImportRemoteLikesWorker do
  @moduledoc """
  Imports the Likes in a fetched remote entry's `likes` collection
  (`Revix.Federation.RemoteLikes`) in the background, so the fetch itself
  doesn't wait on every liker's server. Each like it stores is announced to
  the entry's conversation. It's best effort: an unreadable collection or a
  vanished entry still ends the job successfully.
  """
  use Oban.Worker,
    queue: :federation,
    max_attempts: 1,
    unique: [keys: [:entry_uri], states: :incomplete, period: :infinity]

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.Federation.RemoteLikes

  @doc "Enqueues an import of `likes`, the entry's `likes` value."
  def enqueue(entry_uri, likes) do
    %{"entry_uri" => entry_uri, "likes" => likes}
    |> new()
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"entry_uri" => entry_uri, "likes" => likes}}) do
    entry_uri
    |> Entries.get_entry_by_uri()
    |> import_likes(likes)
  end

  defp import_likes({:ok, entry}, likes) do
    {:ok, imported} = RemoteLikes.import_collection(entry.uri, likes)
    Enum.each(imported, &announce(entry, &1))
  end

  defp import_likes({:error, :not_found}, _likes), do: :ok

  defp announce(entry, like) do
    Phoenix.PubSub.broadcast(
      Revix.PubSub,
      "context:#{thread(entry)}",
      {:entry_liked, like.object_uri, like.author_uri}
    )
  end

  # Same topic as `Entries.get_entry_context_uri/1`, without reading it again.
  defp thread(%Entry{context: context}) when is_binary(context), do: context
  defp thread(%Entry{uri: uri}), do: uri
end
