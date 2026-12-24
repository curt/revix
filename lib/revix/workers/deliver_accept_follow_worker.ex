defmodule Revix.Workers.DeliverAcceptFollowWorker do
  @moduledoc """
  Sends an Accept for an inbound follow to the follower.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.{Federation, Follows, People, Repo}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"follow_id" => id} = args}) do
    follow = Follows.Follow |> Repo.get!(id) |> answered(args)

    with {:ok, actor} <- People.get_local_person_by_uri(follow.following_uri),
         {:ok, inbox_url} <- Federation.resolve_inbox(follow.follower_uri) do
      Federation.deliver(build_activity(follow), inbox_url, actor)
    end
  end

  # The row's id may have changed since. Jobs queued by older versions lack `follow_uri`.
  defp answered(follow, %{"follow_uri" => uri}), do: %{follow | uri: uri}
  defp answered(follow, _args), do: follow

  defp build_activity(follow) do
    follow
    |> Revix.ActivityPub.to_accept_follow_activity()
    |> Map.put("id", Revix.ActivityPub.accept_activity_id(follow.id))
    |> Revix.ActivityPub.contextify()
  end
end
