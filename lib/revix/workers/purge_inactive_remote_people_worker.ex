defmodule Revix.Workers.PurgeInactiveRemotePeopleWorker do
  @moduledoc """
  Deletes remote people with no activity here (see
  `RemoteActors.purge_inactive_remote_people/1`).
  """

  use Oban.Worker, queue: :federation

  alias Revix.People.RemoteActors

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    hours =
      Application.get_env(:revix, :purge_inactive_remote_people)[:grace_period_hours] || 24

    {:ok, _count} = RemoteActors.purge_inactive_remote_people(hours)
    :ok
  end
end
