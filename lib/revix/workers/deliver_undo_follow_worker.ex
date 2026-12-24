defmodule Revix.Workers.DeliverUndoFollowWorker do
  @moduledoc """
  Sends an Undo when a local person unfollows a remote actor.
  """

  use Oban.Worker, queue: :federation, max_attempts: 15

  alias Revix.{Federation, Follows, People, Repo}
  alias Revix.Workers.DeliveryResult

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"follow_id" => id} = args, attempt: attempt}) do
    Follows.Follow
    |> Repo.get!(id)
    |> undone(args)
    |> deliver_unless_late(attempt)
  end

  # Some servers end whatever follow there is, so a late Undo could end a newer one.
  defp deliver_unless_late(%{unfollowed_at: nil}, attempt) when attempt > 1,
    do: {:cancel, :superseded}

  defp deliver_unless_late(follow, _attempt), do: deliver(follow)

  defp deliver(follow) do
    with {:ok, actor} <- People.get_local_person_by_uri(follow.follower_uri),
         {:ok, inbox_url} <- Federation.resolve_inbox(follow.following_uri) do
      follow |> build_activity() |> Federation.deliver(inbox_url, actor)
    end
    |> DeliveryResult.to_job_result()
  end

  # A re-follow changes the row's id. Jobs queued by older versions lack `follow_uri`.
  defp undone(follow, %{"follow_uri" => uri}), do: %{follow | uri: uri}
  defp undone(follow, _args), do: follow

  defp build_activity(follow) do
    follow
    |> Revix.ActivityPub.to_follow_activity()
    |> Revix.ActivityPub.to_undo_activity()
    |> Revix.ActivityPub.contextify()
  end
end
