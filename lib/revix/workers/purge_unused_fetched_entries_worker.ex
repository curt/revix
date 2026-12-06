defmodule Revix.Workers.PurgeUnusedFetchedEntriesWorker do
  @moduledoc "Hourly purge of remote entries the owner fetched that nobody here engaged with."
  use Oban.Worker, queue: :federation

  alias Revix.Entries.Fetched

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    hours = Application.get_env(:revix, :purge_unused_fetched_entries)[:grace_period_hours] || 168
    {:ok, _count} = Fetched.purge_unused(hours)
    :ok
  end
end
