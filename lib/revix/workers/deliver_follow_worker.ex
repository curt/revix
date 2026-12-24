defmodule Revix.Workers.DeliverFollowWorker do
  @moduledoc """
  Sends a local person's Follow to the followed actor.
  """

  use Oban.Worker, queue: :federation, max_attempts: 15

  alias Revix.{Federation, Follows, People, Repo}
  alias Revix.Workers.DeliveryResult

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"follow_id" => id} = args}) do
    Follows.Follow
    |> Repo.get(id)
    |> deliver_if_current(args)
  end

  # Deleted, as when the other person is blocked and purged.
  defp deliver_if_current(nil, _args), do: {:cancel, :not_found}

  # Unfollowed or followed again since. Jobs queued by older versions lack `follow_uri`.
  defp deliver_if_current(%{unfollowed_at: nil, uri: uri} = follow, %{"follow_uri" => uri}),
    do: deliver(follow)

  defp deliver_if_current(_follow, %{"follow_uri" => _uri}), do: {:cancel, :superseded}
  defp deliver_if_current(follow, _args), do: deliver(follow)

  defp deliver(follow) do
    with {:ok, actor} <- People.get_local_person_by_uri(follow.follower_uri),
         {:ok, inbox_url} <- Federation.resolve_inbox(follow.following_uri) do
      follow |> build_activity() |> Federation.deliver(inbox_url, actor)
    end
    |> DeliveryResult.to_job_result()
  end

  defp build_activity(follow) do
    follow
    |> Revix.ActivityPub.to_follow_activity()
    |> Revix.ActivityPub.contextify()
  end
end
