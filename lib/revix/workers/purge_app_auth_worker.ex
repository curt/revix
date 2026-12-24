defmodule Revix.Workers.PurgeAppAuthWorker do
  @moduledoc """
  Deletes what app sign-ins leave behind: expired OAuth codes, expired or
  revoked grants, and idempotency keys too old to count.
  """

  use Oban.Worker, queue: :federation

  alias Revix.AppAuth
  alias Revix.AppIdempotency

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    {:ok, _count} = AppAuth.purge_expired()
    {:ok, _count} = AppIdempotency.purge_expired()
    :ok
  end
end
