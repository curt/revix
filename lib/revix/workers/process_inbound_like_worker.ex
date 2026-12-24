defmodule Revix.Workers.ProcessInboundLikeWorker do
  @moduledoc """
  Records an inbound Like and announces it.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.ActivityPub.TagUri
  alias Revix.{Entries, Likes}
  alias Revix.Workers.BlockedActorGuard
  alias Revix.Workers.LocalUriResolver

  @impl Oban.Worker
  def perform(job), do: BlockedActorGuard.unless_blocked(job, &process/1)

  defp process(%Oban.Job{args: %{"activity" => activity, "person_id" => _person_id}}),
    do: process_like(activity, activity["object"])

  defp process_like(activity, raw_object) when is_binary(raw_object) do
    actor_uri = activity["actor"]
    object_uri = LocalUriResolver.resolve(raw_object)

    case Likes.Inbound.upsert_like(%{
           author_uri: actor_uri,
           object_uri: object_uri,
           like_uri: like_uri(activity["id"])
         }) do
      {:ok, :ignored} ->
        :ok

      {:ok, like} ->
        broadcast_like(object_uri, actor_uri)
        broadcast_feed_like(like)
        :ok

      {:error, %Ecto.Changeset{errors: [{:like_uri, {"has already been taken", _}} | _]}} ->
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp process_like(_activity, _raw_object), do: {:error, :invalid_activity}

  defp like_uri(id) when is_binary(id), do: id
  defp like_uri(_id), do: elem(TagUri.generate("like"), 1)

  defp broadcast_like(object_uri, author_uri) do
    case Entries.get_entry_context_uri(object_uri) do
      nil ->
        :ok

      context_uri ->
        Phoenix.PubSub.broadcast(
          Revix.PubSub,
          "context:#{context_uri}",
          {:entry_liked, object_uri, author_uri}
        )
    end
  end

  defp broadcast_feed_like(like) do
    Phoenix.PubSub.broadcast(Revix.PubSub, "feed", {:like_created, like})
  end
end
