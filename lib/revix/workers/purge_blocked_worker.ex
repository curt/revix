defmodule Revix.Workers.PurgeBlockedWorker do
  @moduledoc """
  Deletes the stored data of every remote actor a block matches, then marks
  the block purged. Runs once, when the owner asks for it on creating a block.
  """
  use Oban.Worker, queue: :federation, max_attempts: 3

  alias Revix.{Blocks, People}
  alias Revix.Blocks.Block

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"block_id" => block_id}}),
    do: purge(Blocks.get_block(block_id))

  # The block was removed before the job ran: nothing to purge.
  defp purge(nil), do: :ok

  defp purge(%Block{} = block) do
    People.remote_actor_uris()
    |> Enum.filter(&Blocks.matches?(block, &1))
    |> Enum.each(&People.purge_remote_actor/1)

    {:ok, _} = Blocks.mark_purged(block)
    :ok
  end
end
