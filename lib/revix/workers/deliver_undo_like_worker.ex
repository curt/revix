defmodule Revix.Workers.DeliverUndoLikeWorker do
  @moduledoc """
  Sends an Undo for a withdrawn local Like.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.{Likes, Repo}
  alias Revix.Workers.LikeDelivery

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"like_id" => id}}) do
    like = Repo.get!(Likes.Like, id)
    LikeDelivery.deliver(like, build_activity(like))
  end

  defp build_activity(like) do
    like
    |> Revix.ActivityPub.to_like_activity()
    |> Revix.ActivityPub.to_undo_activity()
    |> Revix.ActivityPub.contextify()
  end
end
