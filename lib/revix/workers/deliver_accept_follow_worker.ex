defmodule Revix.Workers.DeliverAcceptFollowWorker do
  @moduledoc """
  Sends an Accept for an inbound follow to the follower.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.{Federation, Follows, People, Repo}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"follow_id" => id}}) do
    follow = Repo.get!(Follows.Follow, id)

    with {:ok, actor} <- People.get_local_person_by_uri(follow.following_uri),
         {:ok, inbox_url} <- Federation.resolve_inbox(follow.follower_uri) do
      Federation.deliver(build_activity(follow), inbox_url, actor)
    end
  end

  defp build_activity(follow) do
    follow
    |> Revix.ActivityPub.to_accept_follow_activity()
    |> Revix.ActivityPub.contextify()
  end
end
