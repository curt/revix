defmodule Revix.Workers.ProcessInboundUndoLikeWorker do
  @moduledoc """
  Handles an inbound Undo of a like and announces the unlike. Only the like's
  own author can undo it.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.{Entries, Likes}
  alias Revix.Workers.LocalUriResolver

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"activity" => activity, "person_id" => _person_id}}) do
    actor_uri = activity["actor"]

    result =
      case activity["object"] do
        uri when is_binary(uri) ->
          Likes.Inbound.undo_like_by_uri(actor_uri, uri)

        %{"id" => like_uri} = like when is_binary(like_uri) ->
          Likes.Inbound.undo_like_by_uri(actor_uri, like_uri, liked(like["object"]))

        %{"actor" => ^actor_uri, "object" => object_uri} when is_binary(object_uri) ->
          Likes.Inbound.undo_like(actor_uri, liked(object_uri))

        _ ->
          :ok
      end

    case result do
      {:ok, like} ->
        broadcast_unlike(like.object_uri, actor_uri)
        :ok

      :ok ->
        :ok

      {:error, :not_found} ->
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp liked(url) when is_binary(url), do: LocalUriResolver.resolve(url)
  defp liked(_object), do: nil

  defp broadcast_unlike(object_uri, author_uri) do
    case Entries.get_entry_context_uri(object_uri) do
      nil ->
        :ok

      context_uri ->
        Phoenix.PubSub.broadcast(
          Revix.PubSub,
          "context:#{context_uri}",
          {:entry_unliked, object_uri, author_uri}
        )
    end
  end
end
