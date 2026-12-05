defmodule Revix.Workers.BlockedActorGuard do
  @moduledoc """
  Drops an inbound activity whose actor was blocked after it was queued.
  The inbox already refuses blocked senders; this covers jobs that were
  waiting when the block was created.
  """

  alias Revix.Blocks

  def unless_blocked(job, fun), do: run(Blocks.blocked?(actor_of(job)), job, fun)

  defp run(true, _job, _fun), do: :ok
  defp run(false, job, fun), do: fun.(job)

  defp actor_of(%Oban.Job{args: %{"activity" => %{"actor" => actor}}}), do: actor
  defp actor_of(_job), do: nil
end
