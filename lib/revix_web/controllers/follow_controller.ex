defmodule RevixWeb.FollowController do
  use RevixWeb, :controller

  alias Revix.Follows
  alias Revix.Follows.Follow

  action_fallback RevixWeb.FallbackController

  def show(conn, %{"id" => id}) do
    with {:ok, follow} <- Follows.get_local_follow(id) do
      show_follow(conn, follow)
    end
  end

  defp show_follow(conn, %Follow{unfollowed_at: nil} = follow),
    do: activity(conn, Revix.ActivityPub.to_follow_activity(follow))

  defp show_follow(_conn, %Follow{}), do: {:error, :tombstoned}
end
