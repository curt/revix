defmodule RevixWeb.AcceptController do
  use RevixWeb, :controller

  alias Revix.Follows

  action_fallback RevixWeb.FallbackController

  # There is no Accept row: an accepted inbound follow is the Accept we sent.
  def show(conn, %{"id" => id}) do
    with {:ok, follow} <- Follows.get_accepted_inbound_follow(id) do
      activity(conn, Revix.ActivityPub.to_accept_follow_activity(follow))
    end
  end
end
