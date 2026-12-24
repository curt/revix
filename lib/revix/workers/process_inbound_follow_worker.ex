defmodule Revix.Workers.ProcessInboundFollowWorker do
  @moduledoc """
  Records an inbound Follow of a local person. A Follow of anyone else is
  dropped.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.ActivityPub.TagUri
  alias Revix.Follows
  alias Revix.Workers.BlockedActorGuard
  alias Revix.Workers.LocalUriResolver

  @impl Oban.Worker
  def perform(job), do: BlockedActorGuard.unless_blocked(job, &process/1)

  defp process(%Oban.Job{args: %{"activity" => %{"object" => followed} = activity}})
       when is_binary(followed) do
    followed
    |> LocalUriResolver.resolve_local_person()
    |> record(activity)
  end

  defp process(%Oban.Job{}), do: {:error, :invalid_activity}

  defp record({:error, :not_found}, _activity), do: :ok

  defp record({:ok, following_uri}, activity) do
    with {:ok, _follow} <-
           Follows.upsert_inbound_follow(%{
             uri: follow_uri(activity["id"]),
             follower_uri: activity["actor"],
             following_uri: following_uri
           }) do
      :ok
    end
  end

  defp follow_uri(id) when is_binary(id), do: id

  defp follow_uri(_id) do
    {_id, uri} = TagUri.generate("follow")
    uri
  end
end
