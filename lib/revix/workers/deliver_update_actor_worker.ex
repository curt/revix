defmodule Revix.Workers.DeliverUpdateActorWorker do
  @moduledoc """
  Sends a local person's profile Update to their followers.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.{Federation, Follows, People}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"person_id" => id}}) do
    with {:ok, actor} <- People.get_local_person(id) do
      activity = build_activity(actor)
      followers = Follows.get_deliverable_followers(actor.uri)

      Enum.each(followers, &deliver_to_follower(&1, activity, actor))
    end

    :ok
  end

  defp deliver_to_follower(follow, activity, actor) do
    follow.follower_uri
    |> Federation.resolve_inbox()
    |> deliver_to_inbox(activity, actor)
  end

  defp deliver_to_inbox({:ok, inbox_url}, activity, actor),
    do: Federation.deliver(activity, inbox_url, actor)

  defp deliver_to_inbox(_unresolved, _activity, _actor), do: :ok

  defp build_activity(actor) do
    now = DateTime.utc_now(:second)

    %{
      "type" => "Update",
      "id" => Revix.ActivityPub.update_activity_id(actor.uri),
      "actor" => actor.uri,
      "published" => DateTime.to_iso8601(now),
      "object" => Revix.ActivityPub.to_person_activity(actor),
      "to" => ["https://www.w3.org/ns/activitystreams#Public"],
      "cc" => [Revix.URLs.person_followers_url(actor.id)]
    }
    |> Revix.ActivityPub.contextify()
  end
end
