defmodule Revix.Workers.PurgeAppAuthWorker do
  @moduledoc """
  Deletes expired OAuth codes and expired or revoked app grants.
  """

  use Oban.Worker, queue: :federation

  alias Revix.AppAuth

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    {:ok, _count} = AppAuth.purge_expired()
    :ok
  end
end
