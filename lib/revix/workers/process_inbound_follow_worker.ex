defmodule Revix.Workers.ProcessInboundFollowWorker do
  @moduledoc """
  Records an inbound Follow of a local person.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.ActivityPub.TagUri
  alias Revix.Follows
  alias Revix.Workers.BlockedActorGuard

  @impl Oban.Worker
  def perform(job), do: BlockedActorGuard.unless_blocked(job, &process/1)

  defp process(%Oban.Job{args: %{"activity" => %{"object" => following_uri} = activity}})
       when is_binary(following_uri) do
    follower_uri = activity["actor"]

    with {:ok, follow_uri} <- follow_uri(activity["id"], follower_uri),
         {:ok, _follow} <-
           Follows.upsert_inbound_follow(%{
             uri: follow_uri,
             follower_uri: follower_uri,
             following_uri: following_uri
           }) do
      :ok
    end
  end

  defp process(%Oban.Job{}), do: {:error, :invalid_activity}

  # Ids are unique, so a foreign one could block the follow it belongs to.
  defp follow_uri(id, follower_uri) when is_binary(id) do
    if own_id?(URI.parse(id), URI.parse(follower_uri)),
      do: {:ok, id},
      else: {:error, :foreign_id}
  end

  defp follow_uri(_id, _follower_uri) do
    {_id, uri} = TagUri.generate("follow")
    {:ok, uri}
  end

  defp own_id?(%URI{scheme: nil}, _follower), do: false
  # Such as `tag:` and `urn:` ids, which name no host to compare.
  defp own_id?(%URI{host: nil}, _follower), do: true
  defp own_id?(id, follower), do: String.downcase(id.host) == String.downcase(follower.host)
end
