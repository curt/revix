defmodule RevixWeb.LikeController do
  use RevixWeb, :controller

  alias Revix.Likes
  alias Revix.Likes.Like

  action_fallback RevixWeb.FallbackController

  def show(conn, %{"id" => id}) do
    with {:ok, like} <- Likes.get_local_like(id) do
      show_like(conn, like)
    end
  end

  defp show_like(conn, %Like{unliked_at: nil} = like),
    do: activity(conn, Revix.ActivityPub.to_like_activity(like))

  defp show_like(_conn, %Like{}), do: {:error, :tombstoned}
end
