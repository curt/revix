defmodule Revix.Workers.DeliverUndoLikeWorker do
  @moduledoc """
  Sends an Undo for a withdrawn local Like.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.{Likes, Repo}
  alias Revix.Workers.LikeDelivery

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"like_id" => id} = args}) do
    like = Likes.Like |> Repo.get!(id) |> queued(args)
    LikeDelivery.deliver(like, build_activity(like))
  end

  # A re-like changes the row's id. Jobs queued by older versions lack `like_uri`.
  defp queued(like, %{"like_uri" => uri}), do: %{like | like_uri: uri}
  defp queued(like, _args), do: like

  defp build_activity(like) do
    like
    |> Revix.ActivityPub.to_like_activity()
    |> Revix.ActivityPub.to_undo_activity()
    |> Revix.ActivityPub.contextify()
  end
end
