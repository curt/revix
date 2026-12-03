defmodule Revix.Workers.DeliverUndoLikeWorker do
  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.{Likes, Repo}
  alias Revix.Workers.LikeDelivery

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"like_id" => id}}) do
    like = Repo.get!(Likes.Like, id)
    LikeDelivery.deliver(like, build_activity(like))
  end

  defp build_activity(like) do
    %{
      "type" => "Undo",
      "id" => like.like_uri <> "#undo",
      "actor" => like.author_uri,
      "object" => %{
        "type" => "Like",
        "id" => like.like_uri,
        "actor" => like.author_uri,
        "object" => like.object_uri
      }
    }
    |> Revix.ActivityPub.contextify()
  end
end
