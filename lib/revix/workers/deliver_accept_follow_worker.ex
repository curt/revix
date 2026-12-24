defmodule Revix.Workers.DeliverAcceptFollowWorker do
  @moduledoc """
  Sends an Accept for an inbound follow to the follower.
  """

  use Oban.Worker, queue: :federation, max_attempts: 15

  alias Revix.{Federation, Follows, People, Repo}
  alias Revix.Workers.DeliveryResult

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"follow_id" => id} = args}) do
    Follows.Follow
    |> Repo.get(id)
    |> answered(args)
    |> deliver_unless_ended()
  end

  # Deleted, as when the follower is blocked and purged.
  defp deliver_unless_ended(nil), do: {:cancel, :not_found}
  defp deliver_unless_ended(%{unfollowed_at: nil} = follow), do: deliver(follow)
  defp deliver_unless_ended(_ended), do: {:cancel, :superseded}

  defp deliver(follow) do
    with {:ok, actor} <- People.get_local_person_by_uri(follow.following_uri),
         {:ok, inbox_url} <- Federation.resolve_inbox(follow.follower_uri) do
      follow |> build_activity() |> Federation.deliver(inbox_url, actor)
    end
    |> DeliveryResult.to_job_result()
  end

  # The row's id may have changed since. Jobs queued by older versions lack `follow_uri`.
  defp answered(nil, _args), do: nil
  defp answered(follow, %{"follow_uri" => uri}), do: %{follow | uri: uri}
  defp answered(follow, _args), do: follow

  defp build_activity(follow) do
    follow
    |> Revix.ActivityPub.to_accept_follow_activity()
    |> Map.put("id", Revix.ActivityPub.accept_activity_id(follow.id))
    |> Revix.ActivityPub.contextify()
  end
end
