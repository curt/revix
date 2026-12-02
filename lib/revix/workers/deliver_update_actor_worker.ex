defmodule Revix.Workers.DeliverUpdateActorWorker do
  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.{Federation, Follows, People}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"person_id" => id}}) do
    with {:ok, actor} <- People.get_local_person(id) do
      activity = build_activity(actor)
      followers = Follows.get_followers_for_person(actor.uri)

      Enum.each(followers, fn follow ->
        case Federation.resolve_inbox(follow.follower_uri) do
          {:ok, inbox_url} -> Federation.deliver(activity, inbox_url, actor)
          _ -> :ok
        end
      end)
    end

    :ok
  end

  defp build_activity(actor) do
    now = DateTime.utc_now(:second)

    %{
      "type" => "Update",
      "id" => actor.uri <> "#update-" <> DateTime.to_iso8601(now),
      "actor" => actor.uri,
      "published" => DateTime.to_iso8601(now),
      "object" => Revix.ActivityPub.to_person_activity(actor),
      "to" => ["https://www.w3.org/ns/activitystreams#Public"],
      "cc" => [Revix.URLs.person_followers_url(actor.id)]
    }
    |> Revix.ActivityPub.contextify()
  end
end
